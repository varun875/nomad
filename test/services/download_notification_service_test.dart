import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nomad/core/services/download_notification_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('finishing a download does not call the iOS live activity channel',
      () async {
    final calls = <MethodCall>[];
    const channel = MethodChannel('com.varun.nomad/live_activity');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    DownloadNotificationService.onDownloadStart(
      'nomad-steady-lfm3-2b',
      'Nomad Steady',
      1000,
    );
    DownloadNotificationService.onDownloadComplete('nomad-steady-lfm3-2b');
    await Future<void>.delayed(Duration.zero);

    expect(calls, isEmpty);
  });
}
