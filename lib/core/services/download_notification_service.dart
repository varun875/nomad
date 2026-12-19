import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:background_downloader/background_downloader.dart';

class DownloadNotificationService {
  static const _liveActivityChannel = MethodChannel('com.varun.nomad/live_activity');

  static bool _initialized = false;
  static String? _activeModelId;

  static Future<void> initialize() async {
    if (_initialized) return;

    if (Platform.isAndroid) {
      _configureAndroid();
    }

    _initialized = true;
  }

  static void _configureAndroid() {
    try {
      FileDownloader().configureNotification(
        running: const TaskNotification(
          'Downloading {displayName}',
          '{progress} · {networkSpeed}',
        ),
        complete: const TaskNotification(
          'Download complete',
          '{displayName}',
        ),
        error: const TaskNotification(
          'Download failed',
          '{displayName}',
        ),
        progressBar: true,
        tapOpensFile: false,
      );
    } catch (e) {
      print('Failed to configure Android download notifications: $e');
    }
  }

  static void onDownloadStart(String modelId, String modelName, int totalBytes) {
    _activeModelId = modelId;

    if (Platform.isIOS) {
      _startLiveActivity(modelName, totalBytes);
    }
  }

  static void onProgressUpdate(
    String modelId,
    double progress,
    double speed,
    int downloadedBytes,
    int totalBytes,
  ) {
    if (modelId != _activeModelId) return;

    if (Platform.isIOS) {
      _updateLiveActivity(progress, downloadedBytes, totalBytes, speed);
    }
  }

  static void onDownloadComplete(String modelId) {
    if (modelId != _activeModelId) return;
    _endActivity();
  }

  static void onDownloadError(String modelId) {
    if (modelId != _activeModelId) return;
    _endActivity();
  }

  static void onDownloadCancelled(String modelId) {
    if (modelId != _activeModelId) return;
    _endActivity();
  }

  static void _startLiveActivity(String modelName, int totalBytes) {
    _invoke('start', {
      'modelName': modelName,
      'totalBytes': totalBytes,
    });
  }

  static void _updateLiveActivity(
    double progress,
    int downloadedBytes,
    int totalBytes,
    double speed,
  ) {
    _invoke('update', {
      'progress': progress,
      'downloadedBytes': downloadedBytes,
      'totalBytes': totalBytes,
      'speed': speed,
    });
  }

  static void _endActivity() {
    _activeModelId = null;
    // Live Activities are an iOS surface. Android has no handler for this
    // channel, and invokeMethod reports that as a future error the old
    // try/catch never saw, so every finished download logged
    // MissingPluginException.
    if (!Platform.isIOS) return;
    _invoke('end');
  }

  /// invokeMethod completes later, so a missing plugin is an asynchronous
  /// error. Catch it on the future or it escapes as an unhandled exception.
  static void _invoke(String method, [Map<String, Object>? arguments]) {
    unawaited(() async {
      try {
        await _liveActivityChannel.invokeMethod<void>(method, arguments);
      } catch (error) {
        debugPrint('Live Activity $method failed: $error');
      }
    }());
  }
}
