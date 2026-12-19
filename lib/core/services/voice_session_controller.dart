import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../utils/live_transcript.dart';
import '../utils/speech_text.dart';
import 'assistant_platform_service.dart';
import 'audio_capture_service.dart';
import 'local_voice_models.dart';
import 'speech_input_service.dart';

enum VoicePhase {
  idle,
  starting,
  listening,
  processing,
  thinking,
  speaking,
  paused,
  error
}

enum VoiceIssue {
  permission,
  recognizerUnavailable,
  network,
  language,
  audioBusy,
  speakerUnavailable,
  noModel,
  responseFailed,
  noSpeech,
  interrupted,
}

class VoiceSessionException implements Exception {
  const VoiceSessionException(this.issue);
  final VoiceIssue issue;
}

typedef VoiceRequestHandler = Future<void> Function(
    String text, VoiceReply reply);

final voiceSessionProvider = Provider<VoiceSessionController>((ref) {
  final controller = VoiceSessionController(
    input: OnDeviceVoice.input(),
    output: OnDeviceVoice.output(),
    platform: ref.watch(assistantPlatformProvider),
    capture: DeviceAudioCapture(),
    localRecognizer: OnDeviceVoice.active,
    recognizerReadyTimeout: OnDeviceVoice.recognizerReadyTimeout,
    speakerReadyTimeout: OnDeviceVoice.speakerReadyTimeout,
  );
  ref.onDispose(controller.dispose);
  return controller;
});

/// A single app-wide owner of the microphone and speaker. Screens attach only
/// when voice is explicitly requested; constructing a chat never asks for mic
/// permission. Session/listen IDs reject late callbacks after pause or navigation.
class VoiceSessionController extends ChangeNotifier {
  VoiceSessionController({
    required SpeechInput input,
    required SpeechOutput output,
    required AssistantPlatformService platform,
    AudioCapture? capture,
    this.finalResultWait = const Duration(milliseconds: 700),
    this.silenceWait = const Duration(seconds: 1),
    this.restartDelay = const Duration(milliseconds: 400),
    this.startTimeout = const Duration(seconds: 6),
    this.silenceHold = const Duration(milliseconds: 1500),
    this.localRecognizer = false,
    this.recognizerReadyTimeout = const Duration(seconds: 45),
    this.speakerReadyTimeout = const Duration(seconds: 12),
  })  : _input = input,
        _output = output,
        _platform = platform,
        _capture = capture {
    _interruptions = _platform.interruptions.listen((_) {
      if (isActive && phase != VoicePhase.paused) {
        unawaited(pause(interrupted: true));
      }
    });
  }

  SpeechInput _input;
  SpeechOutput _output;
  bool localRecognizer;
  Duration recognizerReadyTimeout;
  Duration speakerReadyTimeout;
  final AssistantPlatformService _platform;
  final AudioCapture? _capture;
  final Duration finalResultWait;
  final Duration silenceWait;
  final Duration restartDelay;
  final Duration startTimeout;

  /// How long an audio-turn recording stays below the silence threshold
  /// before it is finished hands-free. Only applies once speech was heard.
  final Duration silenceHold;
  late final StreamSubscription<void> _interruptions;
  final soundLevel = ValueNotifier<double>(-50);

  VoicePhase _phase = VoicePhase.idle;
  VoicePhase get phase => _phase;
  VoiceIssue? _issue;
  VoiceIssue? get issue => _issue;
  String _transcript = '';
  String get transcript => _transcript;
  String _lastHeard = '';
  String get lastHeard => _lastHeard;

  /// Path of the WAV captured for the current turn, when the selected model
  /// takes audio directly. Cleared at the start of every turn.
  String? _lastAudioPath;
  String? get lastAudioPath => _lastAudioPath;
  String _localeId = 'en-US';
  Object? _owner;
  VoiceRequestHandler? _onRequest;
  VoidCallback? _cancelRequest;
  bool _disposed = false;
  bool _listenArmed = false;
  bool _audioTurns = false;
  int _command = 0;
  int _epoch = 0;
  int _listenId = 0;
  int _emptyAttempts = 0;
  int _transientAttempts = 0;

