import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:record/record.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'local_voice_models.dart';
import 'sherpa_runtime.dart';
import 'speech_input_service.dart';

/// Moonshine Base listens through the phone mic. It is an offline model,
/// so the words on screen are refreshed from the audio so far while the
/// user is still talking, then replaced by the finished sentence on pause.
class MoonshineSpeechInput implements SpeechInput, ClosableVoice {
  MoonshineSpeechInput({AudioRecorder? recorder}) : _injected = recorder;

  final AudioRecorder? _injected;
  late final AudioRecorder _created = AudioRecorder();
  AudioRecorder get _recorder => _injected ?? _created;

  sherpa.OfflineRecognizer? _recognizer;
  StreamSubscription<Uint8List>? _audio;
  final BytesBuilder _pcm = BytesBuilder(copy: false);
  VoiceResultCallback? _onResult;
  void Function(String)? _onStatus;
  VoiceErrorCallback? _onError;
  void Function(double)? _onSoundLevel;
  Future<void>? _activeFinish;
  Future<void> _recognizerQueue = Future<void>.value();
  Timer? _previewTimer;
  int _lastPreviewBytes = 0;
  bool _previewRunning = false;
  int _stableSamples = 0;
  String _stableText = '';
  int _generation = 0;
  bool _open = false;
  bool _closed = false;
  bool _loggedAudio = false;
  bool _heardSpeech = false;
  double _speechMs = 0;
  double _silenceMs = 0;
  double _capturedMs = 0;

  static const _speechDbfs = -40.0;
  static const _silenceDbfs = -48.0;
  static const _silenceHoldMs = 900.0;
  static const _minSpeechMs = 300.0;
  static const _maxCaptureMs = 45000.0;

  @override
  Future<bool> initialize() async {
    if (_closed) return false;
    try {
      if (!await _recorder.hasPermission()) return false;
      final paths = await LocalVoiceModels.instance.ensureReady();
      if (_closed) return false;
      ensureSherpa();
      _recognizer ??= sherpa.OfflineRecognizer(
        sherpa.OfflineRecognizerConfig(
          model: sherpa.OfflineModelConfig(
            moonshine: sherpa.OfflineMoonshineModelConfig(
              encoder: paths.moonshineEncoder,
              mergedDecoder: paths.moonshineDecoder,
            ),
            tokens: paths.moonshineTokens,
            numThreads: 2,
            debug: false,
            modelType: 'moonshine',
          ),
        ),
      );
      return true;
    } catch (error) {
      debugPrint('Could not prepare the on-device listener: $error');
      return false;
    }
  }

  @override
  Future<bool> get hasPermission => _recorder.hasPermission(request: false);

  @override
  Future<void> listen({
    required VoiceResultCallback onResult,
    required void Function(String) onStatus,
    required VoiceErrorCallback onError,
    required void Function(double) onSoundLevel,
    required String localeId,
  }) async {
    final pending = _activeFinish;
    if (pending != null) await pending;
    final generation = ++_generation;
    _onResult = onResult;
    _onStatus = onStatus;
    _onError = onError;
    _onSoundLevel = onSoundLevel;
    await _haltCapture();
    if (generation != _generation || _recognizer == null) return;
    _pcm.clear();
    _loggedAudio = false;
    _heardSpeech = false;
    _speechMs = 0;
    _silenceMs = 0;
    _capturedMs = 0;
    _lastPreviewBytes = 0;
    _previewRunning = false;
    _stableSamples = 0;
    _stableText = '';
    _open = true;
    final pcm = await _recorder.startStream(await _micConfig());
    if (generation != _generation) {
      await _haltCapture();
      return;
    }
    _audio = pcm.listen(
      (chunk) => _onAudio(generation, chunk),
      onError: (Object error) {
        debugPrint('On-device listener mic error: $error');
        if (generation == _generation) {
          _onError?.call('error_audio_error', false);
        }
      },
    );
    _previewTimer?.cancel();
    _previewTimer = Timer.periodic(const Duration(milliseconds: 700), (_) {
      unawaited(_preview(generation));
    });
    _onStatus?.call('listening');
  }

