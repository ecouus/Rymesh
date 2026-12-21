import 'dart:async';
import 'dart:ui' show FontFeature, ImageFilter;

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../api/client.dart';
import '../../api/models.dart';
import '../strings.dart';
import '../theme.dart';

/// Polls a device's hardware numbers for the chat screen, only while the
/// status card or the pinned strip is showing and the app is in front.
class MachineStatsController extends ChangeNotifier {
  MachineStatsController({
    required this.api,
    required this.node,
    this.interval = const Duration(seconds: 2),
  });

  static const pinKey = 'stats:pinned';
  static const hintKey = 'stats:hint-seen';

  final RymeshApi api;
  final String node;
  final Duration interval;

  MachineStats? stats;
  Object? failure;
  bool tooOld = false;
  bool pinned = false;
  bool expanded = false;
  bool hintVisible = false;
  bool _foreground = true;
  bool _disposed = false;
  bool _inFlight = false;
  Timer? _timer;

  bool get visible => expanded || pinned;
  bool get polling => _timer != null || _inFlight;
  bool get unsupported => stats != null && !stats!.supported;

  Future<void> restore() async {
    final prefs = await SharedPreferences.getInstance();
    if (_disposed) return;
    pinned = prefs.getBool(pinKey) ?? false;
    notifyListeners();
    _sync();
  }

  void toggleExpanded() => setExpanded(!expanded);

  void setExpanded(bool value) {
    if (expanded == value) return;
    expanded = value;
    hintVisible = false;
    if (value) _maybeShowHint();
    notifyListeners();
    _sync();
  }

  Future<void> _maybeShowHint() async {
    final prefs = await SharedPreferences.getInstance();
    if (_disposed || prefs.getBool(hintKey) == true) return;
    await prefs.setBool(hintKey, true);
    if (_disposed || !expanded) return;
    hintVisible = true;
    notifyListeners();
  }

  Future<void> setPinned(bool value) async {
    if (pinned == value) return;
    pinned = value;
    notifyListeners();
    _sync();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(pinKey, value);
  }

  void setForeground(bool value) {
    if (_foreground == value) return;
    _foreground = value;
    _sync();
  }

  void _sync() {
    if (_disposed) return;
    final want = visible && _foreground;
    if (want && _timer == null && !_inFlight) {
      _poll();
    } else if (!want) {
      _timer?.cancel();
      _timer = null;
    }
  }

  Future<void> _poll() async {
    _timer?.cancel();
    _timer = null;
    _inFlight = true;
    try {
      final next = await api.machineStats(node: node);
      if (_disposed) return;
      stats = next;
      failure = null;
      tooOld = false;
    } catch (e) {
      if (_disposed) return;
      failure = e;
      tooOld = e is ApiException && e.status == 404;
    } finally {
      _inFlight = false;
    }
    notifyListeners();
    if (!_disposed && visible && _foreground) {
      _timer = Timer(interval, _poll);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }
}

String _fmtBytes(double b) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = b;
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v >= 100 || i == 0 ? 0 : 1)} ${units[i]}';
}

String _pct(double v) => '${v.round()}%';

Color _barColor(double pct) => pct >= 85
    ? const Color(0xffd64545)
    : pct >= 65
    ? RymeshTheme.warning
    : RymeshTheme.success;

String _uptime(BuildContext c, int seconds) {
  final d = seconds ~/ 86400;
  final h = seconds % 86400 ~/ 3600;
  final m = seconds % 3600 ~/ 60;
  final day = S.chat(c, '天');
  final hour = S.chat(c, '小时');
  final minute = S.chat(c, '分钟');
  if (d > 0) return '$d$day $h$hour';
  if (h > 0) return '$h$hour $m$minute';
  return '$m$minute';
}

/// What the card or strip says when there is nothing to show yet.
String? _problem(BuildContext c, MachineStatsController ctl) {
  if (ctl.tooOld) return S.chat(c, '该设备版本过旧，升级后可查看');
  final s = ctl.stats;
  if (s != null && !s.supported) return S.chat(c, '该设备系统暂不支持查看状态');
  if (s == null && ctl.failure != null) {
    return S.chat(c, '读取失败：%s', S.tr(c, '${ctl.failure}'));
  }
  if (s == null) return S.chat(c, '读取中…');
  return null;
}