  /// This listen call produced words. An empty close before that is the
  /// recognizer shutting the mic, not the user staying silent.
  bool _heardPartial = false;

  /// Consecutive closes that happened before any words. Bounded so a
  /// recognizer that never stays open cannot restart forever.
  int _prematureCloses = 0;
  Completer<void>? _turnDone;
  Future<void> _audioOperations = Future.value();
  Timer? _restartTimer;
  Timer? _finalTimer;
  Timer? _silenceTimer;
  Timer? _startTimer;
  Timer? _sessionTimer;
  Timer? _levelTimer;

  bool get isActive => _owner != null && phase != VoicePhase.idle;
  bool isOwnedBy(Object owner) => identical(_owner, owner) && isActive;
  bool get isResponding =>
      phase == VoicePhase.thinking || phase == VoicePhase.speaking;
  bool _current(int epoch) => !_disposed && _owner != null && epoch == _epoch;
  bool _accepts(int epoch, int listenId) =>
      _current(epoch) &&
      _listenArmed &&
      listenId == _listenId &&
      (phase == VoicePhase.starting ||
          phase == VoicePhase.listening ||
          phase == VoicePhase.processing);

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  void _cancelTimers() {
    _restartTimer?.cancel();
    _finalTimer?.cancel();
    _silenceTimer?.cancel();
    _startTimer?.cancel();
    _sessionTimer?.cancel();
    _levelTimer?.cancel();
  }

  Future<T> _withAudio<T>(Future<T> Function() operation) {
    final task = _audioOperations.then((_) => operation());
    _audioOperations =
        task.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return task;
  }

  /// Cancel every audio resource even if one of the native plugins fails. The
  /// barrier also prevents a late stop() from cutting off a newly started turn.
  Future<bool> _stopAudio() {
    var succeeded = true;
    return _withAudio(() async {
      for (final operation in <Future<void> Function()>[
        _input.cancel,
        _capture?.cancel ?? () async {},
        _output.stop,
        () => _platform.setPhoneOnlyAudio(false),
        _platform.releaseAudioFocus,
      ]) {
        try {
          await operation().timeout(const Duration(seconds: 4));
        } catch (error) {
          succeeded = false;
          debugPrint('Could not release voice audio: $error');
        }
      }
      return succeeded;
    });
  }

