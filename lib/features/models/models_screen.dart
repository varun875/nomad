import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';

import '../../core/services/model_service.dart';
import '../../core/models/hf_model.dart';
import '../../core/models/download_status.dart';
import '../../core/providers/download_provider.dart';
import '../../core/theme/nomad_theme.dart';
import '../../core/theme/system_bars.dart';
import '../../core/widgets/nomad_widgets.dart';
import '../../core/widgets/nomad_animations.dart';
import '../../l10n/app_localizations.dart';

/// Models — monochrome redesign.
///
/// Clean monochrome cards with soft shadows and no colored accents.
class ModelsScreen extends ConsumerStatefulWidget {
  const ModelsScreen({super.key});

  @override
  ConsumerState<ModelsScreen> createState() => _ModelsScreenState();
}

class _ModelsScreenState extends ConsumerState<ModelsScreen> {
  List<HFModel> _availableModels = [];
  bool _isLoading = true;
  double _usedStorageGB = 0.0;
  double _totalStorageGB = 128.0;
  final Set<String> _downloadingIds = {};

  @override
  void initState() {
    super.initState();
    // Defer loading until after the page transition finishes (300ms) to prevent jank
    Future.delayed(const Duration(milliseconds: 350), () {
      if (mounted) {
        _loadModels();
        _loadStorageInfo();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final models = ref.read(downloadProvider);
    _downloadingIds.removeWhere(
      (id) => !models.any(
          (m) => m.id == id && m.downloadStatus == DownloadStatus.downloading),
    );
  }

  Future<void> _loadModels() async {
    final models = await ModelService.getAvailableModels();
    if (mounted) {
      setState(() {
        _availableModels = models;
        _isLoading = false;
      });
    }
  }

  Future<void> _loadStorageInfo() async {
    final storage = await ModelService.getStorageSpace();
    final total = storage['total'] ?? 0;
    final free = storage['free'] ?? 0;
    if (total > 0 && mounted) {
      setState(() {
        _totalStorageGB = total / (1024 * 1024 * 1024);
        _usedStorageGB = (total - free) / (1024 * 1024 * 1024);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final models = ref.watch(downloadProvider);
    final downloading = models
        .where((m) => m.downloadStatus == DownloadStatus.downloading)
        .toList();
    final installed = models.where((m) => m.downloaded).toList();
    final usedFraction =
        _totalStorageGB > 0 ? _usedStorageGB / _totalStorageGB : 0.0;
    final nomad = Theme.of(context).extension<NomadColorsExtension>()!;
    final brightness = Theme.of(context).brightness;
    final bottomSafe = MediaQuery.of(context).padding.bottom;
    final loc = AppLocalizations.of(context)!;

    final installedIds = installed.map((m) => m.id).toSet();
    final downloadingIds = downloading.map((m) => m.id).toSet();
    final trulyAvailable = _availableModels
        .where((m) =>
            !installedIds.contains(m.id) && !downloadingIds.contains(m.id))
        .toList();

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: nomadSystemOverlay(brightness),
      child: Scaffold(
        backgroundColor: nomad.background,
        body: Stack(
          children: [
            Positioned(
              left: 20,
              top: 48,
              child: NomadBackButton(onTap: () => context.pop()),
            ),
            Positioned(
              left: 20,
              top: 100,
              child: NomadTitle(title: loc.models),
            ),
            Positioned.fill(
              left: 20,
              right: 20,
              top: 156,
              child: RefreshIndicator(
                onRefresh: () async {
                  await _loadModels();
                  await _loadStorageInfo();
                },
                color: nomad.textPrimary,
                backgroundColor: nomad.surface,
                child: ListView(
                  padding: EdgeInsets.only(bottom: bottomSafe + 24),
                  scrollCacheExtent: const ScrollCacheExtent.pixels(500),
                  physics: const BouncingScrollPhysics(),
                  children: [
                    _StorageCard(
                      used: _usedStorageGB,
                      total: _totalStorageGB,
                      fraction: usedFraction,
                    ),
                    if (downloading.isNotEmpty) ...[
                      const SizedBox(height: 26),
                      _SectionLabel(label: loc.downloading),
                      const SizedBox(height: 12),
                      for (int i = 0; i < downloading.length; i++) ...[
                        if (i > 0) const SizedBox(height: 12),
                        _ModelCard(
                          model: downloading[i],
                          onPrimaryTap: () => _confirmCancel(downloading[i]),
                          isDownloadingHere:
                              _downloadingIds.contains(downloading[i].id),
                        ),
                      ],
                    ],
                    if (installed.isNotEmpty) ...[
                      const SizedBox(height: 26),
                      _SectionLabel(label: loc.installed),
                      const SizedBox(height: 12),
                      for (int i = 0; i < installed.length; i++) ...[
                        if (i > 0) const SizedBox(height: 12),
                        _ModelCard(
                          model: installed[i],
                          catalog: ModelService.catalogModel(installed[i].id),
                          hasUpdate: ref
                              .read(downloadProvider.notifier)
                              .installedModelNeedsUpdate(installed[i]),
                          onPrimaryTap: () => _confirmDelete(installed[i]),
                          onUpdateTap: () => _confirmUpdate(installed[i]),
                          isDownloadingHere: false,
                        ),
                      ],
                    ],
                    if (trulyAvailable.isNotEmpty) ...[
                      const SizedBox(height: 26),
                      _SectionLabel(label: loc.available),
                      const SizedBox(height: 12),
                      for (int i = 0; i < trulyAvailable.length; i++) ...[
                        if (i > 0) const SizedBox(height: 12),
                        _ModelCard(
                          model: trulyAvailable[i],
                          onPrimaryTap: () => _startDownload(trulyAvailable[i]),
                          isDownloadingHere: false,
                        ),
                      ],
                    ],
                    if (_isLoading)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 32),
                        child: Center(
                          child: CircularProgressIndicator(
                              color: nomad.textPrimary, strokeWidth: 2),
                        ),
                      ),
                    if (!_isLoading &&
                        downloading.isEmpty &&
                        installed.isEmpty &&
                        trulyAvailable.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 40),
                        child: NomadEmptyState(
                          icon: Icons.download_outlined,
                          title: loc.noModelsYet,
                          subtitle: loc.downloadModelToStart,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _startDownload(HFModel model) {
    final hasError = model.downloadStatus == DownloadStatus.error;
    _downloadingIds.add(model.id);
    if (hasError) ref.read(downloadProvider.notifier).clearError(model.id);
    final url = ModelService.getDownloadUrl(model.id);
    ref.read(downloadProvider.notifier).startDownloadWithUrl(model, url);
    HapticFeedback.lightImpact();
  }

  Future<void> _confirmUpdate(HFModel model) async {
    final catalog = ModelService.catalogModel(model.id);
    if (catalog == null) return;
    final ram = await ModelService.getDeviceRAM();
    if (!mounted) return;
    final proceed = await confirmHeavyModelLoad(context, catalog, ram);
    if (!proceed || !mounted) return;

    final loc = AppLocalizations.of(context)!;
    final downloadBytes = (catalog.totalBytes ?? catalog.sizeMB * 1024 * 1024) +
        (catalog.mmprojBytes ?? 0);
    final size = _formatDownloadSize(downloadBytes);
    final steadyNote = model.id == 'nomad-steady-lfm3-2b'
        ? ' ${loc.updateSteadyNote}'
        : '';
    _showConfirm(
      title: loc.updateModelQuestion(model.name),
      content:
          '${loc.updateModelMessage(model.name, catalog.baseModel ?? catalog.name, size)}$steadyNote',
      actionText: loc.update,
      onAction: () async {
        final error =
            await ref.read(downloadProvider.notifier).updateModel(model.id);
        if (!mounted) return;
        if (error != null) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(error)),
          );
          return;
        }
        _downloadingIds.add(model.id);
        HapticFeedback.lightImpact();
      },
    );
  }

  String _formatDownloadSize(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    }
    return '${(bytes / (1024 * 1024)).round()} MB';
  }

  void _confirmDelete(HFModel model) {
    final loc = AppLocalizations.of(context)!;
    _showConfirm(
      title: loc.deleteModelQuestion,
      content: loc.deleteModelQuestion.replaceAll('{model}', model.name),
      actionText: loc.delete,
      destructive: true,
      onAction: () => ref.read(downloadProvider.notifier).deleteModel(model.id),
    );
  }

  void _confirmCancel(HFModel model) {
    final loc = AppLocalizations.of(context)!;
    _showConfirm(
      title: loc.cancelDownloadQuestion,
      content: loc.cancelDownloadQuestion.replaceAll('{model}', model.name),
      cancelText: loc.continueDownload,
      actionText: loc.cancelDownload,
      destructive: true,
      onAction: () {
        ref.read(downloadProvider.notifier).cancelDownload(model.id);
        _downloadingIds.remove(model.id);
      },
    );
  }

  void _showConfirm({
    required String title,
    required String content,
    required String actionText,
    String? cancelText,
    required VoidCallback onAction,
    bool destructive = false,
  }) {
    final nomad = Theme.of(context).extension<NomadColorsExtension>()!;
    final textTheme = Theme.of(context).textTheme;
    final loc = AppLocalizations.of(context)!;
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: nomad.surface,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(NomadRadii.dialog)),
        title: Text(title, style: textTheme.headlineMedium),
        content: Text(content, style: textTheme.bodySmall),
        actions: [
          TextButton(
            onPressed: () {
              HapticFeedback.lightImpact();
              Navigator.pop(context);
            },
            child: Text(cancelText ?? loc.cancel,
                style:
                    textTheme.bodyMedium?.copyWith(color: nomad.textSecondary)),
          ),
          TextButton(
            onPressed: () {
              HapticFeedback.lightImpact();
              onAction();
              Navigator.pop(context);
            },
            child: Text(actionText,
                style: textTheme.bodyMedium?.copyWith(
                    color: destructive ? Colors.red : nomad.textPrimary,
                    fontWeight: FontWeight.w400)),
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String label;
  const _SectionLabel({required this.label});

  @override
  Widget build(BuildContext context) {
    final nomad = Theme.of(context).extension<NomadColorsExtension>()!;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: Text(
        label.toUpperCase(),
        style: textTheme.labelLarge?.copyWith(
          color: nomad.textTertiary,
          letterSpacing: 0.6,
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _StorageCard extends StatelessWidget {
  final double used;
  final double total;
  final double fraction;

  const _StorageCard({
    required this.used,
    required this.total,
    required this.fraction,
  });

  @override
  Widget build(BuildContext context) {
    final nomad = Theme.of(context).extension<NomadColorsExtension>()!;
    final textTheme = Theme.of(context).textTheme;
    final loc = AppLocalizations.of(context)!;
    return RepaintBoundary(
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: nomad.surface,
          borderRadius: BorderRadius.circular(NomadRadii.card),
          border: Border.all(color: nomad.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const _StickerChip(icon: Icons.sd_storage_rounded),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(loc.storage, style: textTheme.bodyLarge),
                      const SizedBox(height: 2),
                      Text(
                        '${used.toStringAsFixed(1)} GB used · ${total.toStringAsFixed(0)} GB total',
                        style: textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: fraction.clamp(0.0, 1.0),
                backgroundColor: nomad.border,
                valueColor: AlwaysStoppedAnimation(nomad.textPrimary),
                minHeight: 8,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ModelCard extends StatefulWidget {
  final HFModel model;
  final HFModel? catalog;
  final bool hasUpdate;
  final VoidCallback onPrimaryTap;
  final VoidCallback? onUpdateTap;
  final bool isDownloadingHere;

  const _ModelCard({
    required this.model,
    this.catalog,
    this.hasUpdate = false,
    required this.onPrimaryTap,
    this.onUpdateTap,
    required this.isDownloadingHere,
  });

  @override
  State<_ModelCard> createState() => _ModelCardState();
}

class _ModelCardState extends State<_ModelCard> {
  HFModel get model => widget.model;

  /// Plugin progress arrives in steps of about 2%. Hold the last real byte
  /// count and walk the ring forward at the smoothed speed so it does not
  /// sit still and then jump.
  Timer? _ticker;
  int _anchorBytes = 0;
  DateTime _anchorAt = DateTime.fromMillisecondsSinceEpoch(0);
  double _speed = 0;

  @override
  void initState() {
    super.initState();
    _capture();
    _syncTicker();
  }

  @override
  void didUpdateWidget(_ModelCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.model.downloadedBytes ?? 0;
    if (next != (oldWidget.model.downloadedBytes ?? 0) ||
        widget.model.downloadStatus != oldWidget.model.downloadStatus) {
      _capture();
    }
    _syncTicker();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  void _capture() {
    _anchorBytes = widget.model.downloadedBytes ?? 0;
    _anchorAt = DateTime.now();
    _speed = widget.model.downloadSpeed ?? 0;
  }

  void _syncTicker() {
    final downloading =
        widget.model.downloadStatus == DownloadStatus.downloading;
    if (downloading && _ticker == null) {
      _ticker = Timer.periodic(const Duration(milliseconds: 200), (_) {
        if (mounted) setState(() {});
      });
    } else if (!downloading) {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  /// Bytes to show right now: the last real sample, plus up to 1.5s of
  /// progress at the current speed. The next real sample snaps this back.
  int get _shownBytes {
    final total = _totalBytes;
    final elapsed =
        DateTime.now().difference(_anchorAt).inMilliseconds / 1000.0;
    final extra = (_speed * 1000000 * elapsed.clamp(0.0, 1.5)).round();
    final bytes = _anchorBytes + (extra > 0 ? extra : 0);
    if (total <= 0) return bytes;
    return bytes.clamp(0, total);
  }

  double get _shownFraction {
    final total = _totalBytes;
    if (total <= 0) return 0;
    return _shownBytes / total;
  }

  String _formatSize(int sizeMB) {
    if (sizeMB >= 1024) return '${(sizeMB / 1024).toStringAsFixed(1)} GB';
    return '$sizeMB MB';
  }

  /// Total download payload: the model file plus its vision projector.
  ///
  /// Prefer the catalog sizes. An in-progress record stores the combined
  /// total on [HFModel.totalBytes], and adding the projector again would
  /// overshoot the progress line.
  int get _totalBytes {
    for (final catalog in ModelService.getAllModels()) {
      if (catalog.id != model.id) continue;
      final fileBytes = catalog.totalBytes ?? catalog.sizeMB * 1024 * 1024;
      final projector = ModelService.getMmprojUrl(catalog.id) != null
          ? (catalog.mmprojBytes ?? model.mmprojBytes ?? 0)
          : 0;
      return fileBytes + projector;
    }
    return (model.totalBytes ?? model.sizeMB * 1024 * 1024) +
        (model.mmprojBytes ?? 0);
  }

  String _formatBytes(num bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    }
    return '${(bytes / (1024 * 1024)).round()} MB';
  }

  String _formatDownloadedSize() {
    return '${_formatBytes(_shownBytes)} / ${_formatBytes(_totalBytes)}';
  }

  /// Build the one-liner under the progress ring:
  /// "42% · 12.3 MB/s · 1.2 / 3.1 GB · ~3 min left"
  String _formatProgressLine() {
    final parts = <String>['${(_shownFraction * 100).floor()}%'];
    final speed = _speed;
    if (speed > 0) {
      parts.add('${speed.toStringAsFixed(1)} MB/s');
    }
    parts.add(_formatDownloadedSize());
    final eta = _formatEta();
    if (eta != null) parts.add(eta);
    return parts.join(' · ');
  }

  /// Estimated time remaining, or null when speed is unknown / zero.
  String? _formatEta() {
    final speed = _speed; // MB/s
    if (speed <= 0 || _shownBytes <= 0) return null;
    final remainingMB = (_totalBytes - _shownBytes) / (1024 * 1024);
    final secondsLeft = (remainingMB / speed).round();
    if (secondsLeft <= 0) return null;
    if (secondsLeft < 60) return '~${secondsLeft}s left';
    if (secondsLeft < 3600) return '~${(secondsLeft / 60).round()} min left';
    final h = secondsLeft ~/ 3600;
    final m = (secondsLeft % 3600) ~/ 60;
    return '~${h}h ${m}m left';
  }

  @override
  Widget build(BuildContext context) {
    final nomad = Theme.of(context).extension<NomadColorsExtension>()!;
    final textTheme = Theme.of(context).textTheme;
    final loc = AppLocalizations.of(context)!;
    final isDownloaded = model.downloaded;
    final isDownloading = model.downloadStatus == DownloadStatus.downloading;
    final hasError = model.downloadStatus == DownloadStatus.error;

    IconData primaryIcon;
    if (isDownloaded) {
      primaryIcon = Icons.delete_outline_rounded;
    } else if (isDownloading) {
      primaryIcon = Icons.close_rounded;
    } else if (hasError) {
      primaryIcon = Icons.refresh_rounded;
    } else {
      primaryIcon = Icons.download_rounded;
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 12, 14),
      decoration: BoxDecoration(
        color: nomad.surface,
        borderRadius: BorderRadius.circular(NomadRadii.card),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _ModelIconChip(nomad: nomad),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(model.name,
                        style: textTheme.bodyLarge,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 2),
                    Text(
                      '${loc.poweredBy} ${model.baseModel ?? model.name} · ${_formatSize(model.sizeMB)}',
                      style: textTheme.bodySmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (widget.hasUpdate && widget.onUpdateTap != null) ...[
                BouncyTap(
                  onTap: widget.onUpdateTap,
                  scaleDown: 0.86,
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: nomad.textPrimary.withValues(alpha: 0.05),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(Icons.system_update_alt_rounded,
                        size: 18, color: nomad.textPrimary),
                  ),
                ),
                const SizedBox(width: 4),
              ],
              BouncyTap(
                onTap: widget.onPrimaryTap,
                scaleDown: 0.86,
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      if (isDownloading)
                        RepaintBoundary(
                          child: SizedBox(
                            width: 44,
                            height: 44,
                            child: CircularProgressIndicator(
                              value: _shownFraction > 0 ? _shownFraction : null,
                              strokeWidth: 2.5,
                              backgroundColor:
                                  nomad.textPrimary.withValues(alpha: 0.08),
                              valueColor:
                                  AlwaysStoppedAnimation(nomad.textPrimary),
                            ),
                          ),
                        ),
                      Container(
                        width: isDownloading ? 34 : 44,
                        height: isDownloading ? 34 : 44,
                        decoration: BoxDecoration(
                          color: nomad.textPrimary.withValues(alpha: 0.05),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(primaryIcon,
                            size: isDownloading ? 15 : 18,
                            color: nomad.textPrimary),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (widget.hasUpdate && widget.catalog != null) ...[
            const SizedBox(height: 10),
            Text(
              '${loc.updateAvailable} · ${widget.catalog!.baseModel ?? widget.catalog!.name} · ${_formatSize(widget.catalog!.sizeMB)}',
              style: textTheme.bodySmall
                  ?.copyWith(fontSize: 11, color: nomad.textSecondary),
            ),
          ],
          if (isDownloading) ...[
            const SizedBox(height: 10),
            Text(
              _formatProgressLine(),
              style: textTheme.bodySmall
                  ?.copyWith(fontSize: 11, color: nomad.textSecondary),
            ),
          ],
          if (hasError && model.errorMessage != null) ...[
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.error_outline, size: 14, color: nomad.textSecondary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    model.errorMessage!,
                    style: textTheme.bodySmall
                        ?.copyWith(fontSize: 11, color: nomad.textSecondary),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// SVG icon chip for model cards.
class _ModelIconChip extends StatelessWidget {
  final NomadColorsExtension nomad;

  const _ModelIconChip({required this.nomad});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        color: nomad.surfaceSecondary,
        borderRadius: BorderRadius.circular(NomadRadii.control),
        border: Border.all(color: nomad.border),
      ),
      child: Center(
        child: SvgPicture.asset(
          'assets/images/chip.svg',
          width: 22,
          height: 22,
          colorFilter: ColorFilter.mode(nomad.textPrimary, BlendMode.srcIn),
        ),
      ),
    );
  }
}

/// Simple monochrome rounded icon container.
class _StickerChip extends StatelessWidget {
  final IconData icon;

  const _StickerChip({required this.icon});

  @override
  Widget build(BuildContext context) {
    final nomad = Theme.of(context).extension<NomadColorsExtension>()!;
    return Container(
      width: 42,
      height: 42,
      decoration: BoxDecoration(
        color: nomad.surfaceSecondary,
        borderRadius: BorderRadius.circular(NomadRadii.control),
        border: Border.all(color: nomad.border),
      ),
      child: Center(
        child: Icon(icon, size: 19, color: nomad.textPrimary),
      ),
    );
  }
}
