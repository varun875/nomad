import 'dart:io';

import 'model_service.dart';

/// Detects the device's performance tier so the UI can scale expensive,
/// always-on visual effects down on low-end hardware.
///
/// Continuous full-screen animations (the aurora backdrop, the onboarding
/// aura, etc.) repaint every frame for the entire lifetime of the screen.
/// On low-tier devices that constant cost starves the frame pipeline, which is
/// exactly why interactive animations "sometimes don't play" and why scrolling
/// and streaming feel janky. By detecting low-end devices once at startup we
/// can keep those backdrops static there while leaving them fully animated on
/// capable hardware.
class PerformanceService {
  PerformanceService._();
  static final PerformanceService instance = PerformanceService._();

  bool _initialized = false;
  bool _isLowEnd = false;
  bool _isConstrained = false;
  int _deviceRamGb = 0;

  /// Whether this device should avoid continuous/expensive animations.
  /// On mobile platforms, conservatively defaults to `true` until [init] completes.
  bool get isLowEnd =>
      _initialized ? _isLowEnd : (Platform.isAndroid || Platform.isIOS);

  /// Mobile hardware where continuous full-screen effects should be avoided,
  /// while short interaction and navigation animations remain enabled.
  /// On mobile platforms, conservatively defaults to `true` until [init] completes.
  bool get isConstrained =>
      _initialized ? _isConstrained : (Platform.isAndroid || Platform.isIOS);

  int get deviceRamGb => _deviceRamGb;

  /// Full-screen effects that repaint every frame. Phones with 8 GB or less
  /// already skip these. Windows paints them on the CPU even when a discrete
  /// GPU is installed, which is why this PC window feels less smooth than
  /// the phone.
  bool get keepFrameStill =>
      isConstrained ||
      Platform.isWindows ||
      Platform.isLinux ||
      Platform.isMacOS;

  bool get initialized => _initialized;

  int get streamingIntervalMs => isLowEnd ? 100 : (isConstrained ? 80 : 50);

  /// Resolve the device tier. Safe to call multiple times; only the first call
  /// does any work. Should be awaited once during app bootstrap.
  Future<void> init() async {
    if (_initialized) return;
    try {
      if (Platform.isAndroid || Platform.isIOS) {
        final ram = await ModelService.getDeviceRAM();
        _deviceRamGb = ram;
        // 4 GB or less of RAM is our "low tier" threshold. These devices also
        // tend to ship weaker GPUs/CPUs, so we treat them conservatively.
        _isLowEnd = ram <= 4;
        _isConstrained = ram <= 8;
      } else {
        // Desktop platforms have ample resources.
        _isLowEnd = false;
        _isConstrained = false;
      }
    } catch (_) {
      // If detection fails, assume low-end so cheap hardware still benefits.
      _isLowEnd = true;
      _isConstrained = true;
    }
    _initialized = true;
  }
}
