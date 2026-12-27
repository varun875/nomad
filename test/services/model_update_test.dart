import 'package:flutter_test/flutter_test.dart';
import 'package:nomad/core/models/hf_model.dart';
import 'package:nomad/core/services/model_service.dart';

HFModel _installed({
  required String baseModel,
  required int sizeMB,
  required int totalBytes,
  required int mmprojBytes,
}) {
  return HFModel(
    id: 'nomad-steady-lfm3-2b',
    name: 'Nomad Steady',
    baseModel: baseModel,
    description: 'Installed Steady',
    sizeMB: sizeMB,
    requiredRAM: 4,
    speed: 4.5,
    quality: 4.6,
    capabilities: const ['chat', 'vision'],
    downloaded: true,
    totalBytes: totalBytes,
    mmprojBytes: mmprojBytes,
  );
}

void main() {
  test('an LFM3-VL-2B Steady install needs the Liquid Fusion update', () {
    final installed = _installed(
      baseModel: 'LFM3-VL-2B (QAD Q4_0)',
      sizeMB: 1001,
      totalBytes: 1049615648,
      mmprojBytes: 203031872,
    );

    expect(ModelService.hasCatalogUpdate(installed), isTrue);
  });

  test('a finished Liquid Fusion download does not ask for an update', () {
    final catalog = ModelService.catalogModel('nomad-steady-lfm3-2b')!;
    final installed = _installed(
      baseModel: catalog.baseModel!,
      sizeMB: catalog.sizeMB,
      totalBytes: catalog.totalBytes! + catalog.mmprojBytes!,
      mmprojBytes: catalog.mmprojBytes!,
    );

    expect(ModelService.hasCatalogUpdate(installed), isFalse);
  });

  test('a catalog-sized Liquid Fusion record does not ask for an update', () {
    final catalog = ModelService.catalogModel('nomad-steady-lfm3-2b')!;
    final installed = _installed(
      baseModel: catalog.baseModel!,
      sizeMB: catalog.sizeMB,
      totalBytes: catalog.totalBytes!,
      mmprojBytes: catalog.mmprojBytes!,
    );

    expect(ModelService.hasCatalogUpdate(installed), isFalse);
  });
}