  Future<void> start({
    required Object owner,
    required VoiceRequestHandler onRequest,
    required VoidCallback cancelRequest,
    required String localeId,
    String? initialPrompt,
    bool audioTurns = false,
  }) async {
    if (_disposed) return;
    final command = ++_command;
    final oldTurn = _turnDone?.future;
    ++_epoch;
    ++_listenId;
    _listenArmed = false;
    _cancelTimers();
    if (_turnDone != null) _cancelRequest?.call();
    final stopped = _stopAudio();
    _owner = owner;
    _onRequest = onRequest;
    _cancelRequest = cancelRequest;
    _localeId = localeId;
    _audioTurns = audioTurns && _capture != null;
    _lastAudioPath = null;
    _phase = VoicePhase.starting;
    _issue = null;
    _transcript = '';
    _emptyAttempts = 0;
    _transientAttempts = 0;
    _prematureCloses = 0;
    _heardPartial = false;
    _changed();
    final epoch = _epoch;

    try {
      final clean = await stopped;
      // Native model cancellation may still be unwinding. Do not open a second
      // microphone turn while its answer can still write into the conversation.
      await oldTurn;
      if (!_current(epoch) || command != _command) return;
      if (!clean) throw const VoiceSessionException(VoiceIssue.audioBusy);

      if (_audioTurns) {
        // Audio-capable models hear the raw utterance, so the system recognizer
        // is skipped entirely and the microphone is owned by one recorder.
        final ready = await _capture!
            .initialize()
            .timeout(const Duration(seconds: 20));
        if (!_current(epoch)) return;
        if (!ready) {
          throw const VoiceSessionException(VoiceIssue.permission);
        }
      } else {
        if (!localRecognizer &&
            !await _platform.isSpeechRecognitionAvailable()) {
          throw const VoiceSessionException(VoiceIssue.recognizerUnavailable);
        }
        if (!_current(epoch)) return;
        final available = await _input.initialize().timeout(recognizerReadyTimeout);
        if (!_current(epoch)) return;
        if (!available) {
          final permission = await _input.hasPermission;
          if (!_current(epoch)) return;
          throw VoiceSessionException(permission
              ? VoiceIssue.recognizerUnavailable
              : VoiceIssue.permission);
        }
      }
      final canSpeak = await _output
          .initialize(localeId: localeId)
          .timeout(speakerReadyTimeout);
      if (!_current(epoch)) return;
      if (!canSpeak) {
        throw const VoiceSessionException(VoiceIssue.speakerUnavailable);
      }
      // Exclusive focus makes the on-device recorder pause about a second
      // after it opens. The system recognizer still needs that focus, and the
      // speaker route, so a headset cannot take its microphone.
      if (!localRecognizer) {
        final focused = await _withAudio(() async {
          if (!_current(epoch)) return false;
          return _platform
              .requestAudioFocus()
              .timeout(const Duration(seconds: 4));
        });
        if (!_current(epoch)) return;
        if (!focused) {
          throw const VoiceSessionException(VoiceIssue.audioBusy);
        }
        await _platform.setPhoneOnlyAudio(true);
      } else {
        await _platform.releaseAudioFocus();
        await _platform.setPhoneOnlyAudio(false);
      }
      if (!_current(epoch)) return;
      if (initialPrompt != null && initialPrompt.trim().isNotEmpty) {
        _transcript = initialPrompt.trim();
        _launchTurn(epoch);
      } else {
        await _beginListening(epoch);
      }
    } on VoiceSessionException catch (error) {
      if (_current(epoch)) _fail(error.issue);
    } catch (error) {
      debugPrint('Could not start voice: $error');
      if (_current(epoch)) _fail(VoiceIssue.recognizerUnavailable);
    }
  }

  Future<void> _beginListening(int epoch) async {
    if (!_current(epoch) ||
        phase == VoicePhase.paused ||
        phase == VoicePhase.error) {
      return;
    }
    final id = ++_listenId;
    _cancelTimers();
    _phase = VoicePhase.starting;
    _heardPartial = false;
    _transcript = '';
    _lastAudioPath = null;
    soundLevel.value = -50;
    _changed();
    if (_audioTurns) {
      try {
        await _withAudio(() async {
          if (!_current(epoch) || id != _listenId) return;
          _listenArmed = true;
          _startTimer = Timer(startTimeout, () {
            if (_accepts(epoch, id) && phase == VoicePhase.starting) {
              _onError(epoch, id, 'error_busy');
            }
          });
          _sessionTimer = Timer(const Duration(seconds: 50), () {
            if (_accepts(epoch, id)) _finishListening(epoch, id);
          });
          await _capture!.start().timeout(startTimeout);
          if (!_current(epoch) || id != _listenId) return;
          _startTimer?.cancel();
          if (phase == VoicePhase.starting) {
            _phase = VoicePhase.listening;
            _changed();
          }
          _pollCaptureLevel(epoch, id);
        });
      } catch (error) {
        debugPrint('Could not open the microphone for audio input: $error');
        if (_current(epoch) && id == _listenId) {
          _onError(epoch, id, 'error_audio_error');
        }
      }
      return;
    }
    try {
      await _withAudio(() async {
        if (!_current(epoch) || id != _listenId) return;
        await _input.cancel().timeout(const Duration(seconds: 4));
        if (!_current(epoch) || id != _listenId) return;
        _listenArmed = true;
        _startTimer = Timer(startTimeout, () {
          if (_accepts(epoch, id) && phase == VoicePhase.starting) {
            _onError(epoch, id, 'error_busy');
          }
        });
        _sessionTimer = Timer(const Duration(seconds: 50), () {
          if (_accepts(epoch, id)) _finishListening(epoch, id);
        });
        if (localRecognizer) await _platform.setPhoneOnlyAudio(false);
        if (!_current(epoch) || id != _listenId) return;
        await _input
            .listen(
              localeId: _localeId,
              onResult: (text, isFinal) => _onResult(epoch, id, text, isFinal),
              onStatus: (status) => _onStatus(epoch, id, status),
              onError: (code, _) => _onError(epoch, id, code),
              onSoundLevel: (level) {
                if (_accepts(epoch, id) &&
                    phase == VoicePhase.listening &&
                    level.isFinite) {
                  soundLevel.value = level;
                }
              },
            )
            .timeout(startTimeout);
      });
    } catch (error) {
      debugPrint('Could not open microphone: $error');
      if (_current(epoch) && id == _listenId) {
        _onError(epoch, id, 'error_audio_error');
      }
    }
  }

