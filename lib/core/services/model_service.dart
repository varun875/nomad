import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import '../models/hf_model.dart';
import 'device_info_service.dart';

class ModelService {
  static const _channel = MethodChannel('com.varun.nomad/storage');

  /// Desktop models are shared with the standalone Nomad Code server at
  /// Documents/Nomad/models. Mobile models remain private to the app.
  static Future<Directory> getModelDirectory() async {
    final documents = await getApplicationDocumentsDirectory();
    final isDesktop =
        Platform.isWindows || Platform.isLinux || Platform.isMacOS;
    return Directory(
        '${documents.path}/${isDesktop ? 'Nomad/models' : 'models'}');
  }

  // Nomad lineup (Unsloth, Liquid Fusion, Nanbeige & PrismML GGUFs)
  static final List<HFModel> _allModels = [
    HFModel(
      id: 'nomad-lite-qwen-3.5-0.8b',
      name: 'Nomad Lite',
      baseModel: 'Qwen 3.5 0.8B',
      description:
          'Ultra-lightweight vision model under 1B parameters. Fast inference with image understanding. Perfect for devices with limited RAM.',
      sizeMB: 533,
      totalBytes: 532517120,
      mmprojBytes: 204987232,
      requiredRAM: 3,
      speed: 5.0,
      quality: 4.0,
      capabilities: ['chat', 'vision', 'speed', 'low-ram'],
    ),
    HFModel(
      id: 'nomad-steady-lfm3-2b',
      name: 'Nomad Steady',
      baseModel: 'Liquid Fusion VL 2B (Q4_K_M)',
      description:
          'Liquid Fusion VL 2B, a community fusion of Liquid AI LFM3-1.7B and LFM3-VL-2B. Vision and tool use in one 2B model. The phone download is the Q4_K_M file.',
      sizeMB: 1049,
      totalBytes: 1099628224,
      mmprojBytes: 378996320,
      requiredRAM: 4,
      speed: 4.5,
      quality: 4.6,
      capabilities: ['chat', 'vision', 'reasoning', 'balanced'],
    ),
    HFModel(
      id: 'nomad-smart-nanbeige43-3b',
      name: 'Nomad Smart',
      baseModel: 'Nanbeige4.3 3B (Q4_K_M)',
      description:
          'Nanbeige 4.3 3B for harder questions and longer reasoning. Text only. The file is 2.6 GB, so a 6 GB phone can slow down or get killed while it loads.',
      sizeMB: 2664,
      totalBytes: 2793675360,
      requiredRAM: 7,
      speed: 3.5,
      quality: 4.8,
      capabilities: ['chat', 'reasoning'],
    ),
    HFModel(
      id: 'nomad-pro-bonsai25-27b',
      name: 'Nomad Pro',
      baseModel: 'Ternary Bonsai 2.5 27B (Q2_0)',
      description:
          'PrismML Ternary Bonsai 2.5 27B - a ternary agentic model at 1.76 bits per weight. FP16-level agentic tool calling, 90% of FP16 agentic coding, 262K context and a native vision tower. Requires 16GB RAM.',
      sizeMB: 7319,
      totalBytes: 7673194848,
      mmprojBytes: 629246976,
      requiredRAM: 16,
      speed: 2.5,
      quality: 5.5,
      capabilities: [
        'chat',
        'expert',
        'reasoning',
        'coding',
        'agentic',
        'tools'
      ],
    ),
  ];

  static Future<int> getDeviceRAM() => DeviceInfo.deviceRamGB();

