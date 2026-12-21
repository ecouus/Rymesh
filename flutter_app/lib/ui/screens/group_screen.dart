import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../api/client.dart';
import '../../api/models.dart';
import '../strings.dart';
import '../theme.dart';
import '../widgets/chrome.dart';
import '../widgets/conversation_composer.dart';
import '../widgets/conversation_layout.dart';
import '../widgets/event_tile.dart';
import '../widgets/group_widgets.dart';
import '../widgets/machine_stats.dart';
import 'chat_screen.dart';
import 'files_screen.dart';
import 'group_settings_screen.dart';
import 'terminal_screen.dart';

/// A conversation with a group of agents.
class GroupScreen extends StatefulWidget {
  const GroupScreen({
    super.key,
    required this.api,
    required this.group,
    required this.node,
    this.data,
    this.retry = const Duration(seconds: 2),
  });
  final RymeshApi api;
  final Group group;
  final String node;

  /// Console bootstrap of [node], used to open a member's own conversation.
  final Bootstrap? data;
  final Duration retry;

  @override
  State<GroupScreen> createState() => _GroupScreenState();
}

class _GroupScreenState extends State<GroupScreen>
    with WidgetsBindingObserver, ConversationComposer<GroupScreen> {
  @override
  RymeshApi get composerApi => widget.api;
  @override
  String get composerNode => widget.node;
  @override
  String get composerDirectory => group.cwd;

  late final MachineStatsController _stats = MachineStatsController(
    api: widget.api,
    node: widget.node,
  );

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _stats.setForeground(state == AppLifecycleState.resumed);

  @override
  void showMessage(String message) =>
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));

  late Group group = widget.group;
  final Map<int, GroupEvent> _events = {};
  final _scroll = ScrollController();
  StreamSubscription<GroupEvent>? _sub;
  bool _loading = true;
  bool _sending = false;
  Object? _failure;
  int _lastSeq = 0;
  // Paging: events older than [_centerSeq] sit in the sliver before the
  // center, so prepending an older page never moves what is on screen.
  static const _centerKey = ValueKey('group-center-sliver');
  static const _pageSize = 100;
  int _centerSeq = 0;
  bool _hasMore = false;
  bool _loadingOlder = false;
  bool _showScrollToBottom = false;

  String get id => group.id;

  @override
  void initState() {
    super.initState();
    input.addListener(() => setState(() {}));
    _scroll.addListener(_onScroll);
    _load();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _scroll.dispose();
    _stats.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final page = await widget.api.groupEvents(
        id,
        limit: _pageSize,
        node: widget.node,
      );
      _events.clear();
      _addAll(page.events);
      _centerSeq = page.events.isEmpty ? 0 : page.events.first.seq;
      _hasMore = page.hasMore && page.events.isNotEmpty;
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failure = null;
      });
      _jumpToEnd();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeLoadOlder();
      });
      _listen();
      unawaited(_refreshGroup());
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _failure = error;
        });
      }
    }
  }

  void _listen() {
    _sub?.cancel();
    _sub = widget.api
        .watchGroup(
          id,
          after: _lastSeq,
          node: widget.node,
          retry: widget.retry,
          onGroup: (g) {
            if (mounted) setState(() => group = g);
          },
        )
        .listen((event) {
          if (!mounted) return;
          final nearEnd = _nearEnd();
          setState(() => _addAll([event]));
          if (nearEnd) _jumpToEnd();
        });
  }

  void _addAll(Iterable<GroupEvent> events) {
    for (final e in events) {
      _events[e.seq] = e;
      if (e.seq > _lastSeq) _lastSeq = e.seq;
    }
  }

  void _onScroll() {
    final show = !_nearEnd();
    if (show != _showScrollToBottom) {
      setState(() => _showScrollToBottom = show);
    }
    _maybeLoadOlder();
  }

  void _maybeLoadOlder() {
    if (!_hasMore || _loadingOlder || _loading || !_scroll.hasClients) return;
    if (_scroll.position.pixels <= _scroll.position.minScrollExtent + 320) {
      unawaited(_loadOlder());
    }
  }

  Future<void> _loadOlder() async {
    if (_loadingOlder || !_hasMore || _events.isEmpty) return;
    final oldest = _events.keys.reduce((a, b) => a < b ? a : b);
    setState(() => _loadingOlder = true);
    try {
      final page = await widget.api.groupEvents(
        id,
        before: oldest,
        limit: _pageSize,
        node: widget.node,
      );
      if (!mounted) return;
      final fresh = page.events.where((e) => !_events.containsKey(e.seq));
      setState(() {
        for (final e in fresh) {
          _events[e.seq] = e;
        }
        _hasMore = page.hasMore && fresh.isNotEmpty;
        _loadingOlder = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => _maybeLoadOlder());
    } catch (_) {
      if (mounted) setState(() => _loadingOlder = false);
    }
  }

  bool _nearEnd() =>
      !_scroll.hasClients ||
      _scroll.position.maxScrollExtent - _scroll.position.pixels < 160;

  void _jumpToEnd() => _settleAtEnd(0, -1);

  /// Jump to the bottom after the next layout, then keep doing so while the
  /// scroll extent still changes: lazily built, async-sized cards (markdown)
  /// make the first estimate too short.
  void _settleAtEnd(int round, double lastExtent) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final max = _scroll.position.maxScrollExtent;
      if (_scroll.position.pixels != max) _scroll.jumpTo(max);
      if (round < 8 && max != lastExtent) _settleAtEnd(round + 1, max);
    });
  }

  Future<void> _refreshGroup() async {
    try {
      final fresh = await widget.api.group(id, node: widget.node);
      if (mounted) setState(() => group = fresh);
    } catch (_) {
      // The stream will deliver the next snapshot.
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
      await _refreshGroup();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(fmt(context, 'grpActionFailed', error))),
      );
    }
  }

  Future<void> _send() async {
    final text = composerText;
    if (text.isEmpty || _sending) return;
    final submittedInput = input.value;
    final submittedAttachments = List.of(attachments);
    setState(() => _sending = true);
    try {
      final event = await widget.api.sendGroupMessage(
        id,
        text,
        node: widget.node,
      );
      if (!mounted) return;
      if (input.text == submittedInput.text) input.clear();
      setState(() {
        for (final attachment in submittedAttachments) {
          attachments.remove(attachment);
        }
        if (event != null) _addAll([event]);
      });
      _jumpToEnd();
      unawaited(_refreshGroup());
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(fmt(context, 'grpActionFailed', error))),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _mention(String name) {
    final value = input.value;
    final sel = value.selection;
    final at = sel.isValid ? sel.start : value.text.length;
    final end = sel.isValid ? sel.end : value.text.length;
    final needSpace = at > 0 && !value.text.substring(0, at).endsWith(' ');
    final insert = '${needSpace ? ' ' : ''}@$name ';
    final text = value.text.replaceRange(at, end, insert);
    input.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: at + insert.length),
    );
  }

  Future<void> _openMember(GroupMember member) async {
    if (member.sessionId.isEmpty) return;
    try {
      final detail = await widget.api.sessionDetail(
        member.sessionId,
        node: widget.node,
      );
      final data = widget.data ?? await widget.api.bootstrap(node: widget.node);
      final route = await chatRoute(
        api: widget.api,
        node: widget.node,
        session: detail.session,
        data: data,
      );
      if (mounted) await Navigator.push(context, route);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(fmt(context, 'grpActionFailed', error))),
        );
      }
    }
  }

  Future<void> _openSettings() async {
    final updated = await Navigator.push<Group>(
      context,
      MaterialPageRoute(
        builder: (_) => GroupSettingsScreen(
          api: widget.api,
          group: group,
          node: widget.node,
          data: widget.data,
        ),
      ),
    );
    if (updated != null && mounted) setState(() => group = updated);
  }

  Future<void> _merge() async {
    final branches = List<String>.of(group.pendingBranches);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(S.of(c, 'grpMerge')),
        content: Text(
          '${S.of(c, 'grpMergeConfirm')}\n\n${branches.join('\n')}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(S.of(c, 'cancel')),
          ),
          FilledButton(
            key: const Key('group-merge-confirm'),
            onPressed: () => Navigator.pop(c, true),
            child: Text(S.of(c, 'grpMerge')),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      await _run(
        () => widget.api.groupAction(
          id,
          'merge',
          node: widget.node,
          body: {'branches': branches},
        ),
      );
    }
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        content: Text(S.of(c, 'grpDeleteConfirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(S.of(c, 'cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(S.of(c, 'grpDelete')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.api.deleteGroup(id, node: widget.node);
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(fmt(context, 'grpActionFailed', error))),
        );
      }
    }
  }

  List<GroupEvent> get _visible => _events.values.where((event) {
    if (event.hidden) return false;
    return switch (event.kind) {
      'msg' =>
        event.fromUser || stripRymeshBlocks(event.body).trim().isNotEmpty,
      'system' =>
        event.meta['needs_you'] == true &&
            !const {'done', 'block_error'}.contains(event.meta['code']),
      'deliver' ||
      'phase' ||
      'plan' ||
      'approve' ||
      'assign' ||
      'report' ||
      'review' => false,
      _ => event.body.trim().isNotEmpty,
    };
  }).toList()..sort((a, b) => a.seq.compareTo(b.seq));

  /// Stop only makes sense while something runs or the pipeline is moving.
  bool get _showStop {
    if (group.phase == 'idle') return false;
    if (group.phase == 'execute' || group.phase == 'review') return true;
    return group.members.any(
      (m) =>
          m.state == 'queued' || m.state == 'running' || m.state == 'approval',
    );
  }

  Future<void> _pushAway(WidgetBuilder builder) async {
    _stats.setForeground(false);
    try {
      await Navigator.push<void>(context, MaterialPageRoute(builder: builder));
    } finally {
      if (mounted) _stats.setForeground(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final events = _visible;
    final latestLimit = events
        .where((e) => e.kind == 'system' && e.meta['code'] == 'limit')
        .lastOrNull;
    final status = groupStatus(context, group);
    final host = group.member(group.host);
    return ConversationLayout(
      stats: _stats,
      title: LayoutBuilder(
        builder: (context, constraints) => ConversationTitle(
          onTap: _openSettings,
          leading: MemberAvatarStack(
            key: const Key('group-avatar-stack'),
            group: group,
            max: constraints.maxWidth < 120
                ? 1
                : constraints.maxWidth < 185
                ? 2
                : 4,
            onTap: _openSettings,
          ),
          title: group.title.isEmpty
              ? S.of(context, 'grpSection')
              : group.title,
          subtitle: InkWell(
            key: const Key('group-status'),
            onTap: _showStatusSheet,
            child: Text(
              status.text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                height: 15 / 12,
                color: status.color,
              ),
            ),
          ),
        ),
      ),
      actions: [
        conversationHeaderAction(
          key: const Key('group-stats-button'),
          tooltip: S.chat(context, '状态'),
          icon: Icons.speed,
          onPressed: _stats.toggleExpanded,
        ),
        conversationHeaderAction(
          key: const Key('group-terminal-button'),
          tooltip: S.chat(context, '终端'),
          icon: Icons.terminal,
          onPressed: () => _pushAway(
            (_) => TerminalScreen(
              api: widget.api,
              node: widget.node,
              cwd: group.cwd,
              sessionId: 'group:$id',
            ),
          ),
        ),
        conversationHeaderAction(
          key: const Key('group-files-button'),
          tooltip: S.chat(context, '浏览文件'),
          icon: Icons.folder_open,
          onPressed: () => _pushAway(
            (_) => FilesScreen(
              api: widget.api,
              node: widget.node,
              initialPath: group.cwd,
            ),
          ),
        ),
        _groupMenu(context),
      ],
      body: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: inputFocus.unfocus,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 180),
                      switchInCurve: Curves.easeOut,
                      switchOutCurve: Curves.easeIn,
                      child: _loading
                          ? const Center(
                              key: ValueKey('group-loading'),
                              child: CircularProgressIndicator(),
                            )
                          : _failure != null
                          ? Center(
                              key: const ValueKey('group-failure'),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(S.of(context, 'grpLoadFailed')),
                                  TextButton(
                                    onPressed: () {
                                      setState(() {
                                        _loading = true;
                                        _failure = null;
                                      });
                                      _load();
                                    },
                                    child: Text(S.of(context, 'retry')),
                                  ),
                                ],
                              ),
                            )
                          : events.isEmpty && !_hasMore
                          ? Center(
                              key: const ValueKey('group-empty'),
                              child: Text(
                                S.of(context, 'grpTimelineEmpty'),
                                style: TextStyle(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            )
                          : _timeline(events),
                    ),
                  ),
                ),
                ConversationScrollToBottom(
                  buttonKey: const Key('group-scroll-to-bottom'),
                  visible: _showScrollToBottom,
                  onPressed: _jumpToEnd,
                ),
              ],
            ),
          ),
          ConversationFooter(
            children: [
              buildAttachmentChips(),
              _mentionBar(context, latestLimit),
              buildComposer(
                context,
                fieldKey: const Key('group-composer-field'),
                sendKey: const Key('group-send-button'),
                sendTooltip: S.of(context, 'grpSend'),
                hintText: S.of(context, 'grpComposerHint'),
                modelText: host?.model.isNotEmpty == true
                    ? host!.model
                    : S.chat(context, '默认模型'),
                onChooseModel: _openSettings,
                onSend: _send,
                canSend: !_sending,
                sendOnSubmit: false,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _groupMenu(BuildContext context) => MenuAnchor(
    menuChildren: [
      if (group.phase == 'paused')
        MenuItemButton(
          key: const Key('group-resume'),
          leadingIcon: const Icon(Icons.play_arrow),
          onPressed: () => _run(
            () => widget.api.groupAction(id, 'resume', node: widget.node),
          ),
          child: Text(S.of(context, 'grpResume')),
        )
      else if (_showStop)
        MenuItemButton(
          key: const Key('group-stop'),
          leadingIcon: const Icon(Icons.stop_circle_outlined),
          onPressed: () =>
              _run(() => widget.api.groupAction(id, 'stop', node: widget.node)),
          child: Text(S.of(context, 'grpStop')),
        ),
      MenuItemButton(
        leadingIcon: const Icon(Icons.delete_outline),
        onPressed: _delete,
        child: Text(S.of(context, 'grpDelete')),
      ),
    ],
    builder: (context, controller, _) => HeaderButton(
      key: const Key('group-menu'),
      tooltip: MaterialLocalizations.of(context).moreButtonTooltip,
      fill: RymeshTheme.chatBubble(context),
      icon: const Icon(Icons.more_horiz, size: 19),
      onPressed: () =>
          controller.isOpen ? controller.close() : controller.open(),
    ),
  );

  Widget _timeline(List<GroupEvent> events) {
    final split = events.indexWhere((event) => event.seq >= _centerSeq);
    final olderCount = split < 0 ? events.length : split;
    final dates = <int, String>{};
    String? previousDay;
    for (final event in events.where(
      (event) => event.kind == 'msg' && event.fromUser,
    )) {
      final day = conversationDay(event.ts);
      if (day != null && day != previousDay) dates[event.seq] = event.ts;
      previousDay = day;
    }

    return ConversationTimeline(
      key: const ValueKey('group-timeline-body'),
      viewportKey: const Key('group-timeline'),
      controller: _scroll,
      composerFocus: inputFocus,
      centerKey: _centerKey,
      loadingOlder: _loadingOlder,
      loadingKey: const Key('group-loading-older'),
      olderCount: olderCount,
      currentCount: events.length - olderCount,
      itemBuilder: (context, index) {
        final event = events[index];
        final tile = _eventTile(event);
        final date = dates[event.seq];
        if (date == null) return tile;
        return Column(children: [conversationDateChip(context, date), tile]);
      },
    );
  }

  Future<void> _showStatusSheet() => showModalBottomSheet<void>(
    context: context,
    builder: (c) => _StatusSheet(group: group),
  );

  /// Contextual actions first (merge, continue), then the @member chips.
  Widget _mentionBar(BuildContext context, GroupEvent? latestLimit) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: SizedBox(
        height: 36,
        child: ListView(
          key: const Key('group-action-row'),
          scrollDirection: Axis.horizontal,
          children: [
            if (group.pendingBranches.isNotEmpty &&
                !const {'execute', 'review', 'paused'}.contains(group.phase))
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ActionChip(
                  key: const Key('group-merge'),
                  visualDensity: VisualDensity.compact,
                  avatar: const Icon(Icons.call_merge, size: 16),
                  label: Text(S.of(context, 'grpMerge')),
                  onPressed: _merge,
                ),
              ),
            if (latestLimit != null &&
                latestLimit.meta['can_continue'] == true &&
                group.needsYou &&
                group.phase != 'paused')
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ActionChip(
                  key: const Key('group-continue'),
                  visualDensity: VisualDensity.compact,
                  avatar: const Icon(Icons.play_arrow, size: 16),
                  label: Text(S.of(context, 'grpContinue')),
                  onPressed: () => _run(
                    () => widget.api.groupAction(
                      id,
                      'continue',
                      node: widget.node,
                    ),
                  ),
                ),
              ),
            for (final m in group.members)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ActionChip(
                  key: Key('mention-${m.name}'),
                  tooltip: fmt(context, 'grpMention', m.name),
                  visualDensity: VisualDensity.compact,
                  label: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      RymeshTheme.agentGlyph(context, m.agent, size: 19),
                      const SizedBox(width: 5),
                      Text('@${m.name}'),
                    ],
                  ),
                  onPressed: () => _mention(m.name),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _eventTile(GroupEvent event) {
    if (event.kind == 'msg') {
      return _MessageTile(
        group: group,
        event: event.fromUser
            ? event
            : event.withBody(stripRymeshBlocks(event.body)),
        onOpen: _openMember,
      );
    }
    return _Pill(key: Key('notice-${event.seq}'), text: event.body);
  }
}

class _StatusSheet extends StatelessWidget {
  const _StatusSheet({required this.group});
  final Group group;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final status = groupStatus(context, group);
    Widget row(String k, String v, {Color? color, Key? key}) => Padding(
      key: key,
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Expanded(
            child: Text(k, style: TextStyle(color: colors.onSurfaceVariant)),
          ),
          Text(
            v,
            style: TextStyle(fontWeight: FontWeight.w600, color: color),
          ),
        ],
      ),
    );
    return SafeArea(
      child: Padding(
        key: const Key('group-status-sheet'),
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              S.of(context, 'grpStatusDetails'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            row(
              S.of(context, 'grpStatusPhase'),
              status.text,
              color: status.color,
              key: const Key('status-phase'),
            ),
            if (group.round > 0)
              row(
                S.of(context, 'grpStatusRoundLabel'),
                '${group.round}',
                key: const Key('status-round'),
              ),
            const Divider(),
            Text(
              S.of(context, 'grpStatusMembers'),
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
            for (final m in group.members)
              row(
                m.isHost ? '${m.name} ★' : m.name,
                stateLabel(context, m.state),
                color: stateColor(m.state),
                key: Key('status-member-${m.name}'),
              ),
          ],
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({super.key, required this.text});
  final String text;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(100),
        ),
        child: Text(
          text,
          style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
        ),
      ),
    );
  }
}

