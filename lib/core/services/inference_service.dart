import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:llamadart/llamadart.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'desktop_gpu_service.dart';
import 'device_info_service.dart';
import 'model_service.dart';
import 'assistant_harness.dart';
import 'performance_service.dart';
import '../utils/logger.dart';
import '../utils/pre_load_cleanup.dart';

class InferenceService implements SingleTurnInference {
  static const generationThreadsPreference = 'inferenceGenerationThreads';

  /// SharedPreferences key counting in-flight native model loads. A counter
  /// left behind means the process died mid-load (typically an OOM kill during
  /// auto-restore); two in a row mark a crash loop so startup can fall back to
  /// a small model instead of dying again. Cleared on load success or a
  /// handled load failure.
  static const loadCrashGuardKey = 'modelLoadCrashGuard';
  static final InferenceService _instance = InferenceService._internal();
  factory InferenceService() => _instance;
  InferenceService._internal({
    LlamaEngine Function()? engineFactory,
    bool? mobile,
    Future<int> Function()? readRam,
    Future<DeviceMemory?> Function()? readMemory,
  }) : _engineFactory = engineFactory ?? (() => LlamaEngine(LlamaBackend())),
       _isMobile = mobile ?? (Platform.isAndroid || Platform.isIOS),
       _readRam = readRam ?? ModelService.getDeviceRAM,
       _readMemory = readMemory ?? DeviceInfo.memorySnapshot {
    unawaited(LlamaLogging.configure(level: LlamaLogLevel.none));
  }

  @visibleForTesting
  InferenceService.forTesting({
    required LlamaEngine Function() engineFactory,
    int ramGB = 4,
    bool mobile = true,
    Future<DeviceMemory?> Function()? readMemory,
  }) : this._internal(
         engineFactory: engineFactory,
         mobile: mobile,
         readRam: () async => ramGB,
         readMemory: readMemory ?? (() async => null),
       );

  final LlamaEngine Function() _engineFactory;
  final bool _isMobile;
  final Future<int> Function() _readRam;
  final Future<DeviceMemory?> Function() _readMemory;
  LlamaEngine? _engine;
  String? _loadedModelPath;
  String? _availableMmProjPath;
  String? _loadedMmProjPath;
  bool _lowRamModel = false;
  bool _releaseProjectorAfterTurn = false;
  bool _generating = false;
  bool _cancelRequested = false;
  Completer<void>? _generationIdle;
  bool _releaseRequested = false;
  Future<void> _modelLifecycle = Future<void>.value();

  bool get isGenerating => _generating;

  void _setGenerating(bool value) {
    if (_generating == value) return;
    _generating = value;
    if (value) {
      _generationIdle ??= Completer<void>();
    } else {
      final idle = _generationIdle;
      _generationIdle = null;
      if (idle != null && !idle.isCompleted) idle.complete();
    }
  }

  /// Stops native prefill, decode, and any following tool round. Cancelling
  /// only the Dart stream leaves the engine inside prompt eval, a tool call,
  /// or projector unload, so [isGenerating] stays true after the UI has moved
  /// on. The future completes when that in-flight turn releases the engine.
  @override
  Future<void> cancelGeneration() {
    _cancelRequested = true;
    final engine = _engine;
    if (engine != null) {
      try {
        engine.cancelGeneration();
      } catch (error) {
        Log.d('Inference', 'Could not cancel native generation: $error');
      }
    }
    return _generationIdle?.future ?? Future<void>.value();
  }

  static String _modelFileStem(String path) =>
      path.replaceAll('\\', '/').split('/').last.replaceAll('.gguf', '');

  double _lastPromptTokPerSec = 0;
  double _lastOutputTokPerSec = 0;
  String? _lastResolvedBackendName;
  int _lastPromptTokens = 0;
  int _lastOutputTokens = 0;

  double get lastPromptTokPerSec => _lastPromptTokPerSec;
  double get lastOutputTokPerSec => _lastOutputTokPerSec;
  int get lastPromptTokens => _lastPromptTokens;

  /// Backend name the last successful load resolved to, from the
  /// engine's load report (for example "Vulkan (Vulkan0)"). Null until
  /// a report is available; Settings shows it.
  String? get lastResolvedBackendName => _lastResolvedBackendName;

  int get lastOutputTokens => _lastOutputTokens;

  bool get isLoaded => _engine != null && _loadedModelPath != null;

  String? get modelName {
    final path = _loadedModelPath;
    if (path == null) return null;
    return _modelFileStem(path);
  }

  String? get modelPath => _loadedModelPath;

  int get contextSize => _contextSize ?? 2048;
  int? _contextSize;

  /// Count the "performance" (big) cores for a map of physical CPU index ->
  /// max frequency in kHz. A core counts as performance when it runs within
  /// 90% of the fastest core on the chip (e.g. Dimensity 6300: A76 @ 2.4GHz
  /// counts, A55 @ 2.0GHz at ~83% does not). Pure and unit-testable.
  static int countPerformanceCores(Map<int, int> cpuMaxFreqKhz) {
    if (cpuMaxFreqKhz.isEmpty) return 0;
    final frequencies = cpuMaxFreqKhz.values.toList()
      ..sort((a, b) => b.compareTo(a));
    final peak = frequencies.first;
    if (peak <= 0) return 0;
    return frequencies.where((f) => f * 10 >= peak * 9).length;
  }

  /// Best-effort read of per-CPU max frequencies on Android via sysfs.
  /// Returns null when unavailable (non-Android or sandboxed) so callers fall
  /// back to the total processor count. The scan is cached: the sysfs walk is
  /// synchronous disk I/O and must not repeat on every model load.
  static Map<int, int>? _cachedMaxCpuFrequencies;