  /// Plain phone-mic capture. Pinning a device makes Android rebuild
  /// AudioRecord, and the recorder's default policy then pauses the take.
  Future<RecordConfig> _micConfig() async {
    return const RecordConfig(
      encoder: AudioEncoder.pcm16bits,
      sampleRate: 16000,
      numChannels: 1,
      echoCancel: false,
      noiseSuppress: false,
      autoGain: false,
      audioInterruption: AudioInterruptionMode.none,
      audioRouteChange: AudioRouteChangeMode.follow,
      androidConfig: AndroidRecordConfig(
        manageBluetooth: false,
        audioSource: AndroidAudioSource.mic,
        audioManagerMode: AudioManagerMode.modeNormal,
      ),
    );
  }

  void _onAudio(int generation, Uint8List bytes) {
    if (!_open || generation != _generation || bytes.length < 2) return;
    if (!_loggedAudio) {
      _loggedAudio = true;
      debugPrint('On-device listener is receiving microphone audio.');
    }
    _pcm.add(bytes);
    final dbfs = _dbfs(bytes);
    _onSoundLevel?.call(dbfs + 30);
    final chunkMs = (bytes.length ~/ 2) / 16.0;
    _capturedMs += chunkMs;
    if (dbfs > _speechDbfs) {
      _heardSpeech = true;
      _silenceMs = 0;
      _speechMs += chunkMs;
    } else if (_heardSpeech && dbfs < _silenceDbfs) {
      _silenceMs += chunkMs;
    } else {
      _silenceMs = 0;
    }
    final paused = _heardSpeech &&
        _speechMs >= _minSpeechMs &&
        _silenceMs >= _silenceHoldMs;
    final full = _heardSpeech && _capturedMs >= _maxCaptureMs;
    if (!paused && !full) return;
    _open = false;
    unawaited(_finish(emitFinal: true));
  }

  @override
  Future<void> stop() => _finish(emitFinal: true);

  @override
  Future<void> cancel() => _finish(emitFinal: false);

  Future<void> _preview(int generation) async {
    if (!_open || generation != _generation || !_heardSpeech || _previewRunning) {
      return;
    }
    // Half a second of new audio is enough for the next refresh. A shorter
    // gap spends the whole turn inside the recognizer.
    if (_pcm.length < _lastPreviewBytes + 16000) return;
    _previewRunning = true;
    final pcm = _pcm.toBytes();
    try {
      final text = await _queue(() {
        if (!_open || generation != _generation) return '';
        return _transcribe(pcm);
      });
      if (!_open || generation != _generation || text.isEmpty) return;
      _lastPreviewBytes = pcm.length;
      _onResult?.call(text, false);
    } catch (error) {
      debugPrint('On-device listener preview failed: $error');
    } finally {
      _previewRunning = false;
    }
  }

  Future<T> _queue<T>(T Function() action) {
    final done = Completer<T>();
    _recognizerQueue = _recognizerQueue.then((_) async {
      if (_closed) {
        done.completeError(StateError('listener closed'));
        return;
      }
      try {
        done.complete(action());
      } catch (error, stack) {
        done.completeError(error, stack);
      }
    });
    return done.future;
  }

  Future<void> _finish({required bool emitFinal}) {
    final running = _activeFinish;
    if (running != null) return running;
    _previewTimer?.cancel();
    _previewTimer = null;
    _open = false;
    final generation = _generation;
    late final Future<void> task;
    task = _finishBody(generation: generation, emitFinal: emitFinal);
    _activeFinish = task;
    return task.whenComplete(() {
      if (identical(_activeFinish, task)) _activeFinish = null;
    });
  }

