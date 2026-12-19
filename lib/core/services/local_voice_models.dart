import 'dart:io';

import 'package:archive/archive.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'speech_input_service.dart';
import 'tts_service.dart';

/// On-device voice is the listener and speaker Nomad uses unless the user
/// turns it off. The system recognizer and system voice stay available.
class OnDeviceVoice {
  static const preferenceKey = 'onDeviceVoice';

  /// True until the user chooses the system voice in Settings.
  static bool enabled = true;

  /// Set from app startup once the native engines can be constructed.
  /// Tests leave this false and keep the system voice.
  static bool enginesReady = false;

  static SpeechInput Function() createInput = SystemSpeechInput.new;
  static SpeechOutput Function() createOutput = TtsService.new;

  static bool get active => enabled && enginesReady;

  static void load(SharedPreferences prefs) {
    enabled = prefs.getBool(preferenceKey) ?? true;
  }

  static SpeechInput input() => active ? createInput() : SystemSpeechInput();

  static SpeechOutput output() => active ? createOutput() : TtsService();

  static Duration get recognizerReadyTimeout => active
      ? const Duration(minutes: 5)
      : const Duration(seconds: 45);

  static Duration get speakerReadyTimeout =>
      active ? const Duration(minutes: 3) : const Duration(seconds: 12);
}

/// Kokoro v0.19 speaker ids. British locales use Emma; every other locale
/// uses the American female voice, which is the clearest English default.
int kokoroSpeakerForLocale(String localeId) {
  final tag = localeId.toLowerCase().replaceAll('_', '-');
  if (tag.startsWith('en-gb') || tag.startsWith('en-uk')) return 7;
  return 0;
}

/// Downloads Moonshine Base (English, quantized) and the Kokoro int8 voice
/// into app storage. The APK does not contain either model.
class LocalVoiceModels {
  LocalVoiceModels._();

  static final LocalVoiceModels instance = LocalVoiceModels._();

  /// Shown on the voice panel while the first download is running.
  static final progress = ValueNotifier<String?>(null);

  static const _moonshineUrl =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-moonshine-base-en-quantized-2026-02-27.tar.bz2';
  static const _kokoroUrl =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kokoro-int8-en-v0_19.tar.bz2';

  Future<LocalVoicePaths>? _preparing;

  Future<LocalVoicePaths> ensureReady() => _preparing ??= _run();

  Future<LocalVoicePaths> _run() async {
    try {
      final paths = await _prepare();
      progress.value = null;
      return paths;
    } catch (_) {
      _preparing = null;
      progress.value = null;
      rethrow;
    }
  }

  Future<LocalVoicePaths> _prepare() async {
    final root = await _root();
    final moonshineDir = Directory(p.join(root.path, 'moonshine'));
    final kokoroDir = Directory(p.join(root.path, 'kokoro'));
    await moonshineDir.create(recursive: true);
    await kokoroDir.create(recursive: true);

    if (!_hasMoonshine(moonshineDir)) {
      await _requireNetwork();
      final archive = File(p.join(root.path, 'moonshine-base-en.tar.bz2'));
      progress.value = 'Downloading the listener…';
      await _download(
        _moonshineUrl,
        archive,
        90 * 1024 * 1024,
        (fraction) {
          progress.value =
              'Downloading the listener… ${(fraction * 100).round()}%';
        },
      );
      progress.value = 'Unpacking the listener…';
      await _extractTarBz2(archive, moonshineDir);
      if (await archive.exists()) await archive.delete();
    }

    var paths = _pathsIn(moonshineDir, kokoroDir);
    if (paths != null) {
      await _deleteUnusedListener(root);
      progress.value = null;
      return paths;
    }
    await _requireNetwork();
    final archive = File(p.join(root.path, 'kokoro-int8-en-v0_19.tar.bz2'));
    progress.value = 'Downloading the voice…';
    await _download(
      _kokoroUrl,
      archive,
      60 * 1024 * 1024,
      (fraction) {
        progress.value = 'Downloading the voice… ${(fraction * 100).round()}%';
      },
    );
    progress.value = 'Unpacking the voice…';
    await _extractTarBz2(archive, kokoroDir);
    if (await archive.exists()) await archive.delete();
    paths = _pathsIn(moonshineDir, kokoroDir);
    progress.value = null;
    if (paths == null) {
      throw StateError('The on-device voice files did not unpack.');
    }
    await _deleteUnusedListener(root);
    return paths;
  }

  bool _hasMoonshine(Directory dir) {
    final encoder = _findNamed(dir, 'encoder_model.ort');
    final decoder = _findNamed(dir, 'decoder_model_merged.ort');
    final tokens = _findNamed(dir, 'tokens.txt');
    if (encoder == null || decoder == null || tokens == null) return false;
    return encoder.lengthSync() >= 20 * 1024 * 1024 &&
        decoder.lengthSync() >= 80 * 1024 * 1024 &&
        tokens.lengthSync() >= 100 * 1024;
  }