  static Map<int, int>? _readMaxCpuFrequencies() {
    if (_cachedMaxCpuFrequencies != null) return _cachedMaxCpuFrequencies;
    if (!Platform.isAndroid) return null;
    try {
      final result = <int, int>{};
      for (var i = 0; i < 128; i++) {
        final cpuDir = Directory('/sys/devices/system/cpu/cpu$i');
        if (!cpuDir.existsSync()) {
          if (result.isNotEmpty) break;
          continue;
        }
        final freqFile = File(
          '/sys/devices/system/cpu/cpu$i/cpufreq/cpuinfo_max_freq',
        );
        if (freqFile.existsSync()) {
          final value = int.tryParse(freqFile.readAsStringSync().trim());
          if (value != null && value > 0) {
            result[i] = value;
          }
        }
      }
      _cachedMaxCpuFrequencies = result.isEmpty ? null : result;
      return _cachedMaxCpuFrequencies;
    } catch (_) {
      _cachedMaxCpuFrequencies = null;
      return null;
    }
  }

  /// Resolve the generation thread count from the performance-core count and
  /// the platform processor count. Pure and unit-testable so every chip
  /// topology can be verified off-device.
  ///
  /// When [performanceCores] is known (Android sysfs), use the performance
  /// cores plus a small number of efficiency cores. On hybrid mobile CPUs,
  /// limiting decode to only the fast cores can leave too much compute unused;
  /// using every core can starve Flutter and increase thermal throttling. The
  /// 2+6 Dimensity layout therefore starts at four threads, while larger
  /// performance clusters can use more. Without detection it falls back to a
  /// processor-derived estimate that reserves headroom for Flutter's UI/raster
  /// threads.
  static int resolveOptimalThreads({
    required bool constrained,
    required int processors,
    int? performanceCores,
  }) {
    if (performanceCores != null && performanceCores > 0) {
      // Small performance clusters benefit from two additional efficiency
      // workers. This gives a 2+6 layout four decode threads, while a phone
      // with four or more performance cores stays on that cluster and avoids
      // oversubscribing the CPU.
      final hybridTarget = performanceCores == 1
          ? 2
          : (performanceCores == 2 ? 4 : performanceCores);
      return hybridTarget.clamp(2, processors).clamp(2, 8);
    }
    if (processors <= 2) return processors;
    final target = constrained ? processors - 2 : processors - 1;
    return target.clamp(2, constrained ? 4 : 8);
  }

  /// Resolve the thread count for prompt/batch evaluation. Unlike single-token
  /// decode, batched prompt eval parallelizes well across *all* cores — every
  /// thread works on an independent slice of the batch, so spreading it over
  /// big + little cores yields ~4-6x faster TTFT on big.LITTLE chips without
  /// triggering the MediaTek #21763 throughput collapse (which only hits
  /// per-token decode). Pure and unit-testable.
  static int resolveOptimalBatchThreads({required int processors}) {
    return processors.clamp(2, 16);
  }

  static int _optimalBatchThreads() {
    final processors = Platform.numberOfProcessors;
    final threads = resolveOptimalBatchThreads(processors: processors);
    Log.d(
      'Inference',
      'Batch threads (prompt eval): $processors cores -> $threads threads',
    );
    return threads;
  }

