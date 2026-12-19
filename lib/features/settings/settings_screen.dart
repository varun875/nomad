import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:go_router/go_router.dart';

import '../../core/constants/app_version.dart';
import '../../core/theme/nomad_theme.dart';
import '../../core/widgets/nomad_widgets.dart';
import '../../core/widgets/nomad_animations.dart';
import '../../core/services/inference_service.dart';
import '../../core/services/local_voice_models.dart';
import '../../core/services/speech_input_service.dart';
import '../../core/services/tts_service.dart';
import '../../core/services/voice_session_controller.dart';
import '../../core/services/desktop_gpu_service.dart';
import '../../core/services/search_service.dart';
import '../../core/services/searxng_search_provider.dart';
import '../../core/widgets/rich_message_renderer.dart';
import '../../l10n/app_localizations.dart';

/// Settings — monochrome, borderless redesign.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  bool _showTokenSpeed = true;
  bool _onDeviceVoice = true;
  int? _threadOverride;
  bool _wifiOnly = false;
  bool _tinyfishSet = false;
  bool _searxngSet = false;
  bool _braveSet = false;
  DesktopGpuBackendSetting _gpuSetting = DesktopGpuBackendSetting.auto;
  bool _cudaInstalled = false;
  int? _cudaSidecarBytes;
  bool _cudaDownloading = false;
  double _cudaDownloadProgress = 0;
  String? _lastBackendName;

  @override
  void initState() {
    super.initState();
    _loadPreference();
  }

  Future<void> _loadPreference() async {
    final prefs = await SharedPreferences.getInstance();
    final search = SearchService();
    final tinyfishSet = await search.hasTinyFishKey();
    final searxngSet = await search.hasSearxngUrl();
    final braveSet = await search.hasBraveKey();
    if (mounted) {
      setState(() {
        _showTokenSpeed = prefs.getBool('showTokenSpeed') ?? true;
        _onDeviceVoice = prefs.getBool(OnDeviceVoice.preferenceKey) ?? true;
        _threadOverride = prefs.getInt(
          InferenceService.generationThreadsPreference,
        );
        _wifiOnly = prefs.getBool('downloadsRequireWifi') ?? false;
        _tinyfishSet = tinyfishSet;
        _searxngSet = searxngSet;
        _braveSet = braveSet;
        _lastBackendName = InferenceService().lastResolvedBackendName;
      });
    }
    if (Platform.isWindows) {
      await _loadDesktopGpuState(prefs);
    }
  }

  Future<void> _loadDesktopGpuState(SharedPreferences prefs) async {
    final setting = DesktopGpuService.readSetting(prefs);
    final installed = DesktopGpuService.cudaModuleInstalled();
    final size =
        installed ? null : await DesktopGpuService.cudaSidecarSizeBytes();
    if (mounted) {
      setState(() {
        _gpuSetting = setting;
        _cudaInstalled = installed;
        _cudaSidecarBytes = size;
      });
    }
  }

  Future<void> _toggleTokenSpeed(bool value) async {
    HapticFeedback.selectionClick();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('showTokenSpeed', value);
    if (mounted) setState(() => _showTokenSpeed = value);
  }

  Future<void> _toggleOnDeviceVoice(bool value) async {
    HapticFeedback.selectionClick();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(OnDeviceVoice.preferenceKey, value);
    OnDeviceVoice.enabled = value;
    if (mounted) setState(() => _onDeviceVoice = value);
    await ref.read(voiceSessionProvider).replaceEngines(
          input: value ? OnDeviceVoice.createInput() : SystemSpeechInput(),
          output: value ? OnDeviceVoice.createOutput() : TtsService(),
          localRecognizer: value && OnDeviceVoice.enginesReady,
          recognizerReadyTimeout: value
              ? const Duration(minutes: 5)
              : const Duration(seconds: 45),
          speakerReadyTimeout: value
              ? const Duration(minutes: 3)
              : const Duration(seconds: 12),
        );
  }

  Future<void> _toggleWifiOnly(bool value) async {
    HapticFeedback.selectionClick();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('downloadsRequireWifi', value);
    if (mounted) setState(() => _wifiOnly = value);
  }

  Future<void> _openAssistantSettings() async {
    HapticFeedback.selectionClick();
    final l10n = AppLocalizations.of(context);
    final message = l10n?.couldntOpenAssistantSettings ??
        'Couldn\'t open assistant settings';
    try {
      const channel = MethodChannel('com.varun.nomad/storage');
      final dynamic ok = await channel.invokeMethod('openAssistantSettings');
      if (ok != true && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message)),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message)),
        );
      }
    }
  }

  /// Shared editor for the optional web-search backends (TinyFish/Monid key,
  /// Brave key, SearXNG URL). Values live in the platform keychain.
  Future<void> _editSearchCredential({
    required String title,
    required String description,
    required String hint,
    required Future<String> Function() read,
    required Future<void> Function(String value) write,
    Future<String?> Function(String value)? validate,
    bool obscure = true,
  }) async {
    HapticFeedback.selectionClick();
    final nomad = Theme.of(context).extension<NomadColorsExtension>()!;
    final textTheme = Theme.of(context).textTheme;
    final existing = await read();
    if (!mounted) return;
    final controller = TextEditingController(text: existing);
    final saved = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: nomad.surface,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(NomadRadii.dialog)),
        title: Text(title, style: textTheme.headlineMedium),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(description, style: textTheme.bodySmall),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              obscureText: obscure,
              decoration: InputDecoration(hintText: hint),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              HapticFeedback.lightImpact();
              Navigator.pop(dialogContext, '');
            },
            child: Text('Clear',
                style:
                    textTheme.bodyMedium?.copyWith(color: nomad.textSecondary)),
          ),
          TextButton(
            onPressed: () {
              HapticFeedback.lightImpact();
              Navigator.pop(dialogContext, controller.text);
            },
            child: Text('Save',
                style: textTheme.bodyMedium?.copyWith(
                    color: nomad.textPrimary, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
    controller.dispose();
    if (saved == null) return;
    final value = saved.trim();
    if (value.isNotEmpty && validate != null) {
      final error = await validate(value);
      if (error != null) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(error)));
        }
        return;
      }
    }
    await write(value);
    await _loadPreference();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
              'Web search: ${await SearchService().activeBackendLabel()}'),
        ),
      );
    }
  }

  Future<void> _editSearchKey() => _editSearchCredential(
        title: 'TinyFish API key',
        description:
            'Paste your own Monid API key to enable live web search. It is '
            'stored in this device\'s secure keychain. Leave empty to use '
            'DuckDuckGo.',
        hint: 'monid_live_...',
        read: SearchService().readTinyFishApiKey,
        write: SearchService().setTinyFishApiKey,
      );

  Future<void> _editBraveKey() => _editSearchCredential(
        title: 'Brave Search API key',
        description:
            'Paste your own Brave Search API key (bring your own key). It is '
            'stored in this device\'s secure keychain and never bundled in '
            'the app. Leave empty to disable.',
        hint: 'BSA...',
        read: SearchService().readBraveApiKey,
        write: SearchService().setBraveApiKey,
      );

  Future<void> _editSearxngUrl() => _editSearchCredential(
        title: 'SearXNG instance URL',
        description:
            'Point Nomad at your own SearXNG server (JSON output must be '
            'enabled). LAN addresses like http://192.168.1.10:8888 work for '
            'self-hosted instances. Leave empty to disable.',
        hint: 'https://searx.example.org',
        obscure: false,
        read: SearchService().readSearxngUrl,
        write: SearchService().setSearxngUrl,
        validate: (value) async => await SearxngProvider.isAllowedSearxngUrl(
                value, allowPrivate: true)
            ? null
            : 'Enter a valid SearXNG URL (https, or http for a LAN address).',
      );

  Future<void> _chooseDecodeThreads() async {
    final nomad = Theme.of(context).extension<NomadColorsExtension>()!;
    final textTheme = Theme.of(context).textTheme;
    final selectedValue = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: nomad.surface,
        title: Text('Decode Threads', style: textTheme.headlineMedium),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final option in <int?>[null, 2, 4, 6, 8])
              RadioListTile<int>(
                value: option ?? 0,
                groupValue: _threadOverride ?? 0,
                title: Text(option == null ? 'Auto' : '$option threads'),
                onChanged: (value) => Navigator.pop(dialogContext, value),
              ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (selectedValue == null) return;
    final selected = selectedValue == 0 ? null : selectedValue;
    if (selected == null && _threadOverride == null) return;
    final prefs = await SharedPreferences.getInstance();
    if (selected == null) {
      await prefs.remove(InferenceService.generationThreadsPreference);
    } else {
      await prefs.setInt(
        InferenceService.generationThreadsPreference,
        selected,
      );
    }
    await InferenceService().unloadModel();
    if (mounted) {
      setState(() => _threadOverride = selected);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Thread profile applied on next message')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final nomad = Theme.of(context).extension<NomadColorsExtension>()!;
    final textTheme = Theme.of(context).textTheme;
    final brightness = Theme.of(context).brightness;
    final topPadding = MediaQuery.of(context).padding.top;
    final bottomSafe = MediaQuery.of(context).padding.bottom;
    final loc = AppLocalizations.of(context)!;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness:
            brightness == Brightness.dark ? Brightness.light : Brightness.dark,
      ),
      child: Scaffold(
        backgroundColor: nomad.background,
        body: Stack(
          children: [
            Positioned(
              left: 20,
              top: topPadding + 48,
              child: NomadBackButton(onTap: () => context.pop()),
            ),
            Positioned(
              left: 20,
              top: topPadding + 100,
              child: NomadTitle(title: loc.settings),
            ),
            Positioned.fill(
              top: topPadding + 150,
              left: 20,
              right: 20,
              child: ListView(
                padding: EdgeInsets.only(bottom: bottomSafe + 24),
                scrollCacheExtent: const ScrollCacheExtent.pixels(500),
                physics: const BouncingScrollPhysics(),
                children: [
                  const _SectionLabel(label: 'General'),
                  const SizedBox(height: 10),
                  _StickerTile(
                    title: 'Token Speed',
                    subtitle: 'Show tok/s on chat and editor',
                    icon: Icons.speed_rounded,
                    trailing: CupertinoSwitch(
                      value: _showTokenSpeed,
                      activeTrackColor: nomad.textPrimary,
                      onChanged: _toggleTokenSpeed,
                    ),
                    onTap: () => _toggleTokenSpeed(!_showTokenSpeed),
                  ),
                  const SizedBox(height: 16),
                  _StickerTile(
                    title: 'Decode Threads',
                    subtitle: _threadOverride == null
                        ? 'Auto'
                        : '${_threadOverride!} threads · reloads model',
                    icon: Icons.tune_rounded,
                    showChevron: true,
                    onTap: _chooseDecodeThreads,
                  ),
                  const SizedBox(height: 16),
                  _StickerTile(
                    title: 'On-device voice',
                    subtitle: _onDeviceVoice
                        ? 'Moonshine listens and Kokoro speaks on this phone'
                        : 'System voice. On-device is private and English only',
                    icon: Icons.record_voice_over_rounded,
                    trailing: CupertinoSwitch(
                      value: _onDeviceVoice,
                      activeTrackColor: nomad.textPrimary,
                      onChanged: _toggleOnDeviceVoice,
                    ),
                    onTap: () => _toggleOnDeviceVoice(!_onDeviceVoice),
                  ),
                  const SizedBox(height: 16),
                  _StickerTile(
                    title: 'Digital Assistant',
                    subtitle: 'Use Nomad as your default assistant (Android)',
                    icon: Icons.assistant_rounded,
                    showChevron: true,
                    onTap: _openAssistantSettings,
                  ),
                  const SizedBox(height: 16),
                  _StickerTile(
                    title: 'Wi-Fi Only Downloads',
                    subtitle: 'Pause model downloads on mobile data',
                    icon: Icons.wifi_rounded,
                    trailing: CupertinoSwitch(
                      value: _wifiOnly,
                      activeTrackColor: nomad.textPrimary,
                      onChanged: _toggleWifiOnly,
                    ),
                    onTap: () => _toggleWifiOnly(!_wifiOnly),
                  ),
                  const SizedBox(height: 16),
                  _StickerTile(
                    title: 'TinyFish Web Search',
                    subtitle: _tinyfishSet
                        ? 'Monid key set · tap to change'
                        : 'Default live search · tap to add a Monid key',
                    icon: Icons.travel_explore_rounded,
                    showChevron: true,
                    onTap: _editSearchKey,
                  ),
                  const SizedBox(height: 16),
                  _StickerTile(
                    title: 'SearXNG',
                    subtitle: _searxngSet
                        ? 'Self-hosted instance set · tap to change'
                        : 'Optional self-hosted search instance',
                    icon: Icons.dns_rounded,
                    showChevron: true,
                    onTap: _editSearxngUrl,
                  ),
                  const SizedBox(height: 16),
                  _StickerTile(
                    title: 'Brave Search API',
                    subtitle: _braveSet
                        ? 'Bring-your-own key set · tap to change'
                        : 'Optional bring-your-own key',
                    icon: Icons.key_rounded,
                    showChevron: true,
                    onTap: _editBraveKey,
                  ),
                  if (Platform.isWindows) ...[
                    const SizedBox(height: 28),
                    const _SectionLabel(label: 'Desktop GPU'),
                    const SizedBox(height: 10),
                    _StickerTile(
                      title: 'GPU Backend',
                      subtitle: _gpuBackendSubtitle,
                      icon: Icons.memory_rounded,
                      showChevron: true,
                      onTap: _chooseGpuBackend,
                    ),
                    if (!_cudaInstalled) ...[
                      const SizedBox(height: 16),
                      _StickerTile(
                        title: 'Enable CUDA',
                        subtitle: _cudaDownloading
                            ? 'Downloading ${(_cudaDownloadProgress * 100).round()}%'
                            : _cudaSidecarBytes != null
                                ? '${(_cudaSidecarBytes! / (1024 * 1024)).round()} MB download · faster decode on NVIDIA'
                                : 'NVIDIA CUDA runtime · faster decode',
                        icon: Icons.bolt_rounded,
                        onTap: _cudaDownloading
                            ? null
                            : () {
                                _downloadCuda();
                              },
                      ),
                    ],
                  ],
                  const SizedBox(height: 28),
                  const _SectionLabel(label: 'Data'),
                  const SizedBox(height: 10),
                  _StickerTile(
                    title: loc.clearCache,
                    subtitle: loc.removeTemporaryFiles,
                    icon: Icons.delete_sweep_rounded,
                    destructive: true,
                    onTap: () => _confirmClearCache(context, textTheme),
                  ),
                  const SizedBox(height: 28),
                  const _SectionLabel(label: 'About'),
                  const SizedBox(height: 10),
                  _StickerTile(
                    title: loc.aboutNomad,
                    subtitle: '${loc.version} ${AppVersion.version}',
                    icon: Icons.info_rounded,
                    onTap: () => context.push('/settings/about'),
                    showChevron: true,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _confirmClearCache(BuildContext context, TextTheme textTheme) {
    final screenContext = context;
    final nomad = Theme.of(screenContext).extension<NomadColorsExtension>()!;
    final loc = AppLocalizations.of(screenContext)!;
    showDialog(
      context: screenContext,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: nomad.surface,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(NomadRadii.dialog)),
        title: Text(loc.clearCacheQuestion, style: textTheme.headlineMedium),
        content: Text(loc.clearCacheMessage, style: textTheme.bodySmall),
        actions: [
          TextButton(
            onPressed: () {
              HapticFeedback.lightImpact();
              Navigator.pop(dialogContext);
            },
            child: Text(loc.cancel,
                style:
                    textTheme.bodyMedium?.copyWith(color: nomad.textSecondary)),
          ),
          TextButton(
            onPressed: () {
              HapticFeedback.lightImpact();
              Navigator.pop(dialogContext);
              // Picker attachments can live in the OS temporary directory.
              // Clear only disposable render caches, never persisted data/files.
              PaintingBinding.instance.imageCache
                ..clear()
                ..clearLiveImages();
              RichMessageRenderer.clearCache();
              if (screenContext.mounted) {
                ScaffoldMessenger.of(screenContext).showSnackBar(
                  SnackBar(
                    content: Text(loc.cacheCleared, style: textTheme.bodySmall),
                    duration: const Duration(seconds: 2),
                    behavior: SnackBarBehavior.floating,
                    shape: RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.circular(NomadRadii.snackBar)),
                    margin: const EdgeInsets.all(20),
                  ),
                );
              }
            },
            child: Text(loc.confirm,
                style: textTheme.bodyMedium
                    ?.copyWith(color: Colors.red, fontWeight: FontWeight.w400)),
          ),
        ],
      ),
    );
  }

  String get _gpuBackendSubtitle {
    final last = _lastBackendName == null ? '' : ' · last: $_lastBackendName';
    switch (_gpuSetting) {
      case DesktopGpuBackendSetting.cuda:
        return _cudaInstalled
            ? 'CUDA$last · reload the model to apply'
            : 'CUDA selected · sidecar missing';
      case DesktopGpuBackendSetting.vulkan:
        return 'Vulkan$last';
      case DesktopGpuBackendSetting.auto:
        return 'Auto (Vulkan default)$last';
    }
  }

  Future<void> _chooseGpuBackend() async {
    final setting = await showDialog<DesktopGpuBackendSetting>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('GPU backend'),
        children: [
          for (final option in DesktopGpuBackendSetting.values)
            RadioListTile<DesktopGpuBackendSetting>(
              value: option,
              groupValue: _gpuSetting,
              title: Text(switch (option) {
                DesktopGpuBackendSetting.auto => 'Auto (Vulkan default)',
                DesktopGpuBackendSetting.vulkan => 'Vulkan',
                DesktopGpuBackendSetting.cuda => _cudaInstalled
                    ? 'CUDA (NVIDIA)'
                    : 'CUDA (sidecar not installed)',
              }),
              onChanged:
                  option == DesktopGpuBackendSetting.cuda && !_cudaInstalled
                      ? null
                      : (value) => Navigator.pop(dialogContext, value),
            ),
        ],
      ),
    );
    if (setting == null || setting == _gpuSetting) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(DesktopGpuService.prefKey, setting.name);
    if (mounted) {
      setState(() => _gpuSetting = setting);
    }
  }

  Future<void> _downloadCuda() async {
    setState(() {
      _cudaDownloading = true;
      _cudaDownloadProgress = 0;
    });
    try {
      await DesktopGpuService.downloadCudaSidecar(
        onProgress: (progress) {
          if (mounted) {
            setState(() => _cudaDownloadProgress = progress);
          }
        },
      );
      if (!mounted) return;
      setState(() {
        _cudaInstalled = true;
        _cudaDownloading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _cudaDownloading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('CUDA download failed: $error')),
      );
    }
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

/// Monochrome settings tile: a simple rounded icon container on the left and
/// a soft drop shadow under the whole card so it pops off the page.
class _StickerTile extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback? onTap;
  final Widget? trailing;
  final bool destructive;
  final bool showChevron;

  const _StickerTile({
    required this.title,
    required this.subtitle,
    required this.icon,
    this.onTap,
    this.trailing,
    this.destructive = false,
    this.showChevron = false,
  });

  @override
  Widget build(BuildContext context) {
    final nomad = Theme.of(context).extension<NomadColorsExtension>()!;
    final textTheme = Theme.of(context).textTheme;

    return BouncyTap(
      onTap: onTap,
      scaleDown: 0.97,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
        decoration: BoxDecoration(
          color: nomad.surface,
          borderRadius: BorderRadius.circular(NomadRadii.card),
          border: Border.all(color: nomad.border),
        ),
        child: Row(
          children: [
            _StickerChip(icon: icon),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: textTheme.bodyLarge?.copyWith(
                      color: nomad.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(subtitle, style: textTheme.bodySmall),
                ],
              ),
            ),
            if (trailing != null) trailing!,
            if (showChevron)
              Padding(
                padding: const EdgeInsets.only(left: 6),
                child: Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: nomad.textSecondary.withValues(alpha: 0.55),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Monochrome rounded icon container.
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
        child: Icon(
          icon,
          size: 19,
          color: nomad.textPrimary,
        ),
      ),
    );
  }
}
