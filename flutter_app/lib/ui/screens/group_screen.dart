import 'dart:async';

import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/client.dart';
import '../../api/models.dart';
import '../strings.dart';
import '../theme.dart';
import '../widgets/group_widgets.dart';
import 'chat_screen.dart';
import 'group_settings_screen.dart';

/// One group: timeline and composer, with the status line in the app bar.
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

class _GroupScreenState extends State<GroupScreen> {
  late Group group = widget.group;
  final Map<int, GroupEvent> _events = {};
  final _scroll = ScrollController();
  final _composer = TextEditingController();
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

  String get id => group.id;

  @override
  void initState() {
    super.initState();
    _composer.addListener(() => setState(() {}));
    _scroll.addListener(_onScroll);
    _load();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _scroll.dispose();
    _composer.dispose();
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
      _maybeLoadOlder();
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

  void _onScroll() => _maybeLoadOlder();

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
    final text = _composer.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      final event = await widget.api.sendGroupMessage(
        id,
        text,
        node: widget.node,
      );
      _composer.clear();
      if (event != null && mounted) {
        setState(() => _addAll([event]));
      }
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
    final value = _composer.value;
    final sel = value.selection;
    final at = sel.isValid ? sel.start : value.text.length;
    final end = sel.isValid ? sel.end : value.text.length;
    final needSpace = at > 0 && !value.text.substring(0, at).endsWith(' ');
    final insert = '${needSpace ? ' ' : ''}@$name ';
    final text = value.text.replaceRange(at, end, insert);
    _composer.value = TextEditingValue(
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

  Future<void> _approve(GroupEvent plan, {String mode = 'execute'}) => _run(
    () => widget.api.approveGroupPlan(
      id,
      plan.seq,
      mode: mode,
      node: widget.node,
    ),
  );

  Future<void> _editAndApprove(GroupEvent plan) async {
    final controller = TextEditingController(text: plan.body);
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(S.of(c, 'grpEditPlan')),
        content: TextField(
          key: const Key('plan-edit-field'),
          controller: controller,
          maxLines: 12,
          minLines: 5,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: Text(S.of(c, 'cancel')),
          ),
          OutlinedButton(
            key: const Key('plan-edit-adopt'),
            onPressed: () => Navigator.pop(c, 'adopt'),
            child: Text(S.of(c, 'grpAdopt')),
          ),
          FilledButton(
            key: const Key('plan-edit-submit'),
            onPressed: () => Navigator.pop(c, 'execute'),
            child: Text(S.of(c, 'grpApproveEdited')),
          ),
        ],
      ),
    );
    final text = controller.text;
    if (choice == null || text.trim().isEmpty) return;
    await _run(
      () => widget.api.approveGroupPlan(
        id,
        plan.seq,
        editedText: text,
        mode: choice,
        node: widget.node,
      ),
    );
  }

  Future<void> _reject() async {
    final controller = TextEditingController();
    final note = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(S.of(c, 'grpReject')),
        content: TextField(
          key: const Key('plan-reject-field'),
          controller: controller,
          maxLines: 4,
          minLines: 2,
          decoration: InputDecoration(hintText: S.of(c, 'grpRejectNote')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: Text(S.of(c, 'cancel')),
          ),
          FilledButton(
            key: const Key('plan-reject-submit'),
            onPressed: () => Navigator.pop(c, controller.text),
            child: Text(S.of(c, 'grpRejectConfirm')),
          ),
        ],
      ),
    );
    if (note == null) return;
    await _run(
      () => widget.api.rejectGroupPlan(id, note.trim(), node: widget.node),
    );
  }

  Future<void> _merge() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        content: Text(S.of(c, 'grpMergeConfirm')),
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
    if (ok == true) {
      await _run(() => widget.api.groupAction(id, 'merge', node: widget.node));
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

  List<GroupEvent> get _visible =>
      (_events.values.where((e) => !e.hidden).toList()
        ..sort((a, b) => a.seq.compareTo(b.seq)));

  /// How the user approved plan [seq]: `adopt`, `execute`, or null.
  String? _approvalMode(int seq) {
    for (final e in _events.values) {
      if (e.kind == 'approve' &&
          e.meta['approved'] == true &&
          (e.meta['plan_seq'] as num?)?.toInt() == seq) {
        return e.meta['mode']?.toString() == 'adopt' ? 'adopt' : 'execute';
      }
    }
    return null;
  }

  /// Whether plan [seq] was set aside (a message arrived while it waited) and
  /// not adopted since.
  bool _dismissed(int seq) {
    var out = false;
    for (final e in _events.values) {
      if (e.kind != 'approve' || (e.meta['plan_seq'] as num?)?.toInt() != seq) {
        continue;
      }
      if (e.meta['mode'] == 'dismissed') out = true;
      if (e.meta['mode'] == 'adopt' && e.meta['approved'] == true) out = false;
    }
    return out;
  }

  /// Stop only makes sense while something runs or the pipeline is moving.
  bool get _showStop {
    if (group.phase == 'idle') return false;
    if (group.phase == 'execute' || group.phase == 'review') return true;
    return group.members.any(
      (m) =>
          m.state == 'queued' || m.state == 'running' || m.state == 'approval',
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final events = _visible;
    final latestPlan = events.where((e) => e.kind == 'plan').lastOrNull;
    final latestLimit = events
        .where((e) => e.kind == 'system' && e.meta['code'] == 'limit')
        .lastOrNull;
    final paused = group.phase == 'paused';
    final status = groupStatus(context, group);
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          children: [
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    group.title.isEmpty
                        ? S.of(context, 'grpSection')
                        : group.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  InkWell(
                    key: const Key('group-status'),
                    onTap: _showStatusSheet,
                    child: Text(
                      status.text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: status.color,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            MemberAvatarStack(
              key: const Key('group-avatar-stack'),
              group: group,
              onTap: _openSettings,
            ),
          ],
        ),
        actions: [
          if (paused)
            TextButton.icon(
              key: const Key('group-resume'),
              onPressed: () => _run(
                () => widget.api.groupAction(id, 'resume', node: widget.node),
              ),
              icon: const Icon(Icons.play_arrow, size: 18),
              label: Text(S.of(context, 'grpResume')),
            )
          else if (_showStop)
            TextButton.icon(
              key: const Key('group-stop'),
              onPressed: () => _run(
                () => widget.api.groupAction(id, 'stop', node: widget.node),
              ),
              icon: const Icon(Icons.stop_circle_outlined, size: 18),
              label: Text(S.of(context, 'grpStop')),
            ),
          PopupMenuButton<String>(
            key: const Key('group-menu'),
            onSelected: (v) {
              if (v == 'delete') _delete();
            },
            itemBuilder: (c) => [
              PopupMenuItem(value: 'delete', child: Text(S.of(c, 'grpDelete'))),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _failure != null
                ? Center(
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
                : events.isEmpty
                ? Center(
                    child: Text(
                      S.of(context, 'grpTimelineEmpty'),
                      style: TextStyle(color: colors.onSurfaceVariant),
                    ),
                  )
                : _timeline(context, events, latestPlan, latestLimit),
          ),
          _composerArea(context, latestLimit),
        ],
      ),
    );
  }

  Widget _timeline(
    BuildContext context,
    List<GroupEvent> events,
    GroupEvent? latestPlan,
    GroupEvent? latestLimit,
  ) {
    final older = events.where((e) => e.seq < _centerSeq).toList();
    final current = events.where((e) => e.seq >= _centerSeq).toList();
    Widget tile(BuildContext c, GroupEvent e) => _eventTile(
      c,
      e,
      isLatestPlan: e.seq == latestPlan?.seq,
      isLatestLimit: e.seq == latestLimit?.seq,
    );
    const pad = EdgeInsets.symmetric(horizontal: 12);
    return CustomScrollView(
      key: const Key('group-timeline'),
      controller: _scroll,
      center: _centerKey,
      slivers: [
        if (_loadingOlder)
          const SliverToBoxAdapter(
            key: Key('group-loading-older'),
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Center(
                child: SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 1.6),
                ),
              ),
            ),
          ),
        if (older.isNotEmpty)
          SliverPadding(
            padding: pad,
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate(
                (c, i) => tile(c, older[older.length - 1 - i]),
                childCount: older.length,
              ),
            ),
          ),
        SliverPadding(
          key: _centerKey,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (c, i) => tile(c, current[i]),
              childCount: current.length,
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _showStatusSheet() => showModalBottomSheet<void>(
    context: context,
    builder: (c) => _StatusSheet(group: group),
  );

  /// Contextual actions first (merge, continue), then the @member chips.
  Widget _composerArea(BuildContext context, GroupEvent? latestLimit) {
    final colors = Theme.of(context).colorScheme;
    final canSend = _composer.text.trim().isNotEmpty && !_sending;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 36,
              child: ListView(
                key: const Key('group-action-row'),
                scrollDirection: Axis.horizontal,
                children: [
                  if (group.pendingBranches.isNotEmpty &&
                      !const {
                        'execute',
                        'review',
                        'paused',
                      }.contains(group.phase))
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
                        avatar: CircleAvatar(
                          radius: 5,
                          backgroundColor: memberColor(group, m.name),
                        ),
                        label: Text('@${m.name}'),
                        onPressed: () => _mention(m.name),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('group-composer-field'),
                    controller: _composer,
                    minLines: 1,
                    maxLines: 5,
                    textInputAction: TextInputAction.newline,
                    decoration: InputDecoration(
                      hintText: S.of(context, 'grpComposerHint'),
                      filled: true,
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(
                          RymeshTheme.composerRadius,
                        ),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  key: const Key('group-send-button'),
                  tooltip: S.of(context, 'grpSend'),
                  onPressed: canSend ? _send : null,
                  style: IconButton.styleFrom(
                    backgroundColor: canSend
                        ? RymeshTheme.userSolid(context)
                        : colors.surfaceContainerHighest,
                  ),
                  icon: const Icon(Icons.arrow_upward),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _deliverText(BuildContext c, GroupEvent e) {
    final purpose = e.meta['purpose']?.toString() ?? '';
    final base = '${e.sender} → ${e.target}';
    if (purpose.isEmpty || purpose == 'chat') {
      return '$base · ${e.hop}/${group.settings.maxHops}';
    }
    const known = {
      'plan': 'grpPurposePlan',
      'dispatch': 'grpPurposeDispatch',
      'assign': 'grpPurposeDispatch',
      'review': 'grpPurposeReview',
      'merge': 'grpPurposeMerge',
      'rework': 'grpPurposeRework',
    };
    final key = known[purpose];
    return key == null ? base : '$base · ${S.of(c, key)}';
  }

  Widget _eventTile(
    BuildContext c,
    GroupEvent e, {
    required bool isLatestPlan,
    required bool isLatestLimit,
  }) {
    switch (e.kind) {
      case 'msg':
        final shown = stripRymeshBlocks(e.body);
        if (shown.trim().isEmpty && e.body.trim().isNotEmpty) {
          return const SizedBox.shrink();
        }
        return _MessageTile(
          group: group,
          event: shown == e.body ? e : e.withBody(shown),
          onOpen: _openMember,
        );
      case 'deliver':
        return _Pill(key: Key('deliver-${e.seq}'), text: _deliverText(c, e));
      case 'phase':
        final from = e.meta['from']?.toString() ?? '';
        final to = e.meta['to']?.toString() ?? '';
        return _Pill(
          key: Key('phase-${e.seq}'),
          text: from.isEmpty
              ? phaseLabel(c, to)
              : '${phaseLabel(c, from)} → ${phaseLabel(c, to)}',
          strong: true,
        );
      case 'plan':
        final awaiting = group.phase == 'awaiting_approval' && isLatestPlan;
        final mode = _approvalMode(e.seq);
        final dismissed = !awaiting && mode == null && _dismissed(e.seq);
        final canAdoptLater =
            dismissed && (group.phase == 'idle' || group.phase == 'discuss');
        return _Card(
          key: Key('plan-card-${e.seq}'),
          icon: Icons.assignment_outlined,
          title: e.meta['title']?.toString().isNotEmpty == true
              ? '${S.of(c, 'grpPlanCard')} · ${e.meta['title']}'
              : S.of(c, 'grpPlanCard'),
          accent: Theme.of(c).colorScheme.primary,
          badge: dismissed
              ? S.of(c, 'grpDismissed')
              : mode == 'adopt'
              ? S.of(c, 'grpAdopted')
              : (mode != null || (e.seq == group.approvedPlanSeq && e.seq > 0))
              ? S.of(c, 'grpApproved')
              : null,
          body: cleanPlanBody(e.body),
          actions: canAdoptLater
              ? [
                  OutlinedButton(
                    key: const Key('plan-adopt'),
                    onPressed: () => _approve(e, mode: 'adopt'),
                    child: Text(S.of(c, 'grpAdopt')),
                  ),
                ]
              : awaiting
              ? [
                  OutlinedButton(
                    key: const Key('plan-adopt'),
                    onPressed: () => _approve(e, mode: 'adopt'),
                    child: Text(S.of(c, 'grpAdopt')),
                  ),
                  FilledButton(
                    key: const Key('plan-approve'),
                    onPressed: () => _approve(e),
                    child: Text(S.of(c, 'grpApprove')),
                  ),
                  OutlinedButton(
                    key: const Key('plan-edit'),
                    onPressed: () => _editAndApprove(e),
                    child: Text(S.of(c, 'grpEditApprove')),
                  ),
                  TextButton(
                    key: const Key('plan-reject'),
                    onPressed: _reject,
                    child: Text(S.of(c, 'grpReject')),
                  ),
                ]
              : const [],
        );
      case 'approve':
        return _Pill(
          key: Key('approve-${e.seq}'),
          text: e.meta['mode'] == 'dismissed'
              ? S.of(c, 'grpDismissed')
              : e.meta['mode'] == 'adopt'
              ? S.of(c, 'grpAdopted')
              : S.of(c, 'grpApproved'),
          strong: true,
        );
      case 'assign':
        final name = e.meta['name']?.toString() ?? '';
        final path = e.meta['worktree_path']?.toString() ?? '';
        final branch = e.meta['branch']?.toString() ?? '';
        return _Card(
          key: Key('assign-card-${e.seq}'),
          icon: Icons.account_tree_outlined,
          title: fmt(c, 'grpAssign', e.target.isEmpty ? name : e.target),
          accent: memberColor(group, e.target),
          body: e.body,
          footnotes: [
            if (path.isNotEmpty) fmt(c, 'grpWorktree', path),
            if (branch.isNotEmpty) fmt(c, 'grpBranch', branch),
          ],
        );
      case 'report':
        final stat = e.meta['diff_stat']?.toString() ?? '';
        return _Card(
          key: Key('report-card-${e.seq}'),
          icon: Icons.fact_check_outlined,
          title: fmt(c, 'grpReport', e.sender),
          accent: memberColor(group, e.sender),
          body: e.body,
          mono: stat,
        );
      case 'review':
        final pass = e.meta['verdict'] == 'pass';
        final to = e.meta['to']?.toString() ?? '';
        final note = e.meta['note']?.toString() ?? '';
        return _Card(
          key: Key('review-card-${e.seq}'),
          icon: pass ? Icons.check_circle_outline : Icons.replay,
          title: pass
              ? S.of(c, 'grpReviewPass')
              : fmt(c, 'grpReviewRework', to),
          accent: pass ? RymeshTheme.success : RymeshTheme.warning,
          body: note.isNotEmpty ? note : e.body,
        );
      case 'system':
        if (e.meta['code'] == 'round_started') {
          return _RoundDivider(
            key: Key('round-divider-${e.seq}'),
            round: (e.meta['round'] as num?)?.toInt() ?? e.round,
            title: e.meta['title']?.toString() ?? e.body,
          );
        }
        final limit = e.meta['code'] == 'limit';
        return _Card(
          key: Key('system-card-${e.seq}'),
          icon: limit ? Icons.speed : Icons.info_outline,
          title: limit ? S.of(c, 'grpLimit') : S.of(c, 'grpSystem'),
          accent: e.meta['needs_you'] == true
              ? RymeshTheme.warning
              : Theme.of(c).colorScheme.onSurfaceVariant,
          body: e.body,
        );
      default:
        // Unknown kinds from a newer console: show the text, never crash.
        return e.body.isEmpty
            ? const SizedBox.shrink()
            : _Pill(key: Key('unknown-${e.seq}'), text: e.body);
    }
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

class _RoundDivider extends StatelessWidget {
  const _RoundDivider({super.key, required this.round, required this.title});
  final int round;
  final String title;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final label = fmt(context, 'grpRoundDivider', round);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          Expanded(child: Divider(color: colors.outlineVariant)),
          Flexible(
            flex: 4,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Text(
                title.isEmpty ? label : '$label · $title',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
          ),
          Expanded(child: Divider(color: colors.outlineVariant)),
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({super.key, required this.text, this.strong = false});
  final String text;
  final bool strong;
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
          style: TextStyle(
            fontSize: 12,
            fontWeight: strong ? FontWeight.w600 : FontWeight.w400,
            color: colors.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({
    super.key,
    required this.icon,
    required this.title,
    required this.accent,
    this.body = '',
    this.badge,
    this.mono = '',
    this.footnotes = const [],
    this.actions = const [],
  });
  final IconData icon;
  final String title, body, mono;
  final String? badge;
  final Color accent;
  final List<String> footnotes;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: RymeshTheme.chatBubble(context),
        borderRadius: BorderRadius.circular(RymeshTheme.cardRadius),
        border: Border.all(color: accent.withValues(alpha: 0.55)),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: accent,
                    fontSize: 14,
                  ),
                ),
              ),
              if (badge != null)
                Text(
                  badge!,
                  style: const TextStyle(
                    color: RymeshTheme.success,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
          if (body.isNotEmpty) ...[const SizedBox(height: 6), _Markdown(body)],
          if (mono.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              mono,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
          for (final note in footnotes)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                note,
                style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
              ),
            ),
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 4, children: actions),
          ],
        ],
      ),
    );
  }
}

/// Agents often repeat the title and a "Steps:" label inside the plan block;
/// the card header already shows the title, so drop those leading lines.
String cleanPlanBody(String body) {
  final lines = body.split('\n');
  var i = 0;
  while (i < lines.length && lines[i].trim().isEmpty) {
    i++;
  }
  if (i >= lines.length ||
      !RegExp(
        r'^(标题|title)\s*[:：]',
        caseSensitive: false,
      ).hasMatch(lines[i].trim())) {
    return body;
  }
  i++;
  var j = i;
  while (j < lines.length && lines[j].trim().isEmpty) {
    j++;
  }
  if (j < lines.length &&
      RegExp(
        r'^(步骤|steps)\s*[:：]\s*$',
        caseSensitive: false,
      ).hasMatch(lines[j].trim())) {
    i = j + 1;
  }
  return lines.skip(i).join('\n').trimLeft();
}

class _Markdown extends StatelessWidget {
  const _Markdown(this.data);
  final String data;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MarkdownBody(
      key: ValueKey(Theme.of(context).brightness),
      data: data,
      styleSheet: MarkdownStyleSheet(
        p: TextStyle(fontSize: 15, height: 1.5, color: scheme.onSurface),
        pPadding: const EdgeInsets.only(bottom: 6),
        blockSpacing: 6,
        strong: TextStyle(fontWeight: FontWeight.w700, color: scheme.onSurface),
        code: TextStyle(
          fontFamily: 'monospace',
          fontSize: 14,
          color: scheme.onSurfaceVariant,
          backgroundColor: Colors.transparent,
        ),
        codeblockPadding: const EdgeInsets.all(12),
        codeblockDecoration: BoxDecoration(
          color: scheme.surfaceContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        listBullet: TextStyle(
          fontSize: 15,
          height: 1.5,
          color: scheme.onSurface,
        ),
        blockquote: TextStyle(color: scheme.onSurfaceVariant),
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
    final colors = Theme.of(context).colorScheme;
    if (event.fromUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          key: Key('msg-${event.seq}'),
          margin: const EdgeInsets.symmetric(vertical: 5),
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * 0.78,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: RymeshTheme.userSolid(context),
            borderRadius: BorderRadius.circular(RymeshTheme.bubbleRadius),
          ),
          child: Text(
            event.body,
            style: const TextStyle(color: Colors.white, fontSize: 15.5),
          ),
        ),
      );
    }
    final member = group.member(event.sender);
    final color = memberColor(group, event.sender);
    return Padding(
      key: Key('msg-${event.seq}'),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (member != null)
            GestureDetector(
              onTap: () => onOpen(member),
              child: MemberAvatar(
                member: member,
                color: color,
                size: 32,
                showState: false,
              ),
            )
          else
            const SizedBox(width: 38),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  event.fromSystem ? S.of(context, 'grpSystem') : event.sender,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: color,
                  ),
                ),
                const SizedBox(height: 2),
                DefaultTextStyle.merge(
                  style: TextStyle(color: colors.onSurface),
                  child: _Markdown(event.body),
                ),
              ],
            ),
          ),
        ],
      ),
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
