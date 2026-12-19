import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import '../../l10n/app_localizations.dart';
import '../models/hf_model.dart';
import '../services/performance_service.dart';
import '../theme/nomad_theme.dart';
import 'nomad_animations.dart';

enum BackdropState { idle, loading, streaming }

/// Warns before selecting a model whose recommended RAM exceeds the device —
/// Smart (7 GB+) and Pro (16 GB) on < 8 GB phones can OOM or crawl. Returns
/// whether to proceed with the selection/load.
Future<bool> confirmHeavyModelLoad(
    BuildContext context, HFModel model, int deviceRamGb) async {
  if (deviceRamGb <= 0 || deviceRamGb >= 8 || model.requiredRAM < 7) {
    return true;
  }
  final proceed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('${model.name} needs ${model.requiredRAM} GB+ RAM'),
      content: Text('This phone has $deviceRamGb GB. ${model.name} may crash '
          'or run very slowly. Continue?'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Load anyway'),
        ),
      ],
    ),
  );
  return proceed == true;
}

class NomadSectionLabel extends StatelessWidget {
  const NomadSectionLabel(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final nomad = Theme.of(context).extension<NomadColorsExtension>()!;
    return Text(
      label.toUpperCase(),
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: nomad.textTertiary,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.6,
            fontSize: 10.5,
          ),
    );
  }
}

class NomadStickerChip extends StatelessWidget {
  const NomadStickerChip({super.key, required this.icon, this.size = 44});

  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final nomad = Theme.of(context).extension<NomadColorsExtension>()!;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: nomad.surfaceSecondary,
        borderRadius: BorderRadius.circular(NomadRadii.control),
        border: Border.all(color: nomad.border),
      ),
      alignment: Alignment.center,
      child: Icon(icon, size: size * 0.44, color: nomad.textPrimary),
    );
  }
}

/// A living "aurora" backdrop: a handful of soft, slowly drifting colour blobs
/// over the page background. It breathes gently while idle and warms to a rosy
/// palette while a model is loading, transitioning smoothly between the two.
class NomadBackdrop extends StatefulWidget {
  final bool compact;
  final BackdropState state;

  const NomadBackdrop({
    super.key,
    this.compact = false,
    this.state = BackdropState.idle,
  });

  @override
  State<NomadBackdrop> createState() => _NomadBackdropState();
}

class _NomadBackdropState extends State<NomadBackdrop>
    with TickerProviderStateMixin {
  late final AnimationController _drift;
  late final AnimationController _loadCtrl;
  late final Animation<double> _loadAnim;

  @override
  void initState() {
    super.initState();
    _drift = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 28),
    );
    // The drifting aurora repaints the entire screen every frame. Phones and
    // the Windows window keep one still frame so scrolling and typing are
    // not competing with a full-screen shader.
    if (!PerformanceService.instance.keepFrameStill) {
      _drift.repeat();
    }
    _loadCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
      value: widget.state == BackdropState.loading ? 1.0 : 0.0,
    );
    _loadAnim = CurvedAnimation(parent: _loadCtrl, curve: Curves.easeInOut);
  }

  @override
  void didUpdateWidget(NomadBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.state != oldWidget.state) {
      // On constrained phones, avoid a full-screen composited animation while
      // the model is loading or streaming. The state still updates instantly,
      // but inference and scrolling keep the frame budget.
      if (PerformanceService.instance.keepFrameStill) {
        _loadCtrl.value = widget.state == BackdropState.loading
            ? 1.0
            : widget.state == BackdropState.streaming
                ? 0.45
                : 0.0;
        return;
      }
      if (widget.state == BackdropState.loading) {
        _loadCtrl.animateTo(1.0, duration: const Duration(milliseconds: 1100));
      } else if (widget.state == BackdropState.streaming) {
        // Streaming uses a gentler shift — go to 0.45 for a subtler warm tint
        _loadCtrl.animateTo(0.45, duration: const Duration(milliseconds: 1800));
      } else {
        _loadCtrl.animateTo(0.0, duration: const Duration(milliseconds: 1400));
      }
    }
  }

  @override
  void dispose() {
    _drift.dispose();
    _loadCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = Theme.of(context).extension<NomadColorsExtension>()!.background;

    if (PerformanceService.instance.keepFrameStill ||
        PerformanceService.instance.isLowEnd) {
      final staticLoadT = widget.state == BackdropState.loading
          ? 1.0
          : widget.state == BackdropState.streaming
              ? 0.45
              : 0.0;
      return IgnorePointer(
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _AuroraPainter(
              t: 0.0,
              loadT: staticLoadT,
              isDark: isDark,
              bg: bg,
            ),
            size: Size.infinite,
          ),
        ),
      );
    }

    return IgnorePointer(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: Listenable.merge([_drift, _loadAnim]),
          builder: (context, _) {
            return CustomPaint(
              painter: _AuroraPainter(
                t: _drift.value,
                loadT: _loadAnim.value,
                isDark: isDark,
                bg: bg,
              ),
              size: Size.infinite,
            );
          },
        ),
      ),
    );
  }
}

