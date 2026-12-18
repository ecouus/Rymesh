import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dart:async';

import '../../api/models.dart';
import '../../state/app_state.dart';
import '../strings.dart';
import '../theme.dart';
import '../widgets/home_hero.dart';
import 'chat_screen.dart';
import 'files_screen.dart';
import 'terminal_screen.dart';
import 'settings_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.state});
  final AppState state;
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  Bootstrap? bootstrap;
  List<Node> nodes = [];
  String? current;
  Object? failure;
  bool loading = true;
  bool discovered = false;
  bool searching = false;
  String query = '';
  int loadVersion = 0;
  List<Json> pendingApprovals = [];
  Timer? approvalTimer;

  @override
  void initState() {
    super.initState();
    load();
    approvalTimer = Timer.periodic(
      const Duration(seconds: 6),
      (_) => refreshApprovals(),
    );
  }

  Future<void> refreshApprovals() async {
    if (current == null) return;
    final all = <Json>[];
    try {
      all.addAll(await widget.state.api!.permissions(node: current!));
      for (final node in nodes.where(
        (item) => item.online && item.id != current,
      )) {
        try {
          all.addAll(
            (await widget.state.api!.permissions(node: node.id))
                .map((permission) => {...permission, '_node': node.id}),
          );
        } catch (_) {
          // Keep the reachable nodes represented during a temporary outage.
        }
      }
      if (mounted) setState(() => pendingApprovals = all);
    } catch (_) {
      // Leave the previous count visible while the console is unreachable.
    }
  }

  Future<void> refreshDevices() async {
    final version = loadVersion;
    try {
      final listing = await widget.state.api!.nodes();
      if (!mounted || version != loadVersion) return;
      setState(() => nodes = listing.nodes);
      if (!loading && listing.resolve(current ?? '') != current) await load();
    } catch (_) {
      // Keep the last device list available while the hub is unreachable.
    }
  }

  Future<void> openSettings() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => SettingsScreen(state: widget.state)),
    );
    if (mounted) await refreshDevices();
  }

  Future<void> load([String? requested]) async {
    final version = ++loadVersion;
    final api = widget.state.api!;
    setState(() {
      loading = true;
      failure = null;
      bootstrap = null;
    });
    try {
      final listing = await api.nodes();
      if (!mounted || version != loadVersion) return;
      final preferred = requested ?? current ?? widget.state.node;
      final remembered = listing.current;
      final useRemembered =
          !discovered &&
          requested == null &&
          listing.nodes.any((n) => n.id == remembered);
      final id = listing.resolve(useRemembered ? remembered : preferred);
      discovered = true;
      setState(() {
        nodes = listing.nodes;
        current = id;
      });
      if (id == null) return;
      widget.state.node = id;
      final prefs = await SharedPreferences.getInstance();
      if (!mounted || version != loadVersion) return;
      await prefs.setString('node', id);
      if (!mounted || version != loadVersion) return;
      if (requested != null || id != 'local' || id != preferred) {
        await api.useNode(id);
      }
      if (id != 'local') {
        try {
          final cached = await api.snapshot(id);
          if (!mounted || version != loadVersion) return;
          if (cached != null) {
            setState(() => bootstrap = Bootstrap.fromJson(cached));
          }
        } catch (_) {
          // A missing cache does not prevent loading the live device.
        }
      }
      final result = await api.bootstrap(node: id);
      if (mounted && version == loadVersion) {
        setState(() {
          bootstrap = result;
        });
        await refreshApprovals();
      }
    } catch (e) {
      if (mounted && version == loadVersion) setState(() => failure = e);
    } finally {
      if (mounted && version == loadVersion) setState(() => loading = false);
    }
  }

  /// Offers the agents available on this device; each opens an empty draft.
  Future<void> create(Bootstrap b) async {
    final node = current!;
    final agents = b.agents.where((a) => a.available).toList();
    final picked = await showModalBottomSheet<Agent>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final a in agents)
              ListTile(
                key: ValueKey('agent-pick-${a.name}'),
                leading: RymeshTheme.agentGlyph(sheet, a.name, size: 36),
                title: Text(a.label),
                onTap: () => Navigator.pop(sheet, a),
              ),
          ],
        ),
      ),
    );
    if (picked != null && mounted) openDraft(picked.name, node, b);
  }

  Future<void> refreshBootstrap(String node) async {
    try {
      final fresh = await widget.state.api!.bootstrap(node: node);
      if (mounted && current == node) setState(() => bootstrap = fresh);
    } catch (_) {
      // Keep the list we already have if the refresh fails.
    }
  }

  Future<void> openDraft(String agent, String node, Bootstrap data) async {
    final route = await draftRoute(
      api: widget.state.api!,
      node: node,
      agent: agent,
      data: data,
    );
    if (mounted) await Navigator.push(context, route);
    await refreshBootstrap(node);
  }

  Future<void> openChat(Session session, String node, Bootstrap data) async {
    final route = await chatRoute(
      api: widget.state.api!,
      node: node,
      session: session,
      data: data,
    );
    if (mounted) await Navigator.push(context, route);
    await refreshBootstrap(node);
  }

  Future<void> openApproval(Json approval) async {
    final node = approval['_node']?.toString() ?? current;
    final id = approval['session_id']?.toString();
    if (node == null || id == null || id.isEmpty) return;
    try {
      final detail = await widget.state.api!.sessionDetail(id, node: node);
      final data = await widget.state.api!.bootstrap(node: node);
      if (mounted) openChat(detail.session, node, data);
    } catch (error) {
      if (mounted) showFailure(error);
    }
  }

  void showFailure(Object error) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('$error')));
  }

  @override
  void dispose() {
    approvalTimer?.cancel();
    super.dispose();
  }

  List<Widget> _roster(BuildContext c, Bootstrap b) {
    final q = query.toLowerCase();
    final agents = b.agents.where((a) => a.available).toList();
    final sessions = [...b.sessions]
      ..sort((x, y) => y.updatedAt.compareTo(x.updatedAt));
    final viewport = MediaQuery.of(c);
    final showHero =
        viewport.viewInsets.bottom == 0 && viewport.size.height > 560;
    return [
      if (searching)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: TextField(
            key: const Key('home-search-field'),
            autofocus: true,
            onChanged: (v) => setState(() => query = v),
            decoration: InputDecoration(
              hintText: S.chat(c, '搜索'),
              prefixIcon: const Icon(Icons.search),
            ),
          ),
        ),
      if (showHero && !searching)
        const SizedBox(height: 220, child: HomeHero()),
      for (final a in agents.where(
        (a) => q.isEmpty || '${a.label} ${a.name}'.toLowerCase().contains(q),
      ))
        _AgentRow(
          agent: a,
          latest: sessions.where((x) => x.agent == a.name).firstOrNull,
          onTap: loading ? null : () => openDraft(a.name, current!, b),
        ),
      if (q.isNotEmpty)
        for (final x in sessions.where(
          (x) => '${x.title} ${x.cwd}'.toLowerCase().contains(q),
        ))
          _SessionRow(
            session: x,
            onTap: loading ? null : () => openChat(x, current!, b),
          ),
    ];
  }

  @override
  Widget build(BuildContext c) {
    final b = bootstrap;
    final canCreate =
        !loading && failure == null && b != null && b.agents.isNotEmpty;
    final selected = nodes.where((n) => n.id == current).firstOrNull;
    final viewport = MediaQuery.of(c);
    final showHero =
        viewport.viewInsets.bottom == 0 && viewport.size.height > 560;
    return Scaffold(
      appBar: AppBar(
        centerTitle: false,
        leadingWidth: 56,
        leading: IconButton(
          key: const Key('home-settings-button'),
          tooltip: S.of(context, 'settings'),
          icon: Badge(
            isLabelVisible: false,
            child: const Icon(Icons.person_outline, size: 26),
          ),
          onPressed: openSettings,
        ),
        title: MenuAnchor(
          onOpen: refreshDevices,
          menuChildren: [
            if (nodes.isEmpty)
              MenuItemButton(child: Text(S.of(c, 'noDevices'))),
            for (final n in nodes)
              MenuItemButton(
                onPressed: () => load(n.id),
                leadingIcon: Icon(
                  n.id == current ? Icons.check : Icons.circle,
                  size: 14,
                  color: n.online ? Colors.green : Colors.grey,
                ),
                child: Text(
                  n.online || n.raw['checking'] == true
                      ? (n.id == 'local' ? S.of(c, 'thisConsole') : n.name)
                      : '${n.name} · ${S.of(c, 'offline')}',
                ),
              ),
            MenuItemButton(
              onPressed: openSettings,
              child: Text(S.of(c, 'manageDevices')),
            ),
            if (current != null && b != null) ...[
              MenuItemButton(
                key: const Key('home-terminal-button'),
                leadingIcon: const Icon(Icons.terminal, size: 18),
                onPressed: () => Navigator.push(
                  c,
                  MaterialPageRoute<void>(
                    builder: (_) => TerminalScreen(
                      api: widget.state.api!,
                      node: current!,
                      cwd: b.config['default_cwd']?.toString() ?? '',
                      sessionId: 'server',
                    ),
                  ),
                ),
                child: Text(S.chat(c, '终端')),
              ),
              MenuItemButton(
                key: const Key('home-files-button'),
                leadingIcon: const Icon(Icons.folder_open, size: 18),
                onPressed: () => Navigator.push(
                  c,
                  MaterialPageRoute<void>(
                    builder: (_) => FilesScreen(
                      api: widget.state.api!,
                      node: current!,
                      initialPath: b.config['default_cwd']?.toString() ?? '',
                    ),
                  ),
                ),
                child: Text(S.chat(c, '浏览文件')),
              ),
            ],
          ],
          builder: (context, controller, child) => Align(
            alignment: Alignment.centerLeft,
            child: Material(
              color: Theme.of(c).colorScheme.primary,
              shape: const StadiumBorder(),
              child: InkWell(
                key: const Key('device-switcher'),
                customBorder: const StadiumBorder(),
                onTap: () =>
                    controller.isOpen ? controller.close() : controller.open(),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 9, 10, 9),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          selected == null || selected.id == 'local'
                              ? S.of(c, 'thisConsole')
                              : selected.name,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Theme.of(c).colorScheme.onPrimary,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.expand_more,
                        size: 18,
                        color: Theme.of(c).colorScheme.onPrimary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        actions: [
          if (pendingApprovals.isNotEmpty)
            IconButton(
              key: const Key('pending-approvals'),
              tooltip: S.chat(c, '待处理审批'),
              onPressed: () => showModalBottomSheet<void>(
                context: c,
                builder: (context) => SafeArea(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final approval in pendingApprovals)
                        ListTile(
                          leading: const Icon(Icons.pending_actions),
                          title: Text(
                            approval['session_title']?.toString() ??
                                S.chat(context, '需要审批'),
                          ),
                          subtitle: Text(
                            approval['_node']?.toString() ?? current ?? '',
                          ),
                          onTap: () {
                            Navigator.pop(context);
                            openApproval(approval);
                          },
                        ),
                    ],
                  ),
                ),
              ),
              icon: Badge(
                label: Text('${pendingApprovals.length}'),
                child: const Icon(Icons.notifications_outlined),
              ),
            ),
          IconButton(
            key: const Key('home-search-button'),
            tooltip: S.chat(c, '搜索'),
            icon: Icon(searching ? Icons.close : Icons.search, size: 26),
            onPressed: () => setState(() {
              searching = !searching;
              if (!searching) query = '';
            }),
          ),
          const SizedBox(width: 8),
        ],
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      floatingActionButton: Tooltip(
        message: S.of(c, 'new'),
        child: OutlinedButton(
          onPressed: canCreate ? () => create(b) : null,
          style: OutlinedButton.styleFrom(
            shape: const CircleBorder(),
            fixedSize: const Size(56, 56),
            minimumSize: const Size(56, 56),
            padding: EdgeInsets.zero,
            elevation: 3,
            shadowColor: const Color(0x66111113),
            backgroundColor: Theme.of(c).colorScheme.primary,
            foregroundColor: Theme.of(c).colorScheme.onPrimary,
            disabledBackgroundColor: Theme.of(c).colorScheme.primary
                .withValues(alpha: .35),
            side: BorderSide.none,
          ),
          child: const Icon(Icons.add, size: 28),
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child:
                failure != null ||
                    b == null ||
                    (b.sessions.isEmpty && !b.agents.any((a) => a.available))
                ? Column(
                    children: [
                      Expanded(
                        child: showHero
                            ? const HomeHero()
                            : const SizedBox.shrink(),
                      ),
                      Text(
                        S.of(
                          c,
                          loading
                              ? 'connecting'
                              : failure != null
                              ? 'error'
                              : current == null
                              ? 'noDevices'
                              : 'empty',
                        ),
                        style: Theme.of(c).textTheme.titleMedium?.copyWith(
                          color: Theme.of(c).colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (failure != null) ...[
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24),
                          child: Text('$failure', textAlign: TextAlign.center),
                        ),
                        TextButton(
                          onPressed: load,
                          child: Text(S.of(c, 'retry')),
                        ),
                      ],
                      const SizedBox(height: 96),
                    ],
                  )
                : ListView(
                    padding: const EdgeInsets.only(bottom: 96),
                    children: _roster(c, b),
                  ),
          ),
        ],
      ),
    );
  }
}