  static Future<Map<String, int>> getStorageSpace() async {
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        final result = await _channel.invokeMethod('getStorageSpace');
        final total = (result['total'] as int);
        final free = (result['free'] as int);
        return {'total': total, 'free': free};
      } catch (_) {
        return {'total': 0, 'free': 0};
      }
    }
    return _getDesktopStorage();
  }

  static Future<Map<String, int>> _getDesktopStorage() async {
    try {
      if (Platform.isLinux || Platform.isMacOS) {
        final home = Platform.environment['HOME'] ?? '/';
        final result = await Process.run('df', ['-B1', home]);
        if (result.exitCode == 0) {
          final lines = result.stdout.toString().split('\n');
          if (lines.length > 1) {
            final parts = lines[1].split(RegExp(r'\s+'));
            if (parts.length >= 4) {
              final total = int.tryParse(parts[1]);
              final used = int.tryParse(parts[2]);
              final avail = int.tryParse(parts[3]);
              if (total != null && avail != null) {
                return {'total': total, 'free': avail};
              }
              if (total != null && used != null) {
                return {'total': total, 'free': total - used};
              }
            }
          }
        }
      }
      if (Platform.isWindows) {
        final result = await Process.run('powershell', [
          '-Command',
          r"Get-CimInstance Win32_LogicalDisk -Filter 'DeviceID=''C:''' | ForEach-Object { '{0} {1}' -f $_.FreeSpace, $_.Size }"
        ]);
        if (result.exitCode == 0) {
          final parts = result.stdout.toString().trim().split(RegExp(r'\s+'));
          if (parts.length >= 2) {
            final free = int.tryParse(parts[0]);
            final total = int.tryParse(parts[1]);
            if (total != null && free != null) {
              return {'total': total, 'free': free};
            }
          }
        }
      }
    } catch (_) {}
    return {'total': 0, 'free': 0};
  }

  /// Pure RAM filter used by [getAvailableModels]. Unit-testable without
  /// touching platform channels.
  ///
  /// 3GB: Nomad Lite
  /// 4GB: Nomad Lite + Nomad Steady (Liquid Fusion VL 2B)
  /// 7GB: + Nomad Smart
  /// 16GB+: All models including Nomad Pro (Ternary Bonsai 2.5 27B)
  static List<HFModel> filterByRam(List<HFModel> models, int ramGB) {
    return models.where((m) => m.requiredRAM <= ramGB).toList();
  }

  /// Get models available for the device's RAM.
  ///
  /// Desktop always has enough RAM for these small models; filtering is only
  /// relevant on mobile. [ramGB] can be injected for testing/preview.
  static Future<List<HFModel>> getAvailableModels({int? ramGB}) async {
    // Keep every model visible so users can explicitly test the limits of
    // their device. The pure filterByRam helper remains available for tests.
    return List.from(_allModels);
  }

  /// Safe onboarding choices; the full library remains visible separately.
  static Future<List<HFModel>> getRecommendedModels({int? ramGB}) async {
    if (ramGB == null && !Platform.isAndroid && !Platform.isIOS) {
      return getAvailableModels();
    }
    return filterByRam(_allModels, ramGB ?? await getDeviceRAM());
  }

  /// Get all models (for settings/models page)
  static List<HFModel> getAllModels() => List.from(_allModels);

  static HFModel? catalogModel(String id) {
    for (final model in _allModels) {
      if (model.id == id) return model;
    }
    return null;
  }

  /// True when an installed download is older than the current catalog entry.
  ///
  /// A finished download may store either the model-file size or the combined
  /// model-plus-projector size on [HFModel.totalBytes], so both count as a
  /// match for the current catalog.
  static bool hasCatalogUpdate(HFModel installed) {
    if (!installed.downloaded) return false;
    final catalog = catalogModel(installed.id);
    if (catalog == null) return false;
    if (installed.baseModel != catalog.baseModel) return true;
    if (installed.mmprojBytes != catalog.mmprojBytes) return true;
    final installedBytes = installed.totalBytes;
    final catalogBytes = catalog.totalBytes;
    if (installedBytes == null || catalogBytes == null) {
      return installed.sizeMB != catalog.sizeMB;
    }
    if (installedBytes == catalogBytes) return false;
    final combined = catalogBytes + (catalog.mmprojBytes ?? 0);
    return installedBytes != combined;
  }

  /// Whether the model takes audio input directly (omni models) instead of
  /// relying on the device's speech recognizer.
  static bool supportsAudio(String modelId) {
    for (final model in _allModels) {
      if (model.id == modelId) return model.capabilities.contains('omni');
    }
    return false;
  }

  static String getDownloadUrl(String modelId) {
    switch (modelId) {
      case 'nomad-lite-qwen-3.5-0.8b':
        return 'https://huggingface.co/unsloth/Qwen3.5-0.8B-GGUF/resolve/main/Qwen3.5-0.8B-Q4_K_M.gguf';
      case 'nomad-steady-lfm3-2b':
        return 'https://huggingface.co/adriandj3/Liquid-Fusion-VL-2B/resolve/main/Liquid-Fusion-VL-2B-Q4_K_M.gguf';
      case 'nomad-smart-nanbeige43-3b':
        return 'https://huggingface.co/Nanbeige/Nanbeige4.3-3B-GGUF/resolve/main/Nanbeige4.3-3B-Q4_K_M.gguf';
      case 'nomad-pro-bonsai25-27b':
        return 'https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF/resolve/main/Ternary-Bonsai-2.5-27B-Q2_0.gguf';
      default:
        return '';
    }
  }

  static String? getMmprojUrl(String modelId) {
    switch (modelId) {
      case 'nomad-lite-qwen-3.5-0.8b':
        return 'https://huggingface.co/unsloth/Qwen3.5-0.8B-GGUF/resolve/main/mmproj-F16.gguf';
      case 'nomad-steady-lfm3-2b':
        return 'https://huggingface.co/adriandj3/Liquid-Fusion-VL-2B/resolve/main/mmproj-Liquid-Fusion-VL-2B-F16.gguf';
      case 'nomad-smart-nanbeige43-3b':
        return null;
      case 'nomad-pro-bonsai25-27b':
        return 'https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF/resolve/main/Ternary-Bonsai-2.5-27B-mmproj-Q8_0.gguf';
      default:
        return null;
    }
  }

  /// Whether the model requires a HuggingFace auth token to download
  static bool modelNeedsAuth(String modelId) => false;

  static String _repoFor(String modelId) {
    switch (modelId) {
      case 'nomad-lite-qwen-3.5-0.8b':
        return 'unsloth/Qwen3.5-0.8B-GGUF';
      case 'nomad-steady-lfm3-2b':
        return 'adriandj3/Liquid-Fusion-VL-2B';
      case 'nomad-smart-nanbeige43-3b':
        return 'Nanbeige/Nanbeige4.3-3B-GGUF';
      case 'nomad-pro-bonsai25-27b':
        return 'prism-ml/Ternary-Bonsai-2.5-27B-GGUF';
      default:
        return '';
    }
  }

  static String _filenameFor(String modelId) {
    switch (modelId) {
      case 'nomad-lite-qwen-3.5-0.8b':
        return 'Qwen3.5-0.8B-Q4_K_M.gguf';
      case 'nomad-steady-lfm3-2b':
        return 'Liquid-Fusion-VL-2B-Q4_K_M.gguf';
      case 'nomad-smart-nanbeige43-3b':
        return 'Nanbeige4.3-3B-Q4_K_M.gguf';
      case 'nomad-pro-bonsai25-27b':
        return 'Ternary-Bonsai-2.5-27B-Q2_0.gguf';
      default:
        return '';
    }
  }

  /// SHA-256 of each downloadable model file, pinned in the app binary.
  ///
  /// These are the *only* trusted checksums. They must never be fetched from
  /// the network at download time: the file and its expected hash would then
  /// come from the same host, letting a tampered repo or MITM satisfy its own
  /// verification. Obtained from each HuggingFace repo's LFS metadata.
  static const _pinnedSha256 = <String, String>{
    'nomad-lite-qwen-3.5-0.8b':
        'bd258782e35f7f458f8aced1adc053e6e92e89bc735ba3be89d38a06121dc517',
    'nomad-steady-lfm3-2b':
        '1e6ff29fd5e3748de091724ec6ff6ede22102668c10ce7cf45eefe014c44d670',
    'nomad-smart-nanbeige43-3b':
        '13e6af49c47760a4f05cb438ca6d0828ff351f937e9f3fd78ae87a54b23c67d8',
    'nomad-pro-bonsai25-27b':
        '84496171ca79d4d33fb45612a2afd8303ec494baf916281023b7dc9cb3b3b9fa',
  };

  /// SHA-256 of each multimodal projector (mmproj) GGUF, downloaded alongside
  /// its model. Pinned for the same reason as [_pinnedSha256].
  static const _pinnedMmprojSha256 = <String, String>{
    'nomad-lite-qwen-3.5-0.8b':
        '56e4c6cfe73b0c82e3e82bc518d7591997e61d81f723fc41a586f4fa69ea2453',
    'nomad-steady-lfm3-2b':
        'af1c740ea59f8bb935a18f6113dada82485dbc6e20b1f8839276ee9538f9eb6d',
    'nomad-pro-bonsai25-27b':
        '6807ede61d570bb86ba34b756a0fa109edc33668604de867c6ea6d8f1d631903',
  };

  static String? pinnedSha256For(String modelId) => _pinnedSha256[modelId];

  static String? pinnedMmprojSha256For(String modelId) =>
      _pinnedMmprojSha256[modelId];

  static String repoFor(String modelId) => _repoFor(modelId);
  static String filenameFor(String modelId) => _filenameFor(modelId);
}