class _Blob {
  final double baseX; // fractional 0..1
  final double baseY;
  final double ampX;
  final double ampY;
  final double phase;
  final double radius; // fraction of the shortest side
  final int colorIndex;
  const _Blob(this.baseX, this.baseY, this.ampX, this.ampY, this.phase,
      this.radius, this.colorIndex);
}

class _AuroraPainter extends CustomPainter {
  final double t;
  final double loadT;
  final bool isDark;
  final Color bg;

  _AuroraPainter({
    required this.t,
    required this.loadT,
    required this.isDark,
    required this.bg,
  });

  // Idle palette — a quiet mint, sky and lilac wash.
  static const _idleLight = [
    Color(0xFF9BEBD0),
    Color(0xFFA9C9F5),
    Color(0xFFCDBDF2),
  ];
  static const _idleDark = [
    Color(0xFF4FD1A5),
    Color(0xFF4C7FB8),
    Color(0xFF7B62C9),
  ];
  // Loading palette — a soft warm peach.
  static const _loadLight = [
    Color(0xFFF3B8C9),
    Color(0xFFF6D3AE),
    Color(0xFFE2C3F0),
  ];
  static const _loadDark = [
    Color(0xFFB96A86),
    Color(0xFFA8734F),
    Color(0xFF8E6BB0),
  ];

  static const List<_Blob> _blobs = [
    _Blob(0.16, 0.84, 0.08, 0.05, 0.0, 0.70, 0),
    _Blob(0.84, 0.90, 0.09, 0.04, 1.9, 0.78, 1),
    _Blob(0.74, 0.24, 0.08, 0.06, 3.6, 0.56, 2),
    _Blob(0.22, 0.26, 0.07, 0.05, 5.1, 0.50, 1),
  ];

  Color _colorFor(int index) {
    final idle = isDark ? _idleDark[index] : _idleLight[index];
    final load = isDark ? _loadDark[index] : _loadLight[index];
    return Color.lerp(idle, load, loadT)!;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..color = bg);

    final shortest = size.shortestSide;
    final tau = 2 * math.pi;
    // Slightly livelier motion while loading.
    final speed = 1.0 + loadT * 0.4;
    // Kept low: the backdrop is a wash behind the content, not a light show.
    final baseAlpha = (isDark ? 0.13 : 0.11) + loadT * 0.03;

    for (final b in _blobs) {
      final angle = t * tau * speed + b.phase;
      final dx = (b.baseX + b.ampX * math.sin(angle)) * size.width;
      final dy = (b.baseY + b.ampY * math.cos(angle * 0.9)) * size.height;
      final r = b.radius * shortest * (1.0 + 0.06 * math.sin(angle * 0.7));
      final color = _colorFor(b.colorIndex);

      final paint = Paint()
        ..shader = RadialGradient(
          colors: [
            color.withValues(alpha: baseAlpha),
            color.withValues(alpha: 0.0),
          ],
          stops: const [0.0, 1.0],
        ).createShader(Rect.fromCircle(center: Offset(dx, dy), radius: r));
      canvas.drawCircle(Offset(dx, dy), r, paint);
    }

    // A soft veil from the centre keeps the middle of the screen calm and
    // text legible, while colour pools toward the edges.
    final veil = Paint()
      ..shader = RadialGradient(
        colors: [
          bg.withValues(alpha: isDark ? 0.58 : 0.52),
          bg.withValues(alpha: 0.0),
        ],
        stops: const [0.0, 0.78],
      ).createShader(
        Rect.fromCircle(
          center: Offset(size.width * 0.5, size.height * 0.42),
          radius: shortest * 0.95,
        ),
      );
    canvas.drawRect(rect, veil);
  }

  @override
  bool shouldRepaint(_AuroraPainter old) =>
      t != old.t || loadT != old.loadT || isDark != old.isDark || bg != old.bg;
}

// ============================================================================
// NomadDottedBackground — soft low-opacity dot pattern. Cheap (single
// CustomPainter, no animation). Use as a background layer to give any
// page that playful sticker-on-paper feel.
// ============================================================================
class NomadDottedBackground extends StatelessWidget {
  final Widget child;
  final double spacing;
  final double radius;
  final double opacity;

  const NomadDottedBackground({
    super.key,
    required this.child,
    this.spacing = 24.0,
    this.radius = 1.0,
    this.opacity = 0.05,
  });

