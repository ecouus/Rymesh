import 'package:material_ui/material_ui.dart';

import '../strings.dart';
import '../theme.dart';
import 'chrome.dart';
import 'machine_stats.dart';

class ConversationLayout extends StatelessWidget {
  const ConversationLayout({
    super.key,
    required this.title,
    required this.actions,
    required this.stats,
    required this.body,
  });

  final Widget title, body;
  final List<Widget> actions;
  final MachineStatsController stats;

  @override
  Widget build(BuildContext context) => ChatBackdrop(
    child: Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        leading: HeaderBack(fill: RymeshTheme.chatBubble(context)),
        leadingWidth: 48,
        titleSpacing: 2,
        centerTitle: false,
        title: title,
        actions: [...actions, const SizedBox(width: 6)],
      ),
      body: MachineStatsHost(controller: stats, child: body),
    ),
  );
}

class ConversationTitle extends StatelessWidget {
  const ConversationTitle({
    super.key,
    this.tapKey,
    required this.leading,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final Key? tapKey;
  final Widget leading, subtitle;
  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: RymeshTheme.chatBubble(context),
    borderRadius: BorderRadius.circular(RymeshTheme.composerRadius),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      key: tapKey,
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 210),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 5, 12, 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              leading,
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        height: 18 / 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    subtitle,
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class ConversationFooter extends StatelessWidget {
  const ConversationFooter({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    ),
  );
}

class ConversationTimeline extends StatefulWidget {
  const ConversationTimeline({
    super.key,
    required this.viewportKey,
    required this.controller,
    required this.composerFocus,
    required this.centerKey,
    required this.loadingOlder,
    required this.olderCount,
    required this.currentCount,
    required this.itemBuilder,
    this.loadingKey,
  });

  final Key viewportKey, centerKey;
  final Key? loadingKey;
  final ScrollController controller;
  final FocusNode composerFocus;
  final bool loadingOlder;
  final int olderCount, currentCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  State<ConversationTimeline> createState() => _ConversationTimelineState();
}

class _ConversationTimelineState extends State<ConversationTimeline> {
  bool _scrolledByUser = false;
  bool _followComposer = false;
  double? _height;
  int _settleRequest = 0;

  @override
  void initState() {
    super.initState();
    widget.composerFocus.addListener(_onComposerFocus);
    _onComposerFocus();
  }

  @override
  void dispose() {
    widget.composerFocus.removeListener(_onComposerFocus);
    super.dispose();
  }

  void _onComposerFocus() {
    final controller = widget.controller;
    _followComposer =
        widget.composerFocus.hasFocus &&
        (!_scrolledByUser ||
            (controller.hasClients && controller.position.extentAfter <= 24));
    if (!_followComposer) _settleRequest++;
  }

  void _settleAtBottom(int request, [int remaining = 4]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || request != _settleRequest || !_followComposer) return;
      final controller = widget.controller;
      if (!controller.hasClients) return;
      final position = controller.position;
      if (position.extentAfter <= 0.5) return;
      controller.jumpTo(position.maxScrollExtent);
      if (remaining > 0) _settleAtBottom(request, remaining - 1);
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final oldHeight = _height;
      _height = constraints.maxHeight;
      if (_followComposer &&
          oldHeight != null &&
          constraints.maxHeight < oldHeight) {
        _settleAtBottom(++_settleRequest);
      }
      return NotificationListener<ScrollUpdateNotification>(
        onNotification: (notification) {
          if (notification.depth == 0 && notification.dragDetails != null) {
            _scrolledByUser = true;
            _followComposer = false;
            _settleRequest++;
          }
          return false;
        },
        child: _buildTimeline(),
      );
    },
  );