  static Future<int?> _generationThreadOverride() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getInt(generationThreadsPreference);
    if (value == null || !const [2, 4, 6, 8].contains(value)) return null;
    return value;
  }

  /// Detects 32-bit ARMv7 native code from the process's loaded-library map.
  /// 64-bit ART loads libraries out of `/lib/arm64/` inside the APK, while
  /// 32-bit devices use `/lib/arm/`. ARMv7 has a far smaller L2 cache than
  /// modern arm64 chips, so callers shrink the native batch to fit it. When
  /// the markers are absent (unknown platform), defaults to 64-bit behavior.
  /// Pure and unit-testable.
  static bool classifiesAsArmv7(List<String> mapsLines) {
    for (final line in mapsLines) {
      if (line.contains('/lib/arm64/')) return false;
      if (line.contains('/lib/arm/')) return true;
    }
    return false;
  }

  static bool? _cachedArmv7;

  static bool _detectArmv7() {
    if (!Platform.isAndroid) return false;
    final cached = _cachedArmv7;
    if (cached != null) return cached;
    try {
      final detected = classifiesAsArmv7(
        File('/proc/self/maps').readAsLinesSync(),
      );
      _cachedArmv7 = detected;
      return detected;
    } catch (_) {
      _cachedArmv7 = false;
      return false;
    }
  }

  static int _optimalGenerationThreads(bool constrained) {
    int? performanceCores;
    if (Platform.isAndroid) {
      final frequencies = _readMaxCpuFrequencies();
      if (frequencies != null) {
        final detected = countPerformanceCores(frequencies);
        if (detected > 0) {
          performanceCores = detected;
        }
      }
    }
    final processors = Platform.numberOfProcessors;
    final threads = resolveOptimalThreads(
      constrained: constrained,
      processors: processors,
      performanceCores: performanceCores,
    );
    Log.d(
      'Inference',
      'Threads: $performanceCores perf-cores/$processors cores -> $threads threads',
    );
    return threads;
  }

  Future<T> _withModelLifecycle<T>(Future<T> Function() action) {
    final result = _modelLifecycle.then((_) => action());
    // The caller gets the error; the queue itself must remain usable.
    _modelLifecycle = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return result;
  }

  Future<String> loadModel(String localPath) {
    if (_generating) {
      return Future.error(
        StateError(
          'Finish or stop the current response before loading another model.',
        ),
      );
    }
    return _withModelLifecycle(() => _loadModelInternal(localPath));
  }

  /// Conservative preflight estimates, not a promise that an allocation fits.
  /// mmap already defaults to on; weights still need resident working memory.
  static String? allocationError({
    required int ramGB,
    required int allocationBytes,
    int? requiredRAM,
    DeviceMemory? memory,
    bool projector = false,
  }) {
    if (ramGB > 4) return null;
    const mib = 1024 * 1024;
    // 1100 MiB leaves room for the Liquid Fusion VL 2B Q4_K_M file
    // (about 1049 MiB) and still rejects the larger Smart and Pro files.
    if (!projector &&
        ((requiredRAM != null && requiredRAM > ramGB) ||
            allocationBytes > 1100 * mib)) {
      return 'This model is too large for the safe profile on a $ramGB GB phone. '
          'Choose Nomad Lite. Your downloaded file is kept.';
    }
    final reserve = (projector ? 256 : 512) * mib;
    if (memory != null &&
        (memory.lowMemory ||
            memory.availableBytes < allocationBytes + reserve)) {
      return projector
          ? 'Not enough free RAM for image processing. Close other apps, use Nomad Lite, or send text only.'
          : 'Not enough free RAM to load this model safely. Close other apps or choose Nomad Lite.';
    }
    return null;
  }

  Future<String> _loadModelInternal(String localPath) async {
    final stat = await File(localPath).stat();
    if (stat.type != FileSystemEntityType.file) {
      throw Exception('Model file not found: $localPath');
    }

    if (_loadedModelPath == localPath && _engine != null) {
      return localPath;
    }

    final ram = _isMobile ? await _readRam() : 0;
    int? requiredRAM;
    final modelId = localPath
        .replaceAll('\\', '/')
        .split('/')
        .last
        .replaceAll('.gguf', '');
    for (final model in ModelService.getAllModels()) {
      if (model.id == modelId) requiredRAM = model.requiredRAM;
    }
    if (_isMobile) {
      final error = allocationError(
        ramGB: ram,
        allocationBytes: stat.size,
        requiredRAM: requiredRAM,
      );
      if (error != null) throw StateError(error);
    }

    // Free the old context before allocating a replacement or checking free RAM.
    await _unloadModelInternal();
    if (_isMobile && ram <= 4) {
      final error = allocationError(
        ramGB: ram,
        allocationBytes: stat.size,
        requiredRAM: requiredRAM,
        memory: await _readMemory(),
      );
      if (error != null) throw StateError(error);
    }

    final fileSizeMB = stat.size ~/ (1024 * 1024);
    final mmProjPath = localPath.replaceAll('.gguf', '.mmproj');
    final hasVision = await File(mmProjPath).exists();

    // Dynamically scale context size based on platform and available RAM to optimize memory on mobile
    int ctx = 2048;
    if (_isMobile) {
      if (ram <= 4) {
        // 1536 keeps prompt-evaluation peaks (history + web_search tool
        // rounds) inside the safe profile on <= 4 GB phones.
        ctx = 1536;
      } else if (ram <= 8) {
        // Lite stays at 4096. Steady-sized files (~1 GB) use 3072 on 6–8 GB
        // phones such as the Dimensity 6300 M06: one step up from 2500, and
        // about 150 MB less KV than 4096. Smart and Pro stay at 2500.
        if (fileSizeMB < 1000) {
          ctx = 4096;
        } else if (fileSizeMB < 2000) {
          ctx = 3072;
        } else {
          ctx = 2500;
        }
      } else {
        // High-end mobile devices (12GB+ RAM): 4096 context for all models
        ctx = 4096;
      }
    } else {
      // Desktop platforms: keep high context size since there is plenty of memory and swap space
      ctx = fileSizeMB < 300 ? 4096 : (fileSizeMB < 1000 ? 6144 : 8192);
    }

    // Configure model with optimized parameters:
    // - On mobile: enable Flash Attention and Q8_0 KV Cache quantization to reduce RAM by 50%
    final isMobile = _isMobile;
    final constrained = isMobile && ram <= 8;
    final lowEnd = isMobile && ram <= 4;
    final threadOverride = await _generationThreadOverride();
    final generationThreads =
        threadOverride ?? _optimalGenerationThreads(constrained);
    final batchThreads = _optimalBatchThreads();
    // 32-bit ARMv7 devices typically carry a ~256KB-1MB L2 per core; keep the
    // native batch small enough to stay resident instead of thrashing it.
    // Low-end (<= 4 GB) phones get the same n_batch = 64 profile to prevent
    // OOM spikes during web_search tool calls.
    final armv7 = Platform.isAndroid && _detectArmv7();
    // Large models on constrained (6-8GB) phones use the smaller 128/64
    // profile you requested - saves ~200MB peak during prefill vs 256/128.
    final isLargeConstrained = constrained && fileSizeMB >= 1000;
    final batchSize = armv7 || lowEnd
        ? 64
        : (isLargeConstrained ? 128 : (constrained ? 256 : 1024));
    final microBatchSize = armv7 || lowEnd
        ? 32
        : (isLargeConstrained ? 64 : (constrained ? 128 : 512));
    // Free render-side memory (image cache, idle creation webviews) before the
    // native allocation so the weights have the largest possible runway.
    PreLoadCleanup.run();

    final prefs = await SharedPreferences.getInstance();
    final loadCrashes = prefs.getInt(loadCrashGuardKey) ?? 0;
    // Persisted before the native load: a crash mid-load leaves the counter
    // behind, which is exactly what the guard must observe. The counter is
    // restored only when every attempt has failed; a mid-attempt fallback is
    // a handled error, not a crash.
    await prefs.setInt(loadCrashGuardKey, loadCrashes + 1);

    // Desktop GPU plan. Vulkan ships inside llamadart's Windows bundle, so
    // the engine default already lands on it. CUDA runs only when the pinned
    // windows-x64-cuda12 sidecar is installed, which Settings offers as an
    // explicit download. The layer count is no longer guessed from system
    // RAM: every layer is requested and the VRAM fit offloads only what
    // actually fits free device memory.
    GpuBackend requestedBackend = GpuBackend.auto;
    GpuMemoryFit? vramFit;
    int gpuLayers = 0;
    if (!isMobile) {
      gpuLayers = ModelParams.maxGpuLayers;
      vramFit = const GpuMemoryFit();
      final setting = DesktopGpuService.readSetting(prefs);
      final cudaInstalled = DesktopGpuService.cudaModuleInstalled();
      if (setting == DesktopGpuBackendSetting.cuda && !cudaInstalled) {
        Log.d(
          'Inference',
          'CUDA selected but the sidecar is not installed; using the default backend.',
        );
      }
      requestedBackend = DesktopGpuService.resolveBackend(
        setting,
        cudaInstalled: cudaInstalled,
      );
    }

    Future<String> attemptLoad({
      required GpuBackend backend,
      required int layers,
      required GpuMemoryFit? fit,
    }) async {
      final engine = _engineFactory();
      try {
        await engine.setModel(
          LlamaModel(ModelSource.path(localPath)),
          params: ModelParams(
            contextSize: ctx,
            gpuLayers: layers,
            preferredBackend: backend,
            gpuMemoryFit: fit,
            // Prompt eval decodes a whole batch at once and parallelizes cleanly
            // across every core (big + little) for fast time-to-first-token, while
            // generation stays pinned to the big cores only: decode is bandwidth
            // bound and spilling to little cores both slows it and — on MediaTek —
            // can collapse throughput ~100x (llama.cpp #21763) and heat the chip.
            numberOfThreads: generationThreads,
            numberOfThreadsBatch: batchThreads,
            batchSize: batchSize,
            microBatchSize: microBatchSize,
            flashAttention: isMobile
                ? FlashAttention.enabled
                : FlashAttention.auto,
            cacheTypeK: isMobile ? KvCacheType.q8_0 : KvCacheType.f16,
            cacheTypeV: isMobile ? KvCacheType.q8_0 : KvCacheType.f16,
            // Keep weights mmapped so Android can page out cold tensors instead
            // of forcing resident allocations into lmkd; never mlock on mobile.
            useMmap: true,
            useMlock: false,
          ),
        );

        Log.d(
          'Inference',
          'Model loaded: ${_modelFileStem(localPath)} (${fileSizeMB}MB) '
              'backend=${isMobile ? 'cpu' : backend.name} '
              'ctx=$ctx threads=$generationThreads'
              '${threadOverride == null ? '' : ' (override)'} '
              'batchThreads=$batchThreads '
              'batch=$batchSize ubatch=$microBatchSize gpuLayers=$layers '
              'vramFit=${fit != null} '
              'fa=${isMobile ? 'on' : 'auto'} '
              'kv=${isMobile ? 'q8_0' : 'f16'} armv7=$armv7',
        );

        // Surface what the engine actually resolved (backend, offloaded
        // layers, devices) rather than only what was requested.
        try {
          final report = await engine.getLoadReport();
          if (report != null) {
            _lastResolvedBackendName = report.backendName;
            Log.d(
              'Inference',
              'resolved: backend=${report.backendName} '
                  'gpuLayers=${report.gpuLayers} '
                  'ctx=${report.contextSize ?? '-'} '
                  'adjustments=${report.adjustments.isEmpty ? 'none' : report.adjustments.map((a) => a.kind.name).join(', ')}',
            );
          }
        } catch (_) {
          // The load report is optional; never fail a load over logging.
        }

        // On low-RAM phones the F16 vision encoder (~0.5-1GB) competes with the
        // model for memory even during text-only chats. Defer it until the first
        // image message instead of preloading it eagerly.
        String? availableMmProjPath;
        String? loadedMmProjPath;
        if (hasVision) {
          if (isMobile && constrained) {
            availableMmProjPath = mmProjPath;
          } else {
            await engine.loadMultimodalProjectorSource(
              ModelSource.path(mmProjPath),
            );
            loadedMmProjPath = mmProjPath;
          }
        }

        // Publish only a fully initialized engine; failed loads never look ready.
        _engine = engine;
        _availableMmProjPath = availableMmProjPath;
        _loadedMmProjPath = loadedMmProjPath;
        _loadedModelPath = localPath;
        _contextSize = ctx;
        _lowRamModel = lowEnd;
        // Release the projector after each turn on <= 6 GB phones instead of
        // keeping the vision encoder resident between messages.
        _releaseProjectorAfterTurn = isMobile && ram <= 6;
        await prefs.setInt(loadCrashGuardKey, 0);
        return localPath;
      } catch (error) {
        // A handled failure is not a crash. Dispose the failed engine so a
        // fallback attempt starts clean.
        try {
          await engine.dispose();
        } catch (disposeError) {
          Log.e('Inference', 'Failed to clean up a model load', disposeError);
        }
        rethrow;
      }
    }

    // Attempt order: the requested backend with the VRAM fit, then (CUDA
    // only) the shipped Vulkan path with the same fit, then a plain CPU load.
    final attempts = <({GpuBackend backend, int layers, GpuMemoryFit? fit})>[
      (backend: requestedBackend, layers: gpuLayers, fit: vramFit),
      if (!isMobile && requestedBackend == GpuBackend.cuda)
        (backend: GpuBackend.vulkan, layers: gpuLayers, fit: vramFit),
      if (!isMobile) (backend: GpuBackend.auto, layers: 0, fit: null),
    ];
    Object? lastError;
    for (var i = 0; i < attempts.length; i++) {
      final attempt = attempts[i];
      final isLast = i == attempts.length - 1;
      try {
        return await attemptLoad(
          backend: attempt.backend,
          layers: attempt.layers,
          fit: attempt.fit,
        );
      } on LlamaGpuMemoryFitException catch (error) {
        lastError = error;
        if (isLast) {
          await prefs.setInt(loadCrashGuardKey, loadCrashes);
          rethrow;
        }
        Log.d(
          'Inference',
          'VRAM fit refused ${attempt.backend.name}; trying the next backend (${error.toString()}).',
        );
      } catch (error) {
        lastError = error;
        // Vulkan and the default backend fail closed too: a missing driver
        // or a rejected fit must still reach the plain CPU attempt. Stopping
        // at the first non-CUDA error left desktop loads with no fallback.
        if (isLast) {
          await prefs.setInt(loadCrashGuardKey, loadCrashes);
          rethrow;
        }
        Log.d(
          'Inference',
          '${attempt.backend.name} load failed; trying the next backend (${error.toString()}).',
        );
      }
    }
    // Unreachable while attempts is non-empty, but the analyzer still needs
    // an exit here.
    await prefs.setInt(loadCrashGuardKey, loadCrashes);
    throw lastError!;
  }

  /// Pre-warm the engine by loading the model in the background.
  /// Call this on app start so the first message is near-instant.
  Future<void> warmUp(String modelId, {bool allowLowRam = false}) async {
    // Loads the last-used model in the background so it's ready. Startup
    // warm-up skips low-RAM phones; those pre-warm on chat open or input focus
    // via [allowLowRam] instead.
    try {
      if (!allowLowRam && _isMobile && await _readRam() <= 4) return;
      final directory = await ModelService.getModelDirectory();
      final modelPath =
          '${directory.path}/${modelId.replaceAll('/', '_')}.gguf';
      final file = File(modelPath);
      if (!await file.exists()) return;
      // A catalog swap keeps the same file name. Skip warmup when the bytes
      // on disk are still the previous Steady weights.
      for (final model in ModelService.getAllModels()) {
        if (model.id == modelId &&
            model.totalBytes != null &&
            await file.length() != model.totalBytes) {
          return;
        }
      }
      await loadModel(modelPath);
    } catch (_) {
      // Silently ignore — inference will lazy-load if warmup fails
    }
  }

  /// A memory-pressure or settings request never disposes an active decode.
  Future<void> unloadModel() {
    _releaseRequested = true;
    if (_generating) return Future<void>.value();
    return _withModelLifecycle(() async {
      _releaseRequested = false;
      await _unloadModelInternal();
    });
  }

  Future<void> _unloadModelInternal() async {
    final engine = _engine;
    _engine = null;
    _loadedModelPath = null;
    _availableMmProjPath = null;
    _loadedMmProjPath = null;
    _contextSize = null;
    _lowRamModel = false;
    _releaseProjectorAfterTurn = false;
    await engine?.dispose();
  }

  Future<void> _finishGeneration() async {
    try {
      await _withModelLifecycle(() async {
        if (_releaseRequested) {
          _releaseRequested = false;
          await _unloadModelInternal();
        } else if (_releaseProjectorAfterTurn && _loadedMmProjPath != null) {
          final projector = _loadedMmProjPath;
          try {
            await _engine!.unloadMultimodalProjector();
            _loadedMmProjPath = null;
            _availableMmProjPath = projector;
          } catch (_) {
            // If projector cleanup fails, don't keep a partly freed engine.
            await _unloadModelInternal();
            rethrow;
          }
        }
      });
    } catch (error) {
      Log.e('Inference', 'Native resource cleanup failed', error);
    } finally {
      _setGenerating(false);
      // Pressure may arrive while projector cleanup is awaiting native code.
      if (_releaseRequested) {
        try {
          await unloadModel();
        } catch (error) {
          Log.e('Inference', 'Deferred model cleanup failed', error);
        }
      }
    }
  }

  /// Create a completion stream from pre-built messages and tools.
  /// Used by NomadCodeAgent which manages its own conversation context.
  Stream<LlamaCompletionChunk>? createStream({
    required List<LlamaChatMessage> messages,
    List<ToolDefinition>? tools,
    required String localPath,
    double temp = 0.0,
  }) {
    try {
      if (_generating || _loadedModelPath != localPath || _engine == null) {
        return null;
      }

      const stopSequences = ["<|im_end|>", "<|endoftext|>"];

      final params = GenerationParams(
        temp: temp,
        maxTokens: 4096,
        stopSequences: stopSequences,
        streamBatchTokenThreshold: 4,
        streamBatchByteThreshold: 128,
        reusePromptPrefix: true,
        penalty: 1.0,
      );

      Stream<LlamaCompletionChunk> run() async* {
        if (_generating) throw StateError('Another response is still running.');
        _setGenerating(true);
        _cancelRequested = false;
        try {
          await _modelLifecycle;
          if (_cancelRequested) return;
          if (_loadedModelPath != localPath || _engine == null) {
            throw StateError('Load the selected model before generating.');
          }
          yield* _engine!.create(messages, params: params, tools: tools);
        } finally {
          await _finishGeneration();
        }
      }

      return run();
    } catch (e) {
      return null;
    }
  }

  /// Decode speed after the first token. The engine's duration starts when
  /// prompt ingestion starts, so dividing completion tokens by that whole
  /// span folds the prefill wait into the number and a short reply looks
  /// like a fraction of a token per second.
  static double? computeDecodeTokPerSec({
    required int completionTokens,
    required Duration? duration,
    required Duration? timeToFirstToken,
  }) {
    if (completionTokens <= 0 || duration == null) return null;
    final totalMs = duration.inMilliseconds;
    final ttftMs = timeToFirstToken?.inMilliseconds ?? 0;
    final decodeMs = totalMs - ttftMs;
    if (decodeMs < 50) return null;
    return completionTokens / (decodeMs / 1000.0);
  }

  /// Retain the newest conversation turns whose content fits within
  /// [maxChars], in chronological order. The newest turn is always kept even
  /// if it alone exceeds the budget, so the model never runs with empty
  /// context. Pure and unit-testable.
  static List<Map<String, String>> trimHistoryForContext(
    List<Map<String, String>> history,
    int maxChars,
  ) {
    if (history.isEmpty) return [];
    int historyChars = 0;
    final retained = <Map<String, String>>[];
    // Iterate from the newest turn so stale context is dropped first and the
    // most relevant recent messages are always kept.
    for (final turn in history.reversed) {
      final role = turn['role'] ?? 'user';
      final content = turn['content'] ?? '';
      // Include role tag overhead (~8 chars) so token estimate isn't under-counted for tools/roles.
      final turnChars = content.length + role.length + 8;
      if (retained.isNotEmpty && historyChars + turnChars > maxChars) {
        break;
      }
      historyChars += turnChars;
      retained.add({'role': role, 'content': content});
    }
    return retained.reversed.toList();
  }

  _LiveChat? _liveChat;

  Stream<String> streamChat({
    required String modelId,
    required String prompt,
    String? localPath,
    String? systemPrompt,
    List<Map<String, String>> history = const [],
    int maxTokens = 4096,
    List<String>? imagePaths,
    List<String>? audioPaths,
    List<ToolDefinition>? tools,
    ThinkingBudget? thinkingBudget,
  }) async* {
    if (_generating) {
      yield 'Error: Another response is still running. Finish or stop it before sending again.';
      return;
    }
    try {
      await beginChat(
        modelId: modelId,
        prompt: prompt,
        localPath: localPath,
        systemPrompt: systemPrompt,
        history: history,
        maxTokens: maxTokens,
        imagePaths: imagePaths,
        audioPaths: audioPaths,
        thinkingBudget: thinkingBudget,
        tools: tools,
      );
      await for (final event in runSingleTurn(tools: null)) {
        if (event is SingleTurnContentDelta) {
          yield event.text;
        } else if (event is SingleTurnFailure) {
          yield event.message;
        }
      }
    } catch (e) {
      final text = e.toString().replaceFirst('Bad state: ', '');
      yield text.startsWith('Error:') ? text : 'Error: $text';
    } finally {
      await endChat();
    }
  }

  @override
  Future<void> beginChat({
    required String modelId,
    required String prompt,
    String? localPath,
    String? systemPrompt,
    List<Map<String, String>> history = const [],
    int maxTokens = 4096,
    List<String>? imagePaths,
    List<String>? audioPaths,
    ThinkingBudget? thinkingBudget,
    List<ToolDefinition>? tools,
  }) async {
    if (_generating) {
      throw StateError(
        'Another response is still running. Finish or stop it before sending again.',
      );
    }
    _setGenerating(true);
    _cancelRequested = false;
    try {
      if (localPath == null || !(await File(localPath).exists())) {
        throw StateError('Local model file not found at $localPath.');
      }
      await _withModelLifecycle(() => _loadModelInternal(localPath));
      if (_cancelRequested) return;

      if (_engine == null) {
        throw StateError('Failed to load model engine.');
      }

      // Load the projector lazily on low-RAM phones: the mmproj was deferred
      // at model load time and is only needed for media messages.
      final hasAudio = audioPaths != null && audioPaths.isNotEmpty;
      final hasImages = imagePaths != null && imagePaths.isNotEmpty;
      if (hasImages || hasAudio) {
        if (_lowRamModel && (imagePaths?.length ?? 0) > 1) {
          throw StateError('Use one image at a time on a low-memory phone.');
        }
        final mmProjPath = localPath.replaceAll('.gguf', '.mmproj');
        final mediaAvailable =
            _availableMmProjPath != null ||
            _loadedMmProjPath != null ||
            await File(mmProjPath).exists();
        if (!mediaAvailable) {
          throw StateError(
            hasAudio
                ? 'The current model cannot hear audio.'
                : 'The current model does not support image input. Switch to a vision-capable model or remove the attached image.',
          );
        }
        if (_availableMmProjPath != null && _loadedMmProjPath == null) {
          if (_lowRamModel) {
            final error = allocationError(
              ramGB: await _readRam(),
              allocationBytes: await File(_availableMmProjPath!).length(),
              memory: await _readMemory(),
              projector: true,
            );
            if (error != null) {
              throw StateError(error);
            }
          }
          await _engine!.loadMultimodalProjectorSource(
            ModelSource.path(_availableMmProjPath!),
          );
          _loadedMmProjPath = _availableMmProjPath;
        }
      }
      if (_cancelRequested) return;

      final messages = <LlamaChatMessage>[];

      final effectiveSystem =
          systemPrompt ??
          "You are Nomad, an on-device AI. Answer concisely. Stop after answering.";
      messages.add(
        LlamaChatMessage.fromText(
          role: LlamaChatRole.system,
          text: effectiveSystem,
        ),
      );

      // Include tool definition chars so the budget doesn't under-count
      // agentic prompts.
      final toolChars =
          tools?.fold<int>(
            0,
            (s, t) => s + t.name.length + t.description.length + 16,
          ) ??
          0;
      // Leave room for a real reply. The old budget was a flat 55% of the
      // window for history alone, so the system prompt, tools, and the new
      // question could fill a phone's context. The engine then spent minutes
      // evaluating a prompt that had almost no tokens left to write.
      const charsPerToken = 3.5;
      const safetyTokens = 128;
      final outputReserve = _isMobile ? 256 : 512;
      final fixedTokens =
          ((effectiveSystem.length + prompt.length + toolChars) / charsPerToken)
              .ceil();
      final historyTokenBudget =
          contextSize - fixedTokens - outputReserve - safetyTokens;
      if (historyTokenBudget < 32) {
        throw StateError(
          "This chat filled the model's memory, so it can't write a reply. Start a new chat.",
        );
      }
      final maxHistoryChars = (historyTokenBudget * charsPerToken).floor();
      final retainedHistory = trimHistoryForContext(history, maxHistoryChars);
      int historyChars = 0;
      for (final turn in retainedHistory) {
        final role = turn['role'] ?? 'user';
        final content = turn['content'] ?? '';
        historyChars += content.length + role.length + 8;
        messages.add(
          LlamaChatMessage.fromText(
            role: role == 'assistant'
                ? LlamaChatRole.assistant
                : LlamaChatRole.user,
            text: content,
          ),
        );
      }

      if (hasImages || hasAudio) {
        final parts = <LlamaContentPart>[
          LlamaTextContent(prompt),
          for (final path in imagePaths ?? const <String>[])
            LlamaImageContent(path: path),
          for (final path in audioPaths ?? const <String>[])
            LlamaAudioContent(path: path),
        ];
        messages.add(
          LlamaChatMessage.withContent(
            role: LlamaChatRole.user,
            content: parts,
          ),
        );
      } else {
        messages.add(
          LlamaChatMessage.fromText(role: LlamaChatRole.user, text: prompt),
        );
      }

      final totalPromptChars =
          effectiveSystem.length + historyChars + prompt.length + toolChars;
      final estimatedPromptTokens = (totalPromptChars / charsPerToken).round();
      final rawAvailable = contextSize - estimatedPromptTokens - safetyTokens;
      if (rawAvailable < 64) {
        Log.d(
          'Inference',
          'Context full: ctx=$contextSize prompt~$estimatedPromptTokens',
        );
        throw StateError(
          "This chat filled the model's memory, so it can't write a reply. Start a new chat.",
        );
      }
      // A phone decoding 4096 tokens is a multi-minute reply. Cap it so a
      // rambling answer cannot sit there for ten minutes.
      final replyCap = _isMobile && maxTokens > 768 ? 768 : maxTokens;
      final availableOutputTokens = rawAvailable.clamp(64, replyCap);

      const stopSequences = ["<|im_end|>", "<|endoftext|>"];

      final lowEnd = _lowRamModel;
      final constrained = PerformanceService.instance.isConstrained;
      final baseParams = GenerationParams(
        temp: 0.0,
        maxTokens: availableOutputTokens,
        stopSequences: stopSequences,
        // Batch tokens before crossing the native -> Dart boundary. A
        // threshold of 1/1 flushed on every single token, which on low-end
        // devices spends more time marshalling and rebuilding the UI than
        // generating text. Small batches keep streaming visibly "live" while
        // dramatically cutting per-token overhead.
        streamBatchTokenThreshold: lowEnd ? 4 : (constrained ? 4 : 2),
        streamBatchByteThreshold: lowEnd ? 128 : (constrained ? 128 : 64),
        reusePromptPrefix: true,
        penalty: 1.0,
        // Phone models (Qwen, LFM) think by default. Those tokens are not
        // shown, so a later turn looks frozen and can use up the last of
        // the window before any answer appears. Spoken replies already
        // pass a zero budget; typed phone replies do the same.
        thinkingBudget:
            thinkingBudget ??
            (_isMobile ? const ThinkingBudget(maxTokens: 0) : null),
      );

      _lastOutputTokPerSec = 0;
      _lastOutputTokens = 0;
      _liveChat = _LiveChat(
        messages: messages,
        params: baseParams,
        estimatedPromptTokens: estimatedPromptTokens,
      );
    } catch (error) {
      await endChat();
      rethrow;
    }
  }

  @override
  Stream<SingleTurnEvent> runSingleTurn({List<ToolDefinition>? tools}) async* {
    final chat = _liveChat;
    if (chat == null) {
      yield const SingleTurnFailure('Error: The chat turn was not started.');
      return;
    }
    if (_cancelRequested) return;
    if (chat.rounds > 0) {
      final followUpChars = chat.messages.fold<int>(
        0,
        (sum, message) => sum + message.content.length,
      );
      if ((followUpChars / 3.5) > contextSize - 128 - 64) {
        yield const SingleTurnFailure(
          "Error: This chat filled the model's memory, so it can't write a reply. Start a new chat.",
        );
        return;
      }
    }
    chat.rounds++;

    try {
      final stream = _engine!.create(
        chat.messages,
        params: chat.params,
        tools: tools,
      );

      List<LlamaCompletionChunkToolCall>? lastToolCalls;

      await for (final chunk in stream) {
        if (_cancelRequested) break;
        for (final choice in chunk.choices) {
          final thinking = choice.delta.thinking;
          if (thinking != null && thinking.isNotEmpty) {
            yield SingleTurnThinkingDelta(thinking);
          }
          if (choice.delta.content != null) {
            final text = choice.delta.content!;
            if (!chat.firstTokenEmitted) {
              final ttftMs = chat.stopwatch.elapsedMilliseconds;
              if (ttftMs > 0) {
                _lastPromptTokPerSec =
                    chat.estimatedPromptTokens / (ttftMs / 1000.0);
                Log.d(
                  'Inference',
                  'TTFT ${ttftMs}ms '
                      '(${chat.estimatedPromptTokens} prompt tokens -> '
                      '${_lastPromptTokPerSec.toStringAsFixed(1)} t/s)',
                );
              }
              _lastPromptTokens = chat.estimatedPromptTokens;
              chat.firstTokenEmitted = true;
              chat.outputStopwatch.start();
            }
            chat.outputChars += text.length;
            yield SingleTurnContentDelta(text);
          }
          if (choice.delta.toolCalls != null &&
              choice.delta.toolCalls!.isNotEmpty) {
            lastToolCalls = choice.delta.toolCalls;
          }
        }
        if (chunk.usage != null) {
          chat.lastUsage = chunk.usage;
        }
      }

      final usage = chat.lastUsage;
      final decodeTokPerSec = usage == null
          ? null
          : computeDecodeTokPerSec(
              completionTokens: usage.completionTokens,
              duration: usage.duration,
              timeToFirstToken: usage.timeToFirstToken,
            );
      if (usage != null && decodeTokPerSec != null) {
        final totalMs = usage.duration!.inMilliseconds;
        final ttftMs = usage.timeToFirstToken?.inMilliseconds ?? 0;
        _lastOutputTokPerSec = decodeTokPerSec;
        _lastOutputTokens = usage.completionTokens;
        chat.usedBackendUsage = true;
        Log.d(
          'Inference',
          'perf: ${decodeTokPerSec.toStringAsFixed(1)} tok/s '
              '(${usage.completionTokens} tok in ${totalMs - ttftMs}ms decode, '
              'ttft=${ttftMs}ms)',
        );
      }

      if (_cancelRequested) return;
      if (lastToolCalls != null && lastToolCalls.isNotEmpty) {
        yield SingleTurnToolCalls([
          for (final call in lastToolCalls)
            ToolCallRequest(
              id: call.id ?? 'tool-${chat.rounds}',
              name: call.function?.name ?? 'unknown',
              arguments: call.function?.arguments ?? '{}',
            ),
        ]);
      }
    } catch (e) {
      yield SingleTurnFailure('Error: ${e.toString()}');
    }
  }

  @override
  void recordAssistantToolCalls(List<ToolCallRequest> calls) {
    final chat = _liveChat;
    if (chat == null) return;
    chat.messages.add(
      LlamaChatMessage.withContent(
        role: LlamaChatRole.assistant,
        content: [
          for (final call in calls)
            LlamaToolCallContent(
              id: call.id,
              name: call.name,
              arguments: decodeToolArguments(call.arguments),
              rawJson: call.arguments,
            ),
        ],
      ),
    );
  }

  @override
  void recordToolResult({
    required String id,
    required String name,
    required String result,
  }) {
    final chat = _liveChat;
    if (chat == null) return;
    chat.messages.add(
      LlamaChatMessage.withContent(
        role: LlamaChatRole.tool,
        content: [LlamaToolResultContent(id: id, name: name, result: result)],
      ),
    );
  }

  @override
  Future<void> endChat() async {
    final chat = _liveChat;
    _liveChat = null;
    if (chat != null) {
      final elapsedMs = chat.outputStopwatch.elapsedMilliseconds;
      final tokenCount = chat.outputChars == 0
          ? 0
          : (chat.outputChars / 3.5).round().clamp(1, 1 << 31);
      if (!chat.usedBackendUsage && elapsedMs > 0 && tokenCount > 0) {
        _lastOutputTokPerSec = tokenCount / (elapsedMs / 1000.0);
        _lastOutputTokens = tokenCount;
        Log.d(
          'Inference',
          'Generation $tokenCount tokens in ${elapsedMs}ms '
              '(${_lastOutputTokPerSec.toStringAsFixed(1)} t/s)',
        );
      }
    }
    if (_generating) {
      await _finishGeneration();
    }
  }

  /// Tool-call arguments from a model. Broken JSON becomes an empty map so
  /// the tool loop can report the parse error instead of aborting the turn.
  @visibleForTesting
  static Map<String, dynamic> decodeToolArguments(String? raw) {
    if (raw == null) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      return <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }
}

class _LiveChat {
  _LiveChat({
    required this.messages,
    required this.params,
    required this.estimatedPromptTokens,
  });

  final List<LlamaChatMessage> messages;
  final GenerationParams params;
  final int estimatedPromptTokens;
  final Stopwatch stopwatch = Stopwatch()..start();
  final Stopwatch outputStopwatch = Stopwatch();
  int outputChars = 0;
  int rounds = 0;
  bool firstTokenEmitted = false;
  bool usedBackendUsage = false;
  LlamaGenerationUsage? lastUsage;
}