  /// Polls the recorder amplitude while an audio turn listens: drives the
  /// level orb (the recognizer's sound-level stream does not exist in this
  /// mode) and the hands-free end-of-speech cutoff.
  ///
  /// Recording only auto-finishes after real speech was heard; until then a
  /// quiet mic just means the user has not started talking yet.
  void _pollCaptureLevel(int epoch, int id) {
    _levelTimer?.cancel();
    var heardSpeech = false;
    var silentTicks = 0;
    var polling = false;
    const interval = Duration(milliseconds: 100);
    final holdTicks = silenceHold.inMilliseconds ~/ interval.inMilliseconds;
    _levelTimer = Timer.periodic(interval, (timer) async {
      if (!_accepts(epoch, id) || phase != VoicePhase.listening) {
        _levelTimer?.cancel();
        return;
      }
      if (polling) return;
      polling = true;
      double level;
      try {
        level = await _capture!.level();
      } catch (_) {
        level = -160;
      } finally {
        polling = false;
      }
      if (!_accepts(epoch, id) || phase != VoicePhase.listening) {
        _levelTimer?.cancel();
        return;
      }
      // The recorder reports dBFS while the orb is normalized for the
      // recognizer's dB scale; shift it into the same visual range.
      soundLevel.value = (level + 20).clamp(-50.0, 0.0);
      if (level > -38) {
        heardSpeech = true;
        silentTicks = 0;
      } else if (heardSpeech && level < -52) {
        if (++silentTicks >= holdTicks) {
          _levelTimer?.cancel();
          _finishListening(epoch, id);
        }
      } else if (level >= -52) {
        silentTicks = 0;
      }
    });
  }

  void _onStatus(int epoch, int id, String status) {
    if (!_accepts(epoch, id)) return;
    if (status == 'listening') {
      _startTimer?.cancel();
      if (phase == VoicePhase.starting) {
        _phase = VoicePhase.listening;
        _changed();
      }
    } else if (status == 'notListening') {
      // The recognizer already closed the mic. stop() here discards the final
      // words Samsung is about to deliver, so the turn looks like silence.
      _finishListening(epoch, id, alreadyClosed: true);
    } else if (status == 'done') {
      _completeRecognition(epoch, id, countEmpty: _heardPartial);
    }
  }

  void _onResult(int epoch, int id, String text, bool isFinal) {
    if (!_accepts(epoch, id)) return;
    _startTimer?.cancel();
    if (phase == VoicePhase.starting) _phase = VoicePhase.listening;
    _transcript = mergePartialTranscript(_transcript, text);
    if (_transcript.isNotEmpty) {
      _emptyAttempts = 0;
      _prematureCloses = 0;
      _heardPartial = true;
    }
    _changed();
    _silenceTimer?.cancel();
    // Identical final/partial text must still finish the turn exactly once.
    if (isFinal) {
      _completeRecognition(epoch, id, countEmpty: _heardPartial);
    } else if (!localRecognizer &&
        _transcript.isNotEmpty &&
        phase != VoicePhase.processing) {
      // The on-device listener ends the turn from its own pause. A partial
      // must not start the one-second timer, or the next refresh cuts the
      // user off while they are still talking.
      _silenceTimer = Timer(silenceWait, () => _finishListening(epoch, id));
    }
  }

