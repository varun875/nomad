import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Which GPU backend the desktop runtime should request.
enum DesktopGpuBackendSetting { auto, vulkan, cuda }

/// Decision + installer for the optional Windows CUDA sidecar.
///
/// Vulkan ships inside llamadart's default Windows bundle, so `auto` already
/// lands on it. CUDA exists only once the pinned `windows-x64-cuda12` sidecar
/// archive is downloaded and extracted next to the app's other native
/// libraries, so it is offered in Settings as an explicit, size-labelled
/// download whose SHA-256 is verified before anything is extracted.
class DesktopGpuService {
  DesktopGpuService._();

  /// SharedPreferences key holding a [DesktopGpuBackendSetting] name.
  static const prefKey = 'desktop_gpu_backend';

  /// The native tag llamadart 0.24.0 pins (llama.cpp v1.1.0-4). The sidecar
  /// must match it or the engine refuses the module.
  static const llamaCppTag = 'v1.1.0-4';
  static const cudaArchiveKey = 'windows-x64-cuda12';
  static const cudaSidecarSha256 =
      '92992200fccb171b71479c45e3524c7299f7c8c57605c99a3b3b23a124324b6c';

  /// Pure decision: which backend to request for the given setting. CUDA is
  /// honoured only when the sidecar is installed; otherwise the caller gets
  /// the engine default (Vulkan where bundled).
  static GpuBackend resolveBackend(
    DesktopGpuBackendSetting setting, {
    required bool cudaInstalled,
  }) {
    switch (setting) {
      case DesktopGpuBackendSetting.cuda:
        return cudaInstalled ? GpuBackend.cuda : GpuBackend.auto;
      case DesktopGpuBackendSetting.vulkan:
        return GpuBackend.vulkan;
      case DesktopGpuBackendSetting.auto:
        return GpuBackend.auto;
    }
  }

  static DesktopGpuBackendSetting readSetting(SharedPreferences prefs) {
    final raw = prefs.getString(prefKey);
    return DesktopGpuBackendSetting.values.firstWhere(
      (value) => value.name == raw,
      orElse: () => DesktopGpuBackendSetting.auto,
    );
  }

  /// The sidecar release URL for the pinned native tag.
  static String cudaSidecarUrl() =>
      'https://github.com/leehack/llamadart-native/releases/download/'
      '$llamaCppTag/llamadart-native-$cudaArchiveKey-$llamaCppTag.tar.gz';