  @override
  Widget build(BuildContext context) {
    final nomad = Theme.of(context).extension<NomadColorsExtension>()!;
    return Stack(
      children: [
        Positioned.fill(
          child: RepaintBoundary(
            child: CustomPaint(
              painter: _NomadDotPatternPainter(
                color: nomad.textPrimary,
                spacing: spacing,
                radius: radius,
                opacity: opacity,
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class _NomadDotPatternPainter extends CustomPainter {
  final Color color;
  final double spacing;
  final double radius;
  final double opacity;

  _NomadDotPatternPainter({
    required this.color,
    required this.spacing,
    required this.radius,
    required this.opacity,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color.withValues(alpha: opacity);
    for (double y = spacing / 2; y < size.height; y += spacing) {
      for (double x = spacing / 2; x < size.width; x += spacing) {
        canvas.drawCircle(Offset(x, y), radius, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _NomadDotPatternPainter old) =>
      old.color != color ||
      old.spacing != spacing ||
      old.radius != radius ||
      old.opacity != opacity;
}

class NomadBackButton extends StatelessWidget {
  final VoidCallback onTap;
  final String? label;

  const NomadBackButton({super.key, required this.onTap, this.label});

  @override
  Widget build(BuildContext context) {
    final nomad = Theme.of(context).extension<NomadColorsExtension>()!;
    final textTheme = Theme.of(context).textTheme;
    final label = this.label ?? AppLocalizations.of(context)?.back ?? 'Back';

    return BouncyTap(
      onTap: onTap,
      scaleDown: 0.92,
      tooltip: label,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            SvgPicture.asset(
              'assets/images/back_icon.svg',
              width: 24,
              height: 24,
              colorFilter: ColorFilter.mode(
                nomad.textSecondary,
                BlendMode.srcIn,
              ),
            ),
            const SizedBox(width: 13),
            Text(
              label,
              style: textTheme.bodyMedium?.copyWith(
                color: nomad.textSecondary,
                height: 1.22,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class NomadTitle extends StatelessWidget {
  final String title;
  final String? subtitle;

  const NomadTitle({super.key, required this.title, this.subtitle});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          header: true,
          child: Text(title, style: textTheme.displaySmall),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 6),
          Text(subtitle!, style: textTheme.bodySmall),
        ],
      ],
    );
  }
}

class NomadEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;

  const NomadEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    final nomad = Theme.of(context).extension<NomadColorsExtension>()!;
    final textTheme = Theme.of(context).textTheme;

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: nomad.surface,
              borderRadius: BorderRadius.circular(NomadRadii.control),
              border: Border.all(color: nomad.border),
            ),
            child: Icon(icon, size: 24, color: nomad.textSecondary),
          ),
          const SizedBox(height: 16),
          Text(
            title,
            style: textTheme.titleMedium?.copyWith(color: nomad.textPrimary),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 6),
            Text(
              subtitle!,
              style: textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ],
        ],
      ),
    );
  }
}

class NomadThinkingIndicator extends StatefulWidget {
  const NomadThinkingIndicator({super.key});

  @override
  State<NomadThinkingIndicator> createState() => _NomadThinkingIndicatorState();
}

class _NomadThinkingIndicatorState extends State<NomadThinkingIndicator>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: const Duration(milliseconds: 1000),
      vsync: this,
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  double _phase(int i) {
    final raw = (_controller.value + i * 0.2) % 1.0;
    return raw < 0.5 ? raw * 2.0 : 2.0 - raw * 2.0;
  }

  @override
  Widget build(BuildContext context) {
    final nomad = Theme.of(context).extension<NomadColorsExtension>()!;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: List.generate(3, (index) {
              final a = _phase(index);
              return Container(
                margin: const EdgeInsets.symmetric(horizontal: 3),
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: nomad.textSecondary.withValues(alpha: 0.3 + 0.7 * a),
                  shape: BoxShape.circle,
                ),
              );
            }),
          );
        },
      ),
    );
  }
}

class NomadSendButton extends StatelessWidget {
  final VoidCallback? onTap;
  final VoidCallback? onStop;
  final bool isEnabled;
  final bool isStreaming;

  const NomadSendButton({
    super.key,
    this.onTap,
    this.onStop,
    required this.isEnabled,
    this.isStreaming = false,
  });

  @override
  Widget build(BuildContext context) {
    final nomad = Theme.of(context).extension<NomadColorsExtension>()!;
    final onPressed = isStreaming ? onStop : (isEnabled ? onTap : null);
    final label = isStreaming ? 'Stop generating' : 'Send message';

    return BouncyTap(
      onTap: onPressed,
      scaleDown: 0.85,
      tooltip: label,
      borderRadius: BorderRadius.circular(NomadRadii.control),
      child: SizedBox.square(
        dimension: 48,
        child: Center(
          child: Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: onPressed != null
                  ? nomad.textPrimary
                  : nomad.surfaceSecondary,
              borderRadius: BorderRadius.circular(NomadRadii.chip),
              border: Border.all(
                color: onPressed != null ? nomad.textPrimary : nomad.border,
              ),
            ),
            alignment: Alignment.center,
            child: isStreaming
                ? Icon(Icons.stop_rounded, color: nomad.background, size: 20)
                : Image.asset(
                    'assets/images/arrow.png',
                    width: 18,
                    height: 18,
                    color: onPressed != null
                        ? nomad.background
                        : nomad.textSecondary,
                  ),
          ),
        ),
      ),
    );
  }
}