/// The slim one-line strip under the app bar (shown while pinned).
class MachineStatsStrip extends StatelessWidget {
  const MachineStatsStrip({super.key, required this.controller});
  final MachineStatsController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final colors = Theme.of(context).colorScheme;
      final s = controller.stats;
      final problem = _problem(context, controller);
      final parts = <String>[
        if (problem == null && s != null) ...[
          if (s.cpuPercent != null) 'CPU ${_pct(s.cpuPercent!)}',
          if (s.mem != null) '${S.chat(context, '内存')} ${_pct(s.mem!.percent)}',
          if (s.gpuPercent != null) 'GPU ${_pct(s.gpuPercent!)}',
        ],
      ];
      return AnimatedSize(
        duration: RymeshTheme.motion,
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: !controller.pinned
            ? const SizedBox(width: double.infinity)
            : Material(
                key: const Key('stats-strip'),
                color: colors.surfaceContainerHighest.withValues(alpha: 0.55),
                child: InkWell(
                  onTap: () => controller.setExpanded(true),
                  child: Container(
                    width: double.infinity,
                    height: 26,
                    alignment: Alignment.centerLeft,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        Icon(Icons.speed, size: 13, color: colors.primary),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            problem ?? parts.join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.2,
                              color: colors.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        Icon(
                          Icons.expand_more,
                          size: 16,
                          color: colors.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
      );
    },
  );
}

/// The translucent card that drops down over the chat, with a tap-away scrim.
class MachineStatsOverlay extends StatelessWidget {
  const MachineStatsOverlay({super.key, required this.controller});
  final MachineStatsController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final open = controller.expanded;
      return Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              ignoring: !open,
              child: GestureDetector(
                key: const Key('stats-scrim'),
                behavior: HitTestBehavior.opaque,
                onTap: () => controller.setExpanded(false),
                child: AnimatedOpacity(
                  duration: RymeshTheme.motion,
                  opacity: open ? 1 : 0,
                  child: const ColoredBox(color: Color(0x1f000000)),
                ),
              ),
            ),
          ),
          Positioned(
            top: 0,
            left: 10,
            right: 10,
            child: AnimatedSwitcher(
              duration: RymeshTheme.motion,
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, -0.08),
                    end: Offset.zero,
                  ).animate(animation),
                  child: child,
                ),
              ),
              child: open
                  ? _StatsCard(
                      key: const Key('stats-card'),
                      controller: controller,
                    )
                  : const SizedBox.shrink(key: ValueKey('stats-card-closed')),
            ),
          ),
        ],
      );
    },
  );
}

class _StatsCard extends StatelessWidget {
  const _StatsCard({super.key, required this.controller});
  final MachineStatsController controller;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    return ClipRRect(
      borderRadius: BorderRadius.circular(RymeshTheme.cardRadius),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Material(
          color: (dark ? const Color(0xff1d1f27) : Colors.white).withValues(
            alpha: 0.86,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.6,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
              child: ListenableBuilder(
                listenable: controller,
                builder: (context, _) => _content(context, colors),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext c, ColorScheme colors) {
    final s = controller.stats;
    final problem = _problem(c, controller);
    final muted = TextStyle(fontSize: 12, color: colors.onSurfaceVariant);
    final title = s == null || s.hostname.isEmpty
        ? S.chat(c, '状态')
        : s.hostname;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Text(S.chat(c, '固定'), style: muted),
            const SizedBox(width: 4),
            Transform.scale(
              scale: 0.8,
              child: Switch(
                key: const Key('stats-pin-toggle'),
                value: controller.pinned,
                onChanged: controller.setPinned,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ],
        ),
        if (controller.hintVisible)
          Padding(
            key: const Key('stats-pin-hint'),
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              S.chat(c, '打开「固定」，聊天时顶部会一直显示简要状态'),
              style: muted.copyWith(color: colors.primary),
            ),
          ),
        if (problem != null)
          Padding(
            key: const Key('stats-problem'),
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(problem, style: muted),
          )
        else if (s != null)
          ..._rows(c, s, colors),
        if (problem == null && controller.failure != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(S.chat(c, '更新失败，显示的是上一次的数据'), style: muted),
          ),
      ],
    );
  }