class _MessageTile extends StatelessWidget {
  const _MessageTile({
    required this.group,
    required this.event,
    required this.onOpen,
  });
  final Group group;
  final GroupEvent event;
  final void Function(GroupMember) onOpen;

  @override
  Widget build(BuildContext context) {
    final tile = EventTile(
      event: ConversationEvent(
        event.seq,
        event.taskId,
        event.fromUser ? 'user' : 'assistant',
        {'text': event.body},
        event.ts,
      ),
    );
    if (event.fromUser) {
      return KeyedSubtree(key: Key('msg-${event.seq}'), child: tile);
    }
    final member = group.member(event.sender);
    final color = memberColor(group, event.sender);
    return Column(
      key: Key('msg-${event.seq}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: InkWell(
            onTap: member == null ? null : () => onOpen(member),
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (member != null) ...[
                    MemberAvatar(
                      member: member,
                      color: color,
                      size: 16,
                      showState: false,
                    ),
                    const SizedBox(width: 5),
                  ],
                  Flexible(
                    child: Text(
                      event.fromSystem
                          ? S.of(context, 'grpSystem')
                          : event.sender,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: color,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        tile,
      ],
    );
  }
}

/// Drops ```rymesh-* fenced blocks (shown as cards instead); other code
/// blocks and the surrounding prose stay.
String stripRymeshBlocks(String text) {
  if (!text.contains('```rymesh-')) return text;
  final out = <String>[];
  var inBlock = false;
  for (final ln in text.split('\n')) {
    final t = ln.trim();
    if (!inBlock && t.startsWith('```rymesh-')) {
      inBlock = true;
      continue;
    }
    if (inBlock) {
      if (t == '```') inBlock = false;
      continue;
    }
    out.add(ln);
  }
  return out.join('\n').trim();
}