  Future<void> _deleteUnusedListener(Directory root) async {
    final old = Directory(p.join(root.path, 'zipformer'));
    if (!await old.exists()) return;
    try {
      await old.delete(recursive: true);
    } catch (_) {}
  }

  LocalVoicePaths? _pathsIn(Directory moonshineDir, Directory kokoroDir) {
    final encoder = _findNamed(moonshineDir, 'encoder_model.ort');
    final decoder = _findNamed(moonshineDir, 'decoder_model_merged.ort');
    final tokens = _findNamed(moonshineDir, 'tokens.txt');
    if (encoder == null ||
        decoder == null ||
        tokens == null ||
        encoder.lengthSync() < 20 * 1024 * 1024 ||
        decoder.lengthSync() < 80 * 1024 * 1024 ||
        tokens.lengthSync() < 100 * 1024) {
      return null;
    }
    final model = _findNamed(kokoroDir, 'model.int8.onnx');
    final voices = _findNamed(kokoroDir, 'voices.bin');
    final kokoroTokens = _findNamed(kokoroDir, 'tokens.txt');
    final espeak = _findNamedDirectory(kokoroDir, 'espeak-ng-data');
    if (model == null ||
        voices == null ||
        kokoroTokens == null ||
        espeak == null) {
      return null;
    }
    return LocalVoicePaths(
      moonshineEncoder: encoder.path,
      moonshineDecoder: decoder.path,
      moonshineTokens: tokens.path,
      kokoroModel: model.path,
      kokoroVoices: voices.path,
      kokoroTokens: kokoroTokens.path,
      espeakData: espeak.path,
    );
  }

  Future<Directory> _root() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'voice'));
    await dir.create(recursive: true);
    return dir;
  }

  Future<void> _requireNetwork() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('downloadsRequireWifi') != true) return;
    final results = await Connectivity().checkConnectivity();
    final onWifi = results.contains(ConnectivityResult.wifi) ||
        results.contains(ConnectivityResult.ethernet);
    if (!onWifi) {
      throw StateError(
        'Voice files download on Wi-Fi only. Connect to Wi-Fi, or turn that off in Settings.',
      );
    }
  }

  Future<void> _download(
    String url,
    File dest,
    int minimumBytes,
    void Function(double fraction) onFraction,
  ) async {
    final part = File('${dest.path}.part');
    if (await part.exists()) await part.delete();
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 30);
    try {
      final request = await client.getUrl(Uri.parse(url));
      request.followRedirects = true;
      final response = await request.close();
      if (response.statusCode != 200) {
        throw StateError(
            'Could not download ${p.basename(dest.path)} (${response.statusCode}).');
      }
      final total = response.contentLength;
      final sink = part.openWrite();
      var received = 0;
      try {
        await for (final chunk in response) {
          sink.add(chunk);
          received += chunk.length;
          if (total > 0) onFraction(received / total);
        }
      } finally {
        await sink.close();
      }
      if (received < minimumBytes) {
        await part.delete();
        throw StateError('${p.basename(dest.path)} download was incomplete.');
      }
      if (await dest.exists()) await dest.delete();
      await part.rename(dest.path);
    } catch (error) {
      if (await part.exists()) await part.delete();
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _extractTarBz2(File archiveFile, Directory dest) async {
    final decoded = BZip2Decoder().decodeBytes(
      await archiveFile.readAsBytes(),
      maxOutputSize: 512 * 1024 * 1024,
    );
    final archive = TarDecoder().decodeBytes(decoded);
    for (final entry in archive.files) {
      if (!entry.isFile) continue;
      final name = entry.name.replaceAll('\\', '/');
      if (name.contains('..') || name.startsWith('/')) continue;
      final out = File(p.join(dest.path, name));
      await out.parent.create(recursive: true);
      await out.writeAsBytes(entry.content as List<int>);
    }
  }

  File? _findNamed(Directory root, String name) {
    if (!root.existsSync()) return null;
    for (final entity in root.listSync(recursive: true)) {
      if (entity is File && p.basename(entity.path) == name) return entity;
    }
    return null;
  }

  Directory? _findNamedDirectory(Directory root, String name) {
    if (!root.existsSync()) return null;
    for (final entity in root.listSync(recursive: true)) {
      if (entity is Directory && p.basename(entity.path) == name) {
        return entity;
      }
    }
    return null;
  }
}

class LocalVoicePaths {
  const LocalVoicePaths({
    required this.moonshineEncoder,
    required this.moonshineDecoder,
    required this.moonshineTokens,
    required this.kokoroModel,
    required this.kokoroVoices,
    required this.kokoroTokens,
    required this.espeakData,
  });

  final String moonshineEncoder;
  final String moonshineDecoder;
  final String moonshineTokens;
  final String kokoroModel;
  final String kokoroVoices;
  final String kokoroTokens;
  final String espeakData;
}
