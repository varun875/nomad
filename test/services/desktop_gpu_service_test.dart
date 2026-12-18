import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:nomad/core/services/desktop_gpu_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DesktopGpuService.resolveBackend', () {
    test('auto keeps the engine default even with CUDA installed', () {
      expect(
        DesktopGpuService.resolveBackend(
          DesktopGpuBackendSetting.auto,
          cudaInstalled: true,
        ),
        GpuBackend.auto,
      );
    });

    test('vulkan is explicit', () {
      expect(
        DesktopGpuService.resolveBackend(
          DesktopGpuBackendSetting.vulkan,
          cudaInstalled: false,
        ),
        GpuBackend.vulkan,
      );
    });

    test('cuda is honoured only when the sidecar is installed', () {
      expect(
        DesktopGpuService.resolveBackend(
          DesktopGpuBackendSetting.cuda,
          cudaInstalled: false,
        ),
        GpuBackend.auto,
      );
      expect(
        DesktopGpuService.resolveBackend(
          DesktopGpuBackendSetting.cuda,
          cudaInstalled: true,
        ),
        GpuBackend.cuda,
      );
    });
  });

  group('DesktopGpuService.cudaSidecarUrl', () {
    test('interpolates the pinned tag instead of a literal dollar', () {
      final url = DesktopGpuService.cudaSidecarUrl();
      expect(url, startsWith('https://github.com/leehack/llamadart-native/'));
      expect(url, contains('/${DesktopGpuService.llamaCppTag}/'));
      expect(url, contains(DesktopGpuService.cudaArchiveKey));
      expect(url, endsWith('.tar.gz'));
      expect(url, isNot(contains(r'$')));
    });
  });

  group('DesktopGpuService.readSetting', () {
    test('defaults to auto', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      expect(
        DesktopGpuService.readSetting(prefs),
        DesktopGpuBackendSetting.auto,
      );
    });

    test('reads a stored value', () async {
      SharedPreferences.setMockInitialValues({
        DesktopGpuService.prefKey: 'cuda',
      });
      final prefs = await SharedPreferences.getInstance();
      expect(
        DesktopGpuService.readSetting(prefs),
        DesktopGpuBackendSetting.cuda,
      );
    });

    test('falls back to auto on an unknown value', () async {
      SharedPreferences.setMockInitialValues({
        DesktopGpuService.prefKey: 'magical',
      });
      final prefs = await SharedPreferences.getInstance();
      expect(
        DesktopGpuService.readSetting(prefs),
        DesktopGpuBackendSetting.auto,
      );
    });
  });
}
