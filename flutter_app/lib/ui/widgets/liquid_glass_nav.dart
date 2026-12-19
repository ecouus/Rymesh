import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

class LiquidNavItem {
  const LiquidNavItem({
    required this.key,
    required this.icon,
    required this.activeIcon,
    required this.label,
    this.badge = 0,
  });

  final Key key;
  final IconData icon;
  final IconData activeIcon;
  final String label;
  final int badge;
}

/// Floating liquid-glass bottom navigation dock inspired by flclashbeta's
/// NavigationDock: frosted glass pill backdrop, press-to-lift glass lens,
/// finger-draggable spring tracking with jelly stretch, haptic tick on tab
/// crossing, and clipped active tint/magnification inside the moving lens.
class LiquidGlassNavBar extends StatefulWidget {
  const LiquidGlassNavBar({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onSelect,
    this.pageProgress,
  });

  final List<LiquidNavItem> items;
  final int selectedIndex;
  final ValueChanged<int> onSelect;
  final ValueListenable<double>? pageProgress;

  @override
  State<LiquidGlassNavBar> createState() => _LiquidGlassNavBarState();
}

class _LiquidGlassNavBarState extends State<LiquidGlassNavBar>
    with TickerProviderStateMixin {
  late final AnimationController _posCtrl;
  late final AnimationController _liftCtrl;
  late final AnimationController _stretchCtrl;

  double _pos = 0; // 0 .. items.length - 1
  double _velocity = 0;
  bool _dragging = false;
  int _lastCrossed = 0;
  double _barWidth = 1;
  Offset? _touchLocal;

  static const _barHeight = 62.0;
  static const _pad = 4.0;

  @override
  void initState() {
    super.initState();
    _pos = widget.selectedIndex.toDouble();
    _lastCrossed = widget.selectedIndex;
    _posCtrl = AnimationController.unbounded(vsync: this, value: _pos)
      ..addListener(() {
        if (!_dragging && mounted) {
          setState(() => _pos = _posCtrl.value);
        }
      });
    _liftCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..addListener(() {
      if (mounted) setState(() {});
    });
    _stretchCtrl = AnimationController.unbounded(vsync: this, value: 0)
      ..addListener(() {
        if (mounted) setState(() {});
      });
    widget.pageProgress?.addListener(_onPageProgress);
  }

  void _onPageProgress() {
    if (_dragging || !mounted) return;
    final v = widget.pageProgress?.value;
    if (v == null) return;
    final clamped = v.clamp(0.0, (widget.items.length - 1).toDouble());
    if ((clamped - _pos).abs() > 0.001) {
      if (_posCtrl.isAnimating) _posCtrl.stop();
      setState(() => _pos = clamped);
    }
  }

  @override
  void didUpdateWidget(covariant LiquidGlassNavBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pageProgress != widget.pageProgress) {
      oldWidget.pageProgress?.removeListener(_onPageProgress);
      widget.pageProgress?.addListener(_onPageProgress);
    }
    if (oldWidget.selectedIndex != widget.selectedIndex && !_dragging) {
      _lastCrossed = widget.selectedIndex;
      if (widget.pageProgress == null) {
        _animateTo(widget.selectedIndex.toDouble());
      }
    }
  }

  void _animateTo(double target, {double velocity = 0}) {
    final spring = SpringDescription.withDampingRatio(
      mass: 1.0,
      stiffness: 380.0,
      ratio: 0.78,
    );
    _posCtrl.animateWith(SpringSimulation(spring, _pos, target, velocity));
    _stretchCtrl.animateWith(
      SpringSimulation(
        SpringDescription.withDampingRatio(
          mass: 1.0,
          stiffness: 140.0,
          ratio: 0.45,
        ),
        _stretchCtrl.value,
        0,
        0,
      ),
    );
  }

  double _indexFromDx(double dx) {
    final innerW = (_barWidth - _pad * 2).clamp(1.0, double.infinity);
    final slotW = innerW / widget.items.length;
    final raw = ((dx - _pad) / slotW) - 0.5;
    final maxIdx = (widget.items.length - 1).toDouble();
    // Rubber-band overdrag past edges like flclashbeta
    if (raw < 0) return raw * 0.28;
    if (raw > maxIdx) return maxIdx + (raw - maxIdx) * 0.28;
    return raw;
  }

  void _onPointerDown(PointerDownEvent e) {
    _dragging = true;
    _velocity = 0;
    _touchLocal = e.localPosition;
    _posCtrl.stop();
    _liftCtrl.animateTo(1.0, curve: Curves.easeOutCubic);
    final target = _indexFromDx(e.localPosition.dx);
    setState(() => _pos = target);
    final rounded = target.round().clamp(0, widget.items.length - 1);
    if (rounded != _lastCrossed) {
      _lastCrossed = rounded;
      HapticFeedback.selectionClick();
    }
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (!_dragging) return;
    _touchLocal = e.localPosition;
    final next = _indexFromDx(e.localPosition.dx);
    final delta = next - _pos;
    _velocity = delta * 45.0;
    final stretch = (delta.abs() * 1.4).clamp(0.0, 0.16);
    _stretchCtrl.value = stretch;
    setState(() => _pos = next);
    final rounded = next.round().clamp(0, widget.items.length - 1);
    if (rounded != _lastCrossed) {
      _lastCrossed = rounded;
      HapticFeedback.selectionClick();
    }
  }

  void _onPointerEnd() {
    if (!_dragging) return;
    _dragging = false;
    _touchLocal = null;
    // Project slightly forward with velocity for snappy fling feel
    final projected = (_pos + _velocity * 0.018).round().clamp(
      0,
      widget.items.length - 1,
    );
    _liftCtrl.animateTo(0.0, curve: Curves.easeOutCubic);
    _animateTo(projected.toDouble(), velocity: _velocity.clamp(-6.0, 6.0));
    if (projected != widget.selectedIndex) {
      widget.onSelect(projected);
    }
  }

  @override
  void dispose() {
    widget.pageProgress?.removeListener(_onPageProgress);
    _posCtrl.dispose();
    _liftCtrl.dispose();
    _stretchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final colors = Theme.of(context).colorScheme;
    final count = widget.items.length;
    final lift = _liftCtrl.value;
    final stretch = _stretchCtrl.value;

    final activeColor = dark
        ? const Color(0xFF60A5FA)
        : const Color(0xFF2563EB);
    final inactiveColor = colors.onSurfaceVariant;

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxDockW = (count * 96.0 + 24.0).clamp(240.0, 340.0);
        final width = constraints.maxWidth < 220.0
            ? constraints.maxWidth
            : constraints.maxWidth.clamp(220.0, maxDockW);
        _barWidth = width;
        final innerW = width - _pad * 2;
        final slotW = innerW / count;

        // Sliding lens geometry with press-lift expansion & jelly stretch
        final lensGrowth = 6.0 * lift;
        final lensW = (slotW + lensGrowth * 2) * (1 + stretch);
        final lensH = (_barHeight - _pad * 2 + 2 * lift) * (1 - stretch * 0.55);
        final lensCenterX = _pad + (_pos + 0.5) * slotW;
        final lensLeft = (lensCenterX - lensW / 2).clamp(
          2.0,
          width - lensW - 2.0,
        );
        final lensTop = (_barHeight - lensH) / 2;
        final lensRect = Rect.fromLTWH(lensLeft, lensTop, lensW, lensH);

        Widget buildRow({required bool activeLayer}) => Row(
          children: [
            for (var i = 0; i < count; i++)
              Expanded(
                child: KeyedSubtree(
                  key: activeLayer ? null : widget.items[i].key,
                  child: Center(
                    child: Transform.scale(
                      scale: activeLayer ? (1.0 + 0.08 * lift) : 1.0,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildIcon(
                            widget.items[i],
                            activeLayer ? activeColor : inactiveColor,
                            active: activeLayer,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            widget.items[i].label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: activeLayer
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: activeLayer ? activeColor : inactiveColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );

        return Center(
          child: Listener(
            onPointerDown: _onPointerDown,
            onPointerMove: _onPointerMove,
            onPointerUp: (_) => _onPointerEnd(),
            onPointerCancel: (_) => _onPointerEnd(),
            child: Container(
                width: width,
                height: _barHeight,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(100),
                  boxShadow: dark
                      ? const [
                          BoxShadow(
                            color: Color(0x66000000),
                            blurRadius: 24,
                            offset: Offset(0, 8),
                          ),
                        ]
                      : const [
                          BoxShadow(
                            color: Color(0x22000000),
                            blurRadius: 22,
                            offset: Offset(0, 8),
                          ),
                        ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(100),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        // 1. Frosted liquid-glass dock base + specular rim
                        DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(100),
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: dark
                                  ? const [
                                      Color(0xB82C3038),
                                      Color(0xA61D2026),
                                    ]
                                  : const [
                                      Color(0xCCFDFDFC),
                                      Color(0xB5F0F2F0),
                                    ],
                            ),
                            border: Border.all(
                              color: dark
                                  ? Colors.white.withValues(alpha: 0.16)
                                  : Colors.white.withValues(alpha: 0.85),
                              width: 1.0,
                            ),
                          ),
                        ),
                        // 2. Subtle touch-following specular glow
                        if (_touchLocal != null)
                          IgnorePointer(
                            child: CustomPaint(
                              painter: _TouchGlowPainter(
                                center: _touchLocal!,
                                dark: dark,
                              ),
                            ),
                          ),
                        // 3. Sliding liquid-glass lens platter
                        Positioned.fromRect(
                          rect: lensRect,
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(100),
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: dark
                                      ? [
                                          Colors.white.withValues(
                                            alpha: 0.14 + 0.08 * lift,
                                          ),
                                          Colors.white.withValues(
                                            alpha: 0.06 + 0.04 * lift,
                                          ),
                                        ]
                                      : [
                                          Colors.white.withValues(
                                            alpha: 0.94,
                                          ),
                                          const Color(0xFFDBEAFE).withValues(
                                            alpha: 0.88 - 0.16 * lift,
                                          ),
                                        ],
                                ),
                                border: Border.all(
                                  color: dark
                                      ? Colors.white.withValues(
                                          alpha: 0.24 + 0.18 * lift,
                                        )
                                      : Colors.white.withValues(alpha: 0.95),
                                  width: 1.1,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: dark
                                        ? Colors.black.withValues(alpha: 0.20)
                                        : const Color(0xFF3B82F6).withValues(
                                            alpha: 0.10 + 0.06 * lift,
                                          ),
                                    blurRadius: 10 + 2 * lift,
                                    offset: const Offset(0, 2),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        // 4. Base inactive icons/labels (masked outside the sliding lens to prevent ghosting)
                        ClipPath(
                          clipper: _InversePillClipper(lensRect),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: _pad),
                            child: buildRow(activeLayer: false),
                          ),
                        ),
                        // 5. Clipped active-tinted & slightly magnified layer inside the sliding lens!
                        IgnorePointer(
                          child: ClipPath(
                            clipper: _PillClipper(lensRect),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: _pad,
                              ),
                              child: buildRow(activeLayer: true),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        );
      },
    );
  }

  Widget _buildIcon(LiquidNavItem item, Color color, {required bool active}) {
    final icon = Icon(
      active ? item.activeIcon : item.icon,
      size: 23,
      color: color,
    );
    if (item.badge <= 0) return icon;
    return Badge(label: Text('${item.badge}'), child: icon);
  }
}

class _PillClipper extends CustomClipper<Path> {
  const _PillClipper(this.rect);
  final Rect rect;

  @override
  Path getClip(Size size) => Path()
    ..addRRect(RRect.fromRectAndRadius(rect, const Radius.circular(100)));

  @override
  bool shouldReclip(_PillClipper old) => old.rect != rect;
}

class _InversePillClipper extends CustomClipper<Path> {
  const _InversePillClipper(this.rect);
  final Rect rect;

  @override
  Path getClip(Size size) => Path()
    ..fillType = PathFillType.evenOdd
    ..addRect(Offset.zero & size)
    ..addRRect(RRect.fromRectAndRadius(rect, const Radius.circular(100)));

  @override
  bool shouldReclip(_InversePillClipper old) => old.rect != rect;
}

class _TouchGlowPainter extends CustomPainter {
  const _TouchGlowPainter({required this.center, required this.dark});
  final Offset center;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..shader = RadialGradient(
        colors: [
          (dark ? const Color(0xFF60A5FA) : const Color(0xFF3B82F6)).withValues(
            alpha: dark ? 0.18 : 0.16,
          ),
          Colors.transparent,
        ],
      ).createShader(Rect.fromCircle(center: center, radius: 44));
    canvas.drawCircle(center, 44, paint);
  }

  @override
  bool shouldRepaint(_TouchGlowPainter old) =>
      old.center != center || old.dark != dark;
}