String _relative(BuildContext c, String iso) {
  final t = DateTime.tryParse(iso)?.toLocal();
  if (t == null) return '';
  final now = DateTime.now();
  final diff = now.difference(t);
  if (diff.inMinutes < 1) return S.chat(c, '刚刚');
  if (diff.inMinutes < 60) return S.chat(c, '%d 分钟前', diff.inMinutes);
  final days = DateTime(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime(t.year, t.month, t.day)).inDays;
  if (days == 0) return S.chat(c, '%d 小时前', diff.inHours);
  if (days == 1) return S.chat(c, '昨天');
  String two(int v) => v.toString().padLeft(2, '0');
  return t.year == now.year
      ? '${two(t.month)}-${two(t.day)}'
      : '${t.year}-${two(t.month)}-${two(t.day)}';
}

String _basename(String path) {
  final parts = path.split('/').where((part) => part.isNotEmpty);
  return parts.isEmpty ? path : parts.last;
}

/// One agent row: avatar, name, latest conversation title (or a prompt to start one) and its time.
class _AgentRow extends StatelessWidget {
  const _AgentRow({
    required this.agent,
    required this.latest,
    required this.onTap,
  });
  final Agent agent;
  final Session? latest;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext c) {
    final colors = Theme.of(c).colorScheme;
    final last = latest;
    return InkWell(
      key: ValueKey('agent-row-${agent.name}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            RymeshTheme.agentGlyph(c, agent.name, size: 40),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          agent.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(c).textTheme.titleMedium
                              ?.copyWith(fontSize: 15, height: 20 / 15),
                        ),
                      ),
                      if (last != null)
                        Text(
                          relativeTime(c, last.updatedAt),
                          style: Theme.of(c).textTheme.bodySmall
                              ?.copyWith(color: colors.onSurfaceVariant),
                        ),
                    ],
                  ),
                  const SizedBox(height: 1),
                  Text(
                    last == null
                        ? S.chat(c, '开始新对话')
                        : (last.title.isEmpty ? S.of(c, 'new') : last.title),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(c).textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontSize: 13,
                      height: 18 / 13,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One roster row: 52px agent avatar, bold title, one-line subtitle, time at the right.
class _SessionRow extends StatelessWidget {
  const _SessionRow({required this.session, required this.onTap});
  final Session session;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext c) {
    final colors = Theme.of(c).colorScheme;
    final x = session;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            RymeshTheme.agentGlyph(c, x.agent, size: 40),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Expanded(
                        child: Text(
                          x.title.isEmpty ? S.of(c, 'new') : x.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(c).textTheme.titleMedium
                              ?.copyWith(fontSize: 15, height: 20 / 15),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _relative(c, x.updatedAt),
                        style: Theme.of(c).textTheme.bodySmall
                            ?.copyWith(color: colors.onSurfaceVariant),
                      ),
                    ],
                  ),
                  const SizedBox(height: 1),
                  Text(
                    _basename(x.cwd),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(c).textTheme.bodyMedium
                        ?.copyWith(color: colors.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
