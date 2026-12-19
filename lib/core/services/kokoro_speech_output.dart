import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'local_voice_models.dart';
import 'sherpa_runtime.dart';
import 'speech_input_service.dart';

/// Kokoro int8 reads each finished sentence. Two threads keep it off the
/// pair of fast cores Steady is using to write the reply.
class KokoroSpeechOutput implements SpeechOutput, ClosableVoice {
  sherpa.OfflineTts? _tts;
  AudioPlayer? _player;
  Completer<void>? _done;
  int _generation = 0;
  int _speaker = 0;
  bool _ready = false;
  bool _closed = false;

  @override
  Future<bool> initialize({required String localeId}) async {
    if (_closed) return false;
    if (_ready) {
      _speaker = kokoroSpeakerForLocale(localeId);
      return true;
    }
    try {
      final paths = await LocalVoiceModels.instance.ensureReady();
      if (_closed) return false;
      ensureSherpa();
      _tts ??= sherpa.OfflineTts(
        sherpa.OfflineTtsConfig(
          model: sherpa.OfflineTtsModelConfig(
            kokoro: sherpa.OfflineTtsKokoroModelConfig(
              model: paths.kokoroModel,
              voices: paths.kokoroVoices,
              tokens: paths.kokoroTokens,
              dataDir: paths.espeakData,
            ),
            numThreads: 2,
          ),
        ),
      );
      _speaker = kokoroSpeakerForLocale(localeId);
      _ready = true;
      return true;
    } catch (error) {
      debugPrint('Could not prepare the on-device voice: $error');
      return false;
    }
  }

  @override
  Future<void> speak(String text, {bool first = false}) async {
    final spoken = text.trim();
    if (spoken.isEmpty) return;
    final tts = _tts;
    if (!_ready || tts == null) {
      throw StateError('Spoken replies are not available.');
    }
    final generation = ++_generation;
    final audio = tts.generate(text: spoken, sid: _speaker, speed: 1.0);
    if (generation != _generation) return;
    if (audio.samples.isEmpty || audio.sampleRate <= 0) {
      throw StateError('The on-device voice produced no audio.');
    }
    final path = await _writeWav(audio.samples, audio.sampleRate);
    if (generation != _generation) {
      await _delete(path);
      return;
    }
    try {
      await _play(path, generation);
    } finally {
      await _delete(path);
    }
  }

  Future<void> _play(String path, int generation) async {
    final player = _player ??= AudioPlayer();
    try {
      await player.setAudioContext(
        AudioContext(
          android: const AudioContextAndroid(
            stayAwake: true,
            contentType: AndroidContentType.speech,
            usageType: AndroidUsageType.assistanceNavigationGuidance,
            audioFocus: AndroidAudioFocus.none,
          ),
        ),
      );
    } catch (error) {
      debugPrint('Could not set the voice playback route: $error');
    }
    final done = Completer<void>();
    _done = done;
    final subscription = player.onPlayerComplete.listen((_) {
      if (!done.isCompleted) done.complete();
    });
    try {
      await player.play(DeviceFileSource(path));
      if (generation != _generation) return;
      await done.future.timeout(const Duration(seconds: 90));
    } on TimeoutException {
      await player.stop();
      throw StateError('The on-device voice stopped responding.');
    } finally {
      await subscription.cancel();
      if (identical(_done, done)) _done = null;
    }
  }

  Future<String> _writeWav(Float32List samples, int sampleRate) async {
    final pcm = Int16List(samples.length);
    for (var i = 0; i < samples.length; i++) {
      pcm[i] = (samples[i].clamp(-1.0, 1.0) * 32767).round();
    }
    final dataBytes = pcm.length * 2;
    final header = ByteData(44);
    void ascii(int offset, String value) {
      for (var i = 0; i < value.length; i++) {
        header.setUint8(offset + i, value.codeUnitAt(i));
      }
    }

    ascii(0, 'RIFF');
    header.setUint32(4, 36 + dataBytes, Endian.little);
    ascii(8, 'WAVE');
    ascii(12, 'fmt ');
    header.setUint32(16, 16, Endian.little);
    header.setUint16(20, 1, Endian.little);
    header.setUint16(22, 1, Endian.little);
    header.setUint32(24, sampleRate, Endian.little);
    header.setUint32(28, sampleRate * 2, Endian.little);
    header.setUint16(32, 2, Endian.little);
    header.setUint16(34, 16, Endian.little);
    ascii(36, 'data');
    header.setUint32(40, dataBytes, Endian.little);

    final dir = await getTemporaryDirectory();
    final file = File(
      '${dir.path}/nomad_kokoro_${DateTime.now().microsecondsSinceEpoch}.wav',
    );
    final bytes = BytesBuilder(copy: false);
    bytes.add(header.buffer.asUint8List());
    bytes.add(pcm.buffer.asUint8List(pcm.offsetInBytes, dataBytes));
    await file.writeAsBytes(bytes.takeBytes(), flush: true);
    return file.path;
  }

  Future<void> _delete(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (error) {
      debugPrint('Could not delete spoken audio: $error');
    }
  }

  @override
  Future<void> stop() async {
    ++_generation;
    final done = _done;
    if (done != null && !done.isCompleted) done.complete();
    try {
      await _player?.stop();
    } catch (error) {
      debugPrint('Could not stop the on-device voice: $error');
    }
  }

  @override
  Future<void> close() async {
    _closed = true;
    _ready = false;
    await stop();
    await _player?.dispose();
    _player = null;
    _tts?.free();
    _tts = null;
  }
}