  List<Widget> _rows(BuildContext c, MachineStats s, ColorScheme colors) {
    final muted = TextStyle(fontSize: 11.5, color: colors.onSurfaceVariant);
    final extra = <String>[
      if (s.cpuTempC != null) '${S.chat(c, '温度')} ${s.cpuTempC!.round()}°C',
      if (s.cpuPowerW != null) 'CPU ${s.cpuPowerW!.toStringAsFixed(1)} W',
    ];
    return [
      if (s.cpuPercent != null)
        _BarRow(
          label: 'CPU',
          percent: s.cpuPercent!,
          value: _pct(s.cpuPercent!),
          sub: [if (s.cpuName.isNotEmpty) s.cpuName, ...extra].join(' · '),
        )
      else if (extra.isNotEmpty)
        _TextRow(label: 'CPU', value: extra.join(' · ')),
      if (s.cpuCores.length > 1) _Cores(cores: s.cpuCores),
      if (s.mem != null)
        _BarRow(
          label: S.chat(c, '内存'),
          percent: s.mem!.percent,
          value: '${_fmtBytes(s.mem!.used)} / ${_fmtBytes(s.mem!.total)}',
        ),
      if (s.swap != null)
        _BarRow(
          label: S.chat(c, '交换'),
          percent: s.swap!.percent,
          value: '${_fmtBytes(s.swap!.used)} / ${_fmtBytes(s.swap!.total)}',
        ),
      for (final g in s.gpus) ...[
        if (g.percent != null)
          _BarRow(
            label: 'GPU',
            percent: g.percent!,
            value: _pct(g.percent!),
            top: [
              if (g.name.isNotEmpty) g.name,
              if (g.tempC != null) '${g.tempC!.round()}°C',
              if (g.powerW != null) '${g.powerW!.toStringAsFixed(0)} W',
            ].join(' · '),
          )
        else if (g.tempC != null || g.powerW != null)
          _TextRow(
            label: 'GPU',
            value: [
              if (g.tempC != null) '${g.tempC!.round()}°C',
              if (g.powerW != null) '${g.powerW!.toStringAsFixed(0)} W',
            ].join(' · '),
          ),
        if (g.vramPercent != null)
          _BarRow(
            label: S.chat(c, '显存'),
            percent: g.vramPercent!,
            value: '${_fmtBytes(g.vramUsed!)} / ${_fmtBytes(g.vramTotal!)}',
          ),
      ],
      for (final d in s.disks)
        _BarRow(
          label: S.chat(c, '磁盘'),
          percent: d.percent,
          value: '${_fmtBytes(d.used)} / ${_fmtBytes(d.total)}',
          sub: d.label,
        ),
      if (s.powerW != null || s.uptime != null)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Wrap(
            spacing: 14,
            children: [
              if (s.powerW != null)
                Text(
                  '${S.chat(c, '功耗')} ${s.powerW!.toStringAsFixed(1)} W',
                  style: muted,
                ),
              if (s.uptime != null)
                Text(
                  '${S.chat(c, '运行')} ${_uptime(c, s.uptime!)}',
                  style: muted,
                ),
            ],
          ),
        ),
    ];
  }
}

class _BarRow extends StatelessWidget {
  const _BarRow({
    required this.label,
    required this.percent,
    required this.value,
    this.sub = '',
    this.top = '',
  });
  // `top` sits above the bar (a GPU's model), `sub` below it.
  final String label, value, sub, top;
  final double percent;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (top.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 58, bottom: 2),
              child: Text(
                top,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
              ),
            ),
          Row(
            children: [
              SizedBox(
                width: 58,
                child: Text(
                  label,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(end: (percent / 100).clamp(0, 1).toDouble()),
                    duration: RymeshTheme.motion,
                    builder: (_, v, _) => LinearProgressIndicator(
                      value: v,
                      minHeight: 6,
                      color: _barColor(percent),
                      backgroundColor: colors.onSurface.withValues(alpha: 0.1),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 118,
                child: Text(
                  value,
                  textAlign: TextAlign.right,
                  maxLines: 1,
                  style: const TextStyle(
                    fontSize: 12,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
          if (sub.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 58, top: 2),
              child: Text(
                sub,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
              ),
            ),
        ],
      ),
    );
  }
}

class _TextRow extends StatelessWidget {
  const _TextRow({required this.label, required this.value});
  final String label, value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        SizedBox(
          width: 58,
          child: Text(
            label,
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
        ),
        Text(value, style: const TextStyle(fontSize: 12)),
      ],
    ),
  );
}

/// Each CPU core as a tiny vertical bar.
class _Cores extends StatelessWidget {
  const _Cores({required this.cores});
  final List<double> cores;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(left: 58, top: 2, bottom: 4),
      child: SizedBox(
        height: 22,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (final v in cores.take(64))
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 0.6),
                  child: Stack(
                    alignment: Alignment.bottomCenter,
                    children: [
                      Container(
                        height: 22,
                        color: colors.onSurface.withValues(alpha: 0.08),
                      ),
                      Container(
                        height: 22 * (v / 100).clamp(0.04, 1),
                        color: _barColor(v),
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
}

/// Lays the pinned strip above [child] and the dropdown card over it.
class MachineStatsHost extends StatelessWidget {
  const MachineStatsHost({
    super.key,
    required this.controller,
    required this.child,
  });
  final MachineStatsController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Column(
        children: [
          MachineStatsStrip(controller: controller),
          Expanded(child: child),
        ],
      ),
      Positioned.fill(child: MachineStatsOverlay(controller: controller)),
    ],
  );
}