  Widget _buildTimeline() => CustomScrollView(
    key: widget.viewportKey,
    controller: widget.controller,
    physics: _ConversationScrollPhysics(composerFocus: widget.composerFocus),
    center: widget.centerKey,
    slivers: [
      if (widget.loadingOlder)
        SliverToBoxAdapter(
          key: widget.loadingKey,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Center(
              child: SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 1.6,
                  color: Theme.of(context).colorScheme.onSurfaceVariant
                      .withValues(alpha: 0.45),
                ),
              ),
            ),
          ),
        ),
      if (widget.olderCount > 0)
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, index) =>
                  widget.itemBuilder(context, widget.olderCount - 1 - index),
              childCount: widget.olderCount,
            ),
          ),
        ),
      SliverPadding(
        key: widget.centerKey,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        sliver: SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, index) =>
                widget.itemBuilder(context, widget.olderCount + index),
            childCount: widget.currentCount,
          ),
        ),
      ),
    ],
  );
}

class _ConversationScrollPhysics extends ScrollPhysics {
  const _ConversationScrollPhysics({required this.composerFocus, super.parent});

  final FocusNode composerFocus;

  @override
  _ConversationScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _ConversationScrollPhysics(
        composerFocus: composerFocus,
        parent: buildParent(ancestor),
      );

  @override
  double adjustPositionForNewDimensions({
    required ScrollMetrics oldPosition,
    required ScrollMetrics newPosition,
    required bool isScrolling,
    required double velocity,
  }) {
    // Keep the latest message above the composer as its available space
    // shrinks. Correct the offset during layout, before the resized frame.
    const bottomTolerance = 24.0;
    if (composerFocus.hasFocus &&
        !isScrolling &&
        newPosition.viewportDimension < oldPosition.viewportDimension &&
        oldPosition.maxScrollExtent - newPosition.pixels <= bottomTolerance &&
        newPosition.maxScrollExtent > newPosition.pixels) {
      return newPosition.maxScrollExtent;
    }
    return super.adjustPositionForNewDimensions(
      oldPosition: oldPosition,
      newPosition: newPosition,
      isScrolling: isScrolling,
      velocity: velocity,
    );
  }
}

class ConversationScrollToBottom extends StatelessWidget {
  const ConversationScrollToBottom({
    super.key,
    required this.buttonKey,
    required this.visible,
    required this.onPressed,
  });

  final Key buttonKey;
  final bool visible;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final surface = RymeshTheme.chatBubble(context);
    return Positioned(
      bottom: 10,
      left: 0,
      right: 0,
      child: Center(
        child: AnimatedScale(
          scale: visible ? 1 : 0.75,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          child: AnimatedOpacity(
            opacity: visible ? 1 : 0,
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            child: IgnorePointer(
              ignoring: !visible,
              child: Material(
                color: surface,
                elevation: 3,
                shadowColor: Colors.black.withValues(alpha: 0.16),
                shape: CircleBorder(
                  side: BorderSide(
                    color: scheme.outlineVariant.withValues(alpha: 0.45),
                    width: 0.8,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: buttonKey,
                  onTap: onPressed,
                  child: SizedBox(
                    width: 36,
                    height: 36,
                    child: Icon(
                      Icons.keyboard_double_arrow_down_rounded,
                      size: 21,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Widget conversationHeaderAction({
  required Key key,
  required String tooltip,
  required IconData icon,
  required VoidCallback onPressed,
}) => Center(
  child: IconButton(
    key: key,
    tooltip: tooltip,
    onPressed: onPressed,
    icon: Icon(icon, size: 19),
    style: IconButton.styleFrom(
      backgroundColor: Colors.transparent,
      padding: EdgeInsets.zero,
      fixedSize: const Size(38, 40),
      minimumSize: const Size(38, 40),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
  ),
);

String? conversationDay(String? ts) {
  final t = DateTime.tryParse(ts ?? '')?.toLocal();
  return t == null ? null : '${t.year}-${t.month}-${t.day}';
}

Widget conversationDateChip(BuildContext c, String ts) {
  final t = DateTime.parse(ts).toLocal();
  final now = DateTime.now();
  final days = DateTime(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime(t.year, t.month, t.day)).inDays;
  final label = days == 0
      ? S.chat(c, '今天')
      : days == 1
      ? S.chat(c, '昨天')
      : '${t.month}-${t.day}';
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0x8a6c7390),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Text(
        label,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );
}