  void _finishListening(int epoch, int id, {bool alreadyClosed = false}) {
    if (!_accepts(epoch, id) || phase == VoicePhase.processing) return;
    _phase = VoicePhase.processing;
    _silenceTimer?.cancel();
    _startTimer?.cancel();
    soundLevel.value = -50;
    _changed();
    if (_audioTurns) {
      _finalTimer?.cancel();
      unawaited(_withAudio(() async {
        String? path;
        try {
          path = await _capture!.stop().timeout(const Duration(seconds: 4));
        } catch (error) {
          debugPrint('Could not finish recording: $error');
        }
        if (!_accepts(epoch, id)) return;
        _listenArmed = false;
        ++_listenId;
        _cancelTimers();
        if (path == null || path.isEmpty) {
          if (++_emptyAttempts <= 2) {
            _scheduleListen(epoch);
          } else {
            _issue = VoiceIssue.noSpeech;
            unawaited(pause(keepIssue: true));
          }
          return;
        }
        _launchTurn(epoch, audioPath: path);
      }));
      return;
    }
    // Moonshine returns the sentence from stop() itself, and that decode can
    // take longer than the system recognizer's trailing-result window.
    if (localRecognizer) {
      if (alreadyClosed) {
        _completeRecognition(epoch, id, countEmpty: _heardPartial);
        return;
      }
      unawaited(_withAudio(() async {
        try {
          if (_accepts(epoch, id)) {
            await _input.stop().timeout(const Duration(seconds: 20));
          }
        } catch (error) {
          if (_accepts(epoch, id)) _fail(VoiceIssue.audioBusy);
          return;
        }
        if (_accepts(epoch, id)) {
          _completeRecognition(epoch, id, countEmpty: _heardPartial);
        }
      }));
      return;
    }
    _finalTimer = Timer(
      finalResultWait,
      () => _completeRecognition(epoch, id, countEmpty: _heardPartial),
    );
    if (alreadyClosed) return;
    unawaited(_withAudio(() async {
      if (_accepts(epoch, id)) {
        await _input.stop().timeout(const Duration(seconds: 4));
      }
    }).catchError((Object error) {
      if (_accepts(epoch, id)) _fail(VoiceIssue.audioBusy);
    }));
  }

  void finishListening() => _finishListening(_epoch, _listenId);

  void _completeRecognition(int epoch, int id, {bool countEmpty = false}) {
    if (!_accepts(epoch, id)) return;
    _listenArmed = false;
    ++_listenId;
    _cancelTimers();
    if (_transcript.trim().isNotEmpty) {
      _launchTurn(epoch);
      return;
    }
    // error_no_match is a real silence. An empty close before any partial
    // is the recognizer dropping the mic, and must not spend a no-speech
    // strike or the session pauses before the user can talk.
    if (!countEmpty && !_heardPartial) {
      if (++_prematureCloses >= 8) {
        _fail(VoiceIssue.audioBusy);
        return;
      }
      _scheduleListen(epoch);
      return;
    }
    if (++_emptyAttempts <= 2) {
      _scheduleListen(epoch);
    } else {
      _issue = VoiceIssue.noSpeech;
      unawaited(pause(keepIssue: true));
    }
  }

  void _onError(int epoch, int id, String code) {
    if (!_accepts(epoch, id)) return;
    if (code == 'error_no_match' || code == 'error_speech_timeout') {
      _completeRecognition(epoch, id, countEmpty: true);
      return;
    }
    if ((code == 'error_busy' ||
            code == 'error_client' ||
            code == 'error_server_disconnected') &&
        _transientAttempts++ < 1) {
      _listenArmed = false;
      ++_listenId;
      _cancelTimers();
      _scheduleListen(epoch, delay: const Duration(milliseconds: 900));
      return;
    }
    final issue = switch (code) {
      'error_permission' => VoiceIssue.permission,
      'error_network' ||
      'error_network_timeout' ||
      'error_server' =>
        VoiceIssue.network,
      'error_language_not_supported' ||
      'error_language_unavailable' =>
        VoiceIssue.language,
      _ => VoiceIssue.audioBusy,
    };
    _fail(issue);
  }

