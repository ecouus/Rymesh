import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// Round 40px header button on a quiet surface (the header recipe in docs/design.md).
class HeaderButton extends StatelessWidget {
  const HeaderButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.dark = false,
    this.fill,
  });
  final Color? fill;
  final Widget icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: Center(
        child: IconButton(
          tooltip: tooltip,
          onPressed: onPressed,
          icon: icon,
          iconSize: 20,
          style: IconButton.styleFrom(
            fixedSize: const Size(40, 40),
            minimumSize: const Size(40, 40),
            padding: EdgeInsets.zero,
            backgroundColor: dark
                ? colors.primary
                : colors.surfaceContainerLowest,
            foregroundColor: dark ? colors.onPrimary : colors.onSurface,
            disabledForegroundColor: colors.onSurfaceVariant.withValues(
              alpha: .4,
            ),
          ),
        ),
      ),
    );
  }
}

class HeaderBack extends StatelessWidget {
  const HeaderBack({super.key, this.fill});
  final Color? fill;
  @override
  Widget build(BuildContext context) => HeaderButton(
    tooltip: MaterialLocalizations.of(context).backButtonTooltip,
    icon: const Icon(Icons.chevron_left, size: 26),
    fill: fill,
    onPressed: () => Navigator.maybePop(context),
  );
}

/// Grouped-list card: surface fill, 14px corners, hairline edge, inset dividers.
class GroupCard extends StatelessWidget {
  const GroupCard({super.key, required this.children, this.margin});
  final List<Widget> children;
  final EdgeInsetsGeometry? margin;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      margin: margin ?? const EdgeInsets.symmetric(vertical: 6),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(RymeshTheme.groupRadius),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(children: children),
      ),
    );
  }
}

/// Small rounded status/meta pill.
class Pill extends StatelessWidget {
  const Pill({super.key, required this.child, this.onTap, this.leading});
  final Widget child;
  final Widget? leading;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerHigh,
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (leading != null) ...[leading!, const SizedBox(width: 4)],
              DefaultTextStyle.merge(
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: colors.onSurfaceVariant,
                ),
                child: child,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Lavender wash with a faint hand-drawn doodle pattern (circles, stars,
/// squares), drawn here; no external artwork.
class ChatBackdrop extends StatelessWidget {
  const ChatBackdrop({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: RymeshTheme.chatGradient(context),
      ),
    ),
    child: CustomPaint(
      painter: _DoodlePainter(RymeshTheme.chatDoodle(context)),
      child: child,
    ),
  );
}

class _DoodlePainter extends CustomPainter {
  const _DoodlePainter(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    const step = 86.0;
    var row = 0;
    for (var y = 30.0; y < size.height; y += step, row++) {
      for (var x = (row.isOdd ? 20.0 : 62.0); x < size.width; x += step) {
        final c = Offset(x, y);
        switch ((row * 3 + (x / step).floor()) % 4) {
          case 0:
            canvas.drawCircle(c, 7, paint);
          case 1:
            final path = Path()
              ..moveTo(c.dx, c.dy - 9)
              ..quadraticBezierTo(c.dx, c.dy, c.dx + 9, c.dy)
              ..quadraticBezierTo(c.dx, c.dy, c.dx, c.dy + 9)
              ..quadraticBezierTo(c.dx, c.dy, c.dx - 9, c.dy)
              ..quadraticBezierTo(c.dx, c.dy, c.dx, c.dy - 9);
            canvas.drawPath(path, paint);
          case 2:
            canvas.drawRRect(
              RRect.fromRectAndRadius(
                Rect.fromCenter(center: c, width: 14, height: 11),
                const Radius.circular(3),
              ),
              paint,
            );
          default:
            canvas.drawLine(c.translate(-6, 0), c.translate(6, 0), paint);
            canvas.drawLine(c.translate(0, -6), c.translate(0, 6), paint);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_DoodlePainter old) => old.color != color;
}

String clockOf(String ts) {
  final t = DateTime.tryParse(ts)?.toLocal();
  if (t == null) return '';
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(t.hour)}:${two(t.minute)}';
}
