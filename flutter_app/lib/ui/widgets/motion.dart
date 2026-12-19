import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Traveling light shimmer sweep across AI thinking/active status text
/// (adapted from motion-ui-library Text Shimmer / Thinking text).
class ShimmerText extends StatefulWidget {
  const ShimmerText(
    this.text, {
    super.key,
    this.style,
    this.baseColor,
    this.highlightColor,
  });

  final String text;
  final TextStyle? style;
  final Color? baseColor;
  final Color? highlightColor;

  @override
  State<ShimmerText> createState() => _ShimmerTextState();
}

class _ShimmerTextState extends State<ShimmerText>
    with SingleTickerProviderStateMixin {
  bool get _isWidgetTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('Test');

  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );

  @override
  void initState() {
    super.initState();
    if (!_isWidgetTest) _ctrl.repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final base = widget.baseColor ?? colors.onSurfaceVariant;
    final hi = widget.highlightColor ?? colors.onSurface;
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, child) {
        final t = _ctrl.value * 2 - 0.5;
        return ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (bounds) => LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            stops: [
              (t - 0.25).clamp(0.0, 1.0),
              t.clamp(0.0, 1.0),
              (t + 0.25).clamp(0.0, 1.0),
            ],
            colors: [base, hi, base],
          ).createShader(bounds),
          child: child,
        );
      },
      child: Text(
        widget.text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: widget.style,
      ),
    );
  }
}

/// Animated traveling light beam along a rounded card border for pending
/// approval cards (adapted from motion-ui-library Border Beam).
class BorderBeamCard extends StatefulWidget {
  const BorderBeamCard({
    super.key,
    required this.child,
    this.color = const Color(0xFFE08A2E),
    this.radius = 16,
    this.backgroundColor,
    this.margin,
  });

  final Widget child;
  final Color color;
  final double radius;
  final Color? backgroundColor;
  final EdgeInsetsGeometry? margin;

  @override
  State<BorderBeamCard> createState() => _BorderBeamCardState();
}

class _BorderBeamCardState extends State<BorderBeamCard>
    with SingleTickerProviderStateMixin {
  bool get _isWidgetTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('Test');

  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2800),
  );

  @override
  void initState() {
    super.initState();
    if (!_isWidgetTest) _ctrl.repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bg =
        widget.backgroundColor ??
        Theme.of(context).colorScheme.surfaceContainerLow;
    return Padding(
      padding: widget.margin ?? EdgeInsets.zero,
      child: AnimatedBuilder(
        animation: _ctrl,
        builder: (context, child) => CustomPaint(
          foregroundPainter: _BeamPainter(
            progress: _ctrl.value,
            color: widget.color,
            radius: widget.radius,
          ),
          child: child,
        ),
        child: Material(
          color: bg,
          borderRadius: BorderRadius.circular(widget.radius),
          clipBehavior: Clip.antiAlias,
          child: widget.child,
        ),
      ),
    );
  }
}

class _BeamPainter extends CustomPainter {
  const _BeamPainter({
    required this.progress,
    required this.color,
    required this.radius,
  });

  final double progress;
  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(
      rect.deflate(0.9),
      Radius.circular(radius),
    );
    // Subtle base hairline border
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = color.withValues(alpha: 0.25)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );
    // Traveling bright beam arc
    final angle = progress * math.pi * 2;
    final paint = Paint()
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: math.pi * 2,
        transform: GradientRotation(angle),
        stops: const [0.0, 0.14, 0.28, 1.0],
        colors: [
          color.withValues(alpha: 0.0),
          color.withValues(alpha: 0.92),
          color.withValues(alpha: 0.0),
          color.withValues(alpha: 0.0),
        ],
      ).createShader(rect)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8;
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(_BeamPainter old) =>
      old.progress != progress || old.color != color || old.radius != radius;
}

/// Spring icon-swap copy button: swaps copy icon to green checkmark on tap
/// and resets after 1.5s (adapted from motion-ui-library Copy button).
class AnimatedCopyButton extends StatefulWidget {
  const AnimatedCopyButton({
    super.key,
    required this.text,
    this.tooltip,
    this.size = 18,
    this.style,
  });

  final String text;
  final String? tooltip;
  final double size;
  final ButtonStyle? style;

  @override
  State<AnimatedCopyButton> createState() => _AnimatedCopyButtonState();
}

class _AnimatedCopyButtonState extends State<AnimatedCopyButton> {
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    HapticFeedback.lightImpact();
    if (!mounted) return;
    setState(() => _copied = true);
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    if (mounted) setState(() => _copied = false);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: widget.tooltip,
      visualDensity: VisualDensity.compact,
      style: widget.style,
      onPressed: _copy,
      icon: AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        transitionBuilder: (child, anim) => ScaleTransition(
          scale: CurvedAnimation(parent: anim, curve: Curves.easeOutBack),
          child: FadeTransition(opacity: anim, child: child),
        ),
        child: _copied
            ? Icon(
                Icons.check_rounded,
                key: const ValueKey('copied'),
                size: widget.size,
                color: const Color(0xFF178A6A),
              )
            : Icon(
                Icons.copy_rounded,
                key: const ValueKey('copy'),
                size: widget.size,
                color: colors.onSurfaceVariant,
              ),
      ),
    );
  }
}

/// Bell icon that gently wiggles when new approvals arrive
/// (adapted from motion-ui-library Bell button).
class BellWiggleIcon extends StatefulWidget {
  const BellWiggleIcon({super.key, required this.count});
  final int count;

  @override
  State<BellWiggleIcon> createState() => _BellWiggleIconState();
}

class _BellWiggleIconState extends State<BellWiggleIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 620),
  );

  @override
  void initState() {
    super.initState();
    if (widget.count > 0) _ctrl.forward(from: 0);
  }

  @override
  void didUpdateWidget(covariant BellWiggleIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.count > oldWidget.count) {
      _ctrl.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _ctrl,
    builder: (context, child) {
      final t = _ctrl.value;
      final angle = math.sin(t * math.pi * 4) * (1 - t) * 0.28;
      return Transform.rotate(angle: angle, child: child);
    },
    child: Badge(
      label: Text('${widget.count}'),
      child: const Icon(Icons.notifications_outlined),
    ),
  );
}

/// Soft breathing pulse dot for live voice recording indicator.
class PulseDot extends StatefulWidget {
  const PulseDot({
    super.key,
    this.color = const Color(0xFFEF4444),
    this.size = 8,
  });
  final Color color;
  final double size;

  @override
  State<PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<PulseDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void initState() {
    super.initState();
    final inTest = WidgetsBinding.instance.runtimeType.toString().contains(
      'Test',
    );
    if (!inTest) _ctrl.repeat(reverse: true);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _ctrl,
    builder: (context, _) {
      final t = Curves.easeInOut.transform(_ctrl.value);
      return Container(
        width: widget.size,
        height: widget.size,
        decoration: BoxDecoration(
          color: widget.color.withValues(alpha: 0.45 + 0.55 * t),
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: widget.color.withValues(alpha: 0.35 * t),
              blurRadius: 6 * t,
              spreadRadius: 1.5 * t,
            ),
          ],
        ),
      );
    },
  );
}