  void _scheduleListen(int epoch, {Duration? delay}) {
    if (!_current(epoch)) return;
    _phase = VoicePhase.starting;
    soundLevel.value = -50;
    _changed();
    _restartTimer?.cancel();
    _restartTimer = Timer(delay ?? restartDelay, () {
      if (_current(epoch)) unawaited(_beginListening(epoch));
    });
  }

  void _launchTurn(int epoch, {String? audioPath}) {
    final request = _onRequest;
    if (!_current(epoch) || request == null || _turnDone != null) return;
    final text = _transcript.trim();
    if (text.isEmpty && audioPath == null) return;
    _listenArmed = false;
    ++_listenId;
    _cancelTimers();
    // A real request resets the streak: silence and transient-retry counters
    // only bound CONSECUTIVE failures. In audio mode `_onResult` never runs,
    // so without this reset the counters could never fall between turns and
    // every later hiccup immediately paused the session as no-speech.
    _emptyAttempts = 0;
    _transientAttempts = 0;
    _prematureCloses = 0;
    _lastHeard = text;
    _lastAudioPath = audioPath;
    _phase = VoicePhase.thinking;
    _issue = null;
    soundLevel.value = -50;
    final done = Completer<void>();
    _turnDone = done;
    _changed();
    unawaited(_runTurn(epoch, request, text, done));
  }

  Future<void> _runTurn(int epoch, VoiceRequestHandler request, String text,
      Completer<void> done) async {
    bool current() =>
        _current(epoch) &&
        phase != VoicePhase.paused &&
        phase != VoicePhase.error;
    final reply = VoiceReply(
      isCurrent: current,
      onSpeechFailure: () {
        if (current()) _fail(VoiceIssue.speakerUnavailable);
      },
      speak: (sentence, {first = false}) async {
        if (!current()) return;
        _phase = VoicePhase.speaking;
        _changed();
        if (localRecognizer) await _platform.setPhoneOnlyAudio(true);
        if (!current()) return;
        await _output.speak(sentence, first: first);
        if (current()) {
          _phase = VoicePhase.thinking;
          _changed();
        }
      },
    );
    try {
      await _withAudio(() async {
        if (current()) {
          await _input.cancel().timeout(const Duration(seconds: 4));
        }
      });
      if (!current()) return;
      await request(text, reply);
      if (!current()) return;
      // Completion is tied to the actual last utterance. There is no 30-second
      // polling cutoff that can reopen the mic while the answer is still playing.
      await reply.finish();
    } on VoiceSessionException catch (error) {
      if (current()) _fail(error.issue);
    } catch (error) {
      debugPrint('Voice turn failed: $error');
      if (current()) _fail(VoiceIssue.responseFailed);
    } finally {
      if (identical(_turnDone, done)) _turnDone = null;
      done.complete();
      if (current()) _scheduleListen(epoch);
    }
  }

  void _fail(VoiceIssue issue) {
    ++_epoch;
    ++_listenId;
    _listenArmed = false;
    _cancelTimers();
    if (_turnDone != null) _cancelRequest?.call();
    _phase = VoicePhase.error;
    _issue = issue;
    soundLevel.value = -50;
    _changed();
    unawaited(_stopAudio());
  }

  Future<void> retry() async {
    final owner = _owner;
    final request = _onRequest;
    final cancel = _cancelRequest;
    if (owner == null || request == null || cancel == null) return;
    await start(
        owner: owner,
        onRequest: request,
        cancelRequest: cancel,
        localeId: _localeId,
        // Resuming must stay in the recording mode the session started with:
        // dropping this silently downgraded audio-capable models (LFM3 Omni,
        // Gemma audio) to the system recognizer after every pause/resume or
        // interrupt, so the next turn arrived as text instead of audio.
        audioTurns: _audioTurns);
  }