  Future<void> _finishBody({
    required int generation,
    required bool emitFinal,
  }) async {
    await _haltCapture();
    if (generation != _generation || _closed) return;
    final pcm = _pcm.takeBytes();
    if (!emitFinal || pcm.length < 16000 * 2 * _minSpeechMs / 1000) return;
    String text;
    try {
      text = await _queue(() => _transcribe(pcm, log: true));
    } catch (error) {
      debugPrint('On-device listener could not transcribe: $error');
      if (generation == _generation && !_closed) {
        _onError?.call('error_audio_error', false);
      }
      return;
    }
    if (generation != _generation || _closed) return;
    if (text.isNotEmpty) {
      debugPrint('On-device listener transcribed ${text.length} characters.');
    }
    _onResult?.call(text, true);
  }

  /// This Moonshine export crashes inside ONNX once a clip passes about
  /// 9.3 seconds, and sherpa then returns an empty sentence. Stay under
  /// that by decoding eight-second pieces, cut on the quietest moment
  /// near each boundary so a word is less likely to be sliced in half.
  static const _maxDecodeSamples = 8 * 16000;

  String _transcribe(Uint8List pcm, {bool log = false}) {
    final recognizer = _recognizer;
    if (recognizer == null) return '';
    final samples = _floats(pcm);
    if (samples.isEmpty) return '';
    if (log) {
      debugPrint(
        'On-device listener decoding ${(samples.length / 16000).toStringAsFixed(1)} seconds.',
      );
    }
    // Keep already-decoded pieces. Only the newest stretch is run again,
    // so a long sentence does not re-decode from the beginning every refresh.
    while (samples.length - _stableSamples > _maxDecodeSamples) {
      final start = _stableSamples;
      final end = _quietCut(samples, start, start + _maxDecodeSamples);
      if (end <= start) break;
      final piece = _decodeSamples(recognizer, samples.sublist(start, end));
      if (piece.isNotEmpty) {
        _stableText = _stableText.isEmpty ? piece : '$_stableText $piece';
      }
      _stableSamples = end;
    }
    final tail = samples.sublist(_stableSamples);
    if (tail.length < 1600) return _stableText;
    final live = _decodeSamples(recognizer, tail);
    if (live.isEmpty) return _stableText;
    if (_stableText.isEmpty) return live;
    return '$_stableText $live';
  }

  int _quietCut(Float32List samples, int start, int proposedEnd) {
    final searchFrom = math.max(start + 16000, proposedEnd - 16000);
    var best = proposedEnd;
    var bestEnergy = double.infinity;
    const frame = 480;
    for (var i = searchFrom; i + frame <= proposedEnd; i += frame) {
      var energy = 0.0;
      for (var j = 0; j < frame; j++) {
        final sample = samples[i + j];
        energy += sample * sample;
      }
      if (energy < bestEnergy) {
        bestEnergy = energy;
        best = i;
      }
    }
    return best;
  }

  String _decodeSamples(sherpa.OfflineRecognizer recognizer, Float32List samples) {
    final stream = recognizer.createStream();
    try {
      stream.acceptWaveform(samples: samples, sampleRate: 16000);
      recognizer.decode(stream);
      return recognizer.getResult(stream).text.trim();
    } finally {
      stream.free();
    }
  }

  Float32List _floats(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    final samples = Float32List(bytes.length ~/ 2);
    for (var i = 0; i < samples.length; i++) {
      samples[i] = data.getInt16(i * 2, Endian.little) / 32768.0;
    }
    return samples;
  }

  double _dbfs(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    final count = bytes.length ~/ 2;
    if (count == 0) return -100;
    var sum = 0.0;
    for (var i = 0; i < count; i++) {
      final sample = data.getInt16(i * 2, Endian.little) / 32768.0;
      sum += sample * sample;
    }
    final rms = math.sqrt(sum / count);
    return 20 * math.log(rms + 1e-8) / math.ln10;
  }

  Future<void> _haltCapture() async {
    final audio = _audio;
    _audio = null;
    await audio?.cancel();
    try {
      if (await _recorder.isRecording()) await _recorder.stop();
    } catch (error) {
      debugPrint('Could not stop the on-device listener: $error');
    }
  }

  @override
  Future<void> close() async {
    _closed = true;
    await cancel();
    _recognizer?.free();
    _recognizer = null;
  }
}