  /// Advertised download size from the release server, so the Settings
  /// prompt can show the real cost before anything is fetched.
  static Future<int?> cudaSidecarSizeBytes() async {
    if (!Platform.isWindows) return null;
    final client = HttpClient();
    try {
      final request = await client.openUrl('HEAD', Uri.parse(cudaSidecarUrl()));
      final response = await request.close();
      final length = response.contentLength;
      await response.drain<void>();
      return length > 0 ? length : null;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  /// Directories the llama.cpp runtime searches for backend modules,
  /// mirroring llamadart's Windows resolution order minus the env overrides
  /// (those are fixed at process start and cannot be changed from Dart).
  static List<Directory> candidateModuleDirs() {
    final dirs = <Directory>[
      File(Platform.resolvedExecutable).parent,
      Directory.current,
    ];
    var dir = Directory.current;
    for (var i = 0; i < 4; i++) {
      final cache = Directory(
        '${dir.path}${Platform.pathSeparator}.dart_tool${Platform.pathSeparator}'
        'llamadart${Platform.pathSeparator}native_bundles_v2',
      );
      if (cache.existsSync()) dirs.add(cache);
      final parent = dir.parent;
      if (parent.path == dir.path) break;
      dir = parent;
    }
    return dirs;
  }

  /// True when the CUDA backend module is already installed beside the app.
  static bool cudaModuleInstalled() {
    if (!Platform.isWindows) return false;
    for (final dir in candidateModuleDirs()) {
      if (File(
        '${dir.path}${Platform.pathSeparator}ggml-cuda.dll',
      ).existsSync()) {
        return true;
      }
    }
    return false;
  }

  /// True when a ggml device reports an NVIDIA GPU. Vulkan device names
  /// embed the adapter name, e.g. "Vulkan0 (NVIDIA GeForce RTX 4050)".
  /// Reuses the live engine when one exists, else probes with a temporary
  /// one that is disposed immediately.
  static Future<bool> detectNvidiaGpu({LlamaEngine? engine}) async {
    if (!Platform.isWindows) return false;
    if (engine != null) return _probeNvidia(engine);
    final probe = LlamaEngine(LlamaBackend());
    try {
      return await _probeNvidia(probe);
    } finally {
      try {
        await probe.dispose();
      } catch (_) {
        // A probe that fails to dispose must not break Settings.
      }
    }
  }

  static Future<bool> _probeNvidia(LlamaEngine engine) async {
    try {
      final devices = await engine.listGpuDevices();
      return devices.any((d) => d.name.toLowerCase().contains('nvidia'));
    } catch (_) {
      return false;
    }
  }

  /// Downloads the pinned sidecar, verifies its SHA-256, then extracts it
  /// next to the app's other native libraries with the system tar (ships
  /// with Windows 10+). Throws a readable [FileSystemException] on a hash
  /// mismatch or an unwritable install location.
  static Future<void> downloadCudaSidecar({
    void Function(double progress)? onProgress,
  }) async {
    final targetDir = File(Platform.resolvedExecutable).parent;
    if (!_isWritableDirectory(targetDir)) {
      throw FileSystemException(
        'Nomad cannot write next to its own libraries. Install Nomad in a '
        'user-writable folder (not Program Files) to enable CUDA.',
        targetDir.path,
      );
    }
    final url = cudaSidecarUrl();
    final client = HttpClient();
    Directory? tempDir;
    try {
      final request = await client.getUrl(Uri.parse(url));
      final response = await request.close();
      if (response.statusCode != 200) {
        throw FileSystemException(
          'CUDA sidecar download failed (HTTP ${response.statusCode}).',
          url,
        );
      }
      final total = response.contentLength > 0 ? response.contentLength : null;
      tempDir = await Directory.systemTemp.createTemp('nomad-cuda');
      final archiveFile = File(
        '${tempDir.path}${Platform.pathSeparator}sidecar.tar.gz',
      );
      final sink = archiveFile.openWrite();
      var received = 0;
      try {
        await for (final chunk in response) {
          sink.add(chunk);
          received += chunk.length;
          if (total != null) onProgress?.call(received / total);
        }
        await sink.flush();
        await sink.close();
      } catch (_) {
        try {
          await sink.close();
        } catch (_) {
          // The original error matters more than the close failure.
        }
        rethrow;
      }
      final digest = await sha256.bind(archiveFile.openRead()).first;
      if (digest.toString() != cudaSidecarSha256) {
        throw FileSystemException(
          'The CUDA sidecar failed its SHA-256 check; the download was '
          'discarded. Try again or report it.',
          archiveFile.path,
        );
      }
      final result = await Process.run(
        'tar',
        ['-xzf', archiveFile.path, '-C', targetDir.path],
      );
      if (result.exitCode != 0) {
        throw FileSystemException(
          'Extracting the CUDA sidecar failed: '
          '${(result.stderr as String?)?.toString() ?? result.exitCode}',
          targetDir.path,
        );
      }
    } finally {
      if (tempDir != null) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {
          // A leftover temp archive is harmless.
        }
      }
      client.close();
    }
  }

  static bool _isWritableDirectory(Directory dir) {
    try {
      final probe = File(
        '${dir.path}${Platform.pathSeparator}.nomad_write_probe',
      );
      probe.writeAsStringSync('x');
      probe.deleteSync();
      return true;
    } catch (_) {
      return false;
    }
  }
}