  /// Tap-to-interrupt is explicit: stop both generation and playback before the
  /// microphone can capture the next request.
  Future<void> interrupt() => retry();

  Future<void> pause({bool interrupted = false, bool keepIssue = false}) async {
    if (!isActive) return;
    ++_command;
    ++_epoch;
    ++_listenId;
    _listenArmed = false;
    _cancelTimers();
    if (_turnDone != null) _cancelRequest?.call();
    _phase = VoicePhase.paused;
    if (!keepIssue) _issue = interrupted ? VoiceIssue.interrupted : null;
    soundLevel.value = -50;
    _changed();
    await _stopAudio();
  }

  Future<void> stop({Object? owner}) async {
    if (owner != null && !identical(_owner, owner)) return;
    ++_command;
    ++_epoch;
    ++_listenId;
    _listenArmed = false;
    _cancelTimers();
    if (_turnDone != null) _cancelRequest?.call();
    _owner = null;
    _phase = VoicePhase.idle;
    _issue = null;
    if (!_disposed) soundLevel.value = -50;
    _changed();
    await _stopAudio();
  }

  /// Swaps the listener and speaker without rebuilding the session the chat
  /// screen is already holding. Used when Settings turns on-device voice off.
  Future<void> replaceEngines({
    required SpeechInput input,
    required SpeechOutput output,
    required bool localRecognizer,
    required Duration recognizerReadyTimeout,
    required Duration speakerReadyTimeout,
  }) async {
    if (isActive) await stop();
    await _closeEngine(_input);
    await _closeEngine(_output);
    _input = input;
    _output = output;
    this.localRecognizer = localRecognizer;
    this.recognizerReadyTimeout = recognizerReadyTimeout;
    this.speakerReadyTimeout = speakerReadyTimeout;
  }

  Future<void> _closeEngine(Object engine) async {
    if (engine is ClosableVoice) await engine.close();
  }

  @override
  void dispose() {
    unawaited(stop());
    unawaited(_closeEngine(_input));
    unawaited(_closeEngine(_output));
    _disposed = true;
    unawaited(_interruptions.cancel());
    soundLevel.dispose();
    super.dispose();
  }
}

/// Streams natural sentences without blocking token generation. Every queued
/// sentence checks its turn's ownership again before touching the speaker.
class VoiceReply {
  VoiceReply(
      {required bool Function() isCurrent,
      required Future<void> Function(String, {bool first}) speak,
      VoidCallback? onSpeechFailure})
      : _isCurrent = isCurrent,
        _speak = speak,
        _onSpeechFailure = onSpeechFailure {
    _text = SpeechTextBuffer(_enqueue);
  }

  final bool Function() _isCurrent;
  final Future<void> Function(String, {bool first}) _speak;
  final VoidCallback? _onSpeechFailure;
  late final SpeechTextBuffer _text;
  Future<void> _tail = Future.value();
  bool _speechFailed = false;
  bool _finished = false;
  int _sentences = 0;
  bool get isCurrent => _isCurrent();

  void addText(String text) {
    if (isCurrent && !_finished) _text.add(text);
  }

  void _enqueue(String sentence) {
    // Decided at enqueue time: a dropped opening sentence stays the opening.
    final opening = _sentences++ == 0;
    _tail = _tail.then((_) async {
      if (!isCurrent || _speechFailed) return;
      try {
        await _speak(sentence, first: opening);
      } catch (_) {
        _speechFailed = true;
        if (isCurrent) _onSpeechFailure?.call();
      }
    });
  }

  Future<void> finish() async {
    if (!_finished) {
      _finished = true;
      _text.finish();
    }
    await _tail;
    if (_speechFailed && isCurrent) {
      throw const VoiceSessionException(VoiceIssue.speakerUnavailable);
    }
  }
}
