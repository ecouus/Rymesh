import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dart:async';
import 'dart:ui';

import '../../api/models.dart';
import '../../state/app_state.dart';
import '../strings.dart';
import '../theme.dart';
import '../widgets/group_widgets.dart';
import '../widgets/home_hero.dart';
import '../widgets/link_indicator.dart';
import '../widgets/liquid_glass_nav.dart';
import '../widgets/motion.dart';
import 'chat_screen.dart';
import 'files_screen.dart';
import 'group_create_screen.dart';
import 'group_screen.dart';
import 'office_screen.dart';
import 'terminal_screen.dart';
import 'settings_screen.dart';

/// How often the home screen refreshes its group list.
const kGroupRefresh = Duration(seconds: 6);

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.state});
  final AppState state;
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  Bootstrap? bootstrap;
  List<Node> nodes = [];
  List<String> _agentOrder = [];
  String? current;
  Object? failure;
  bool loading = true;
  // Connection state of the current node. Starts as `connecting` so the UI
  // never flashes "offline" before the first live check has finished.
  NodeLink _link = NodeLink.connecting;
  Timer? _linkTimer;
  bool _officeRefreshing = false;
  bool discovered = false;
  bool searching = false;
  String query = '';
  int loadVersion = 0;
  int tabIndex = 0;
  bool settingsVisited = false;
  late final PageController _pageController = PageController(initialPage: 0);
  final ValueNotifier<double> _pageProgress = ValueNotifier<double>(0.0);
  List<Json> pendingApprovals = [];
  Timer? approvalTimer;
  Timer? _deviceStatusTimer;
  Timer? _groupTimer;
  bool _foreground = true;
  bool _groupsRefreshing = false;

  @override
  void initState() {
    super.initState();
    _pageController.addListener(() {
      if (!_pageController.hasClients) return;
      final p = _pageController.page;
      if (p != null) {
        _pageProgress.value = p;
        if (!settingsVisited && p > 1.05) {
          setState(() => settingsVisited = true);
        }
      }
    });
    load();
    WidgetsBinding.instance.addObserver(this);
    _groupTimer = Timer.periodic(kGroupRefresh, (_) => refreshGroups());
    approvalTimer = Timer.periodic(const Duration(seconds: 6), (_) {
      refreshApprovals();
      if (tabIndex == 1 && current != null) refreshBootstrap(current!);
      refreshDevices(probe: false);
    });
    _deviceStatusTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      refreshDevices();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) unawaited(refreshGroups());
  }

  /// Polls the group list while the home list is on screen and the app is in
  /// the foreground; rebuilds only when a visible field changed.
  Future<void> refreshGroups() async {
    final node = current;
    final data = bootstrap;
    if (!mounted ||
        !_foreground ||
        _groupsRefreshing ||
        loading ||
        node == null ||
        data == null ||
        tabIndex != 0 ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    _groupsRefreshing = true;
    try {
      final fresh = await widget.state.api!.groups(node: node);
      if (!mounted || current != node || bootstrap == null) return;
      final old = bootstrap!.groups;
      final same =
          old.length == fresh.length &&
          [
            for (var i = 0; i < old.length; i++)
              old[i].signature == fresh[i].signature,
          ].every((e) => e);
      if (!same) setState(() => bootstrap = bootstrap!.withGroups(fresh));
    } catch (_) {
      // Keep the list we have; the next tick tries again.
    } finally {
      _groupsRefreshing = false;
    }
  }

  void _setLink(NodeLink link) {
    _linkTimer?.cancel();
    _linkTimer = null;
    if (link == NodeLink.connecting) {
      _linkTimer = Timer(kNodeLinkTimeout, () {
        if (mounted && _link == NodeLink.connecting) {
          setState(() => _link = NodeLink.offline);
        }
      });
    }
    if (_link != link) setState(() => _link = link);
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

  Future<void> refreshDevices({bool probe = true}) async {
    final version = loadVersion;
    try {
      final listing = await widget.state.api!.nodes(fast: !probe);
      if (!mounted || version != loadVersion) return;
      setState(() => nodes = listing.nodes);
      if (!loading && listing.resolve(current ?? '') != current) await load();
    } catch (_) {
      // Keep the last device list available while the hub is unreachable.
    }
  }

  Future<void> _loadAgentOrder(String node) async {
    final prefs = await SharedPreferences.getInstance();
    final order = prefs.getStringList('agent_order:$node') ?? const <String>[];
    if (mounted && current == node) setState(() => _agentOrder = order);
  }

  void selectTab(int index, {bool animatePage = true}) {
    final prev = tabIndex;
    if (prev == index) return;
    setState(() {
      tabIndex = index;
      if (index == 2) settingsVisited = true;
    });
    if (animatePage && _pageController.hasClients) {
      unawaited(
        _pageController.animateToPage(
          index,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        ),
      );
    }
    if (prev == 2 && index != 2) {
      refreshDevices();
      _loadAgentOrder(current ?? 'local');
    }
    if (index == 1 && current != null) refreshBootstrap(current!);
  }

  Future<void> openSettings() async {
    selectTab(2);
  }

  Future<void> load([String? requested]) async {
    final version = ++loadVersion;
    final api = widget.state.api!;
    setState(() {
      loading = true;
      failure = null;
      bootstrap = null;
    });
    _setLink(NodeLink.connecting);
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
      if (id == null) {
        _setLink(NodeLink.offline);
        return;
      }
      widget.state.setNode(id);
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
      final savedOrder =
          prefs.getStringList('agent_order:$id') ?? const <String>[];
      if (id != 'local') _persistSnapshot(id, result);
      if (mounted && version == loadVersion) {
        _setLink(NodeLink.online);
        setState(() {
          bootstrap = result;
          _agentOrder = savedOrder;
        });
        await refreshApprovals();
      }
    } catch (e) {
      if (mounted && version == loadVersion) {
        _setLink(NodeLink.offline);
        setState(() => failure = e);
      }
    } finally {
      if (mounted && version == loadVersion) setState(() => loading = false);
    }
  }

  void _persistSnapshot(String node, Bootstrap data) {
    final api = widget.state.api;
    if (api == null || node == 'local' || data.raw.isEmpty) return;
    unawaited(api.saveSnapshot(node, data.toSnapshotJson()).catchError((_) {}));
  }

  Future<void> refreshBootstrap(String node) async {
    try {
      final fresh = await widget.state.api!.bootstrap(node: node);
      if (node != 'local') _persistSnapshot(node, fresh);
      if (mounted && current == node) {
        _setLink(NodeLink.online);
        setState(() => bootstrap = fresh);
      }
    } catch (_) {
      // Keep the list we already have if the refresh fails. If we were
      // online, retry (the periodic refresh) for a while before going red.
      if (mounted && current == node && _link == NodeLink.online) {
        _setLink(NodeLink.connecting);
      }
    }
  }

  Future<void> openDraft(String agent, String node, Bootstrap data) async {
    final route = await draftRoute(
      api: widget.state.api!,
      node: node,
      agent: agent,
      data: data,
      nodeOnline: _link != NodeLink.offline,
    );
    if (mounted) await Navigator.push(context, route);
    await refreshBootstrap(node);
  }

  Future<void> openChat(
    Session session,
    String node,
    Bootstrap data, {
    String? initialPermissionId,
  }) async {
    final route = await chatRoute(
      api: widget.state.api!,
      node: node,
      session: session,
      data: data,
      initialPermissionId: initialPermissionId,
      nodeOnline: _link != NodeLink.offline,
    );
    if (mounted) await Navigator.push(context, route);
    await refreshBootstrap(node);
  }

  Future<void> openGroup(Group group, String node, Bootstrap data) async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => GroupScreen(
          api: widget.state.api!,
          group: group,
          node: node,
          data: data,
        ),
      ),
    );
    await refreshBootstrap(node);
  }

  Future<void> createGroup(String node, Bootstrap data) async {
    final name = nodes.where((n) => n.id == node).firstOrNull?.name ?? node;
    final group = await Navigator.push<Group>(
      context,
      MaterialPageRoute<Group>(
        builder: (_) => GroupCreateScreen(
          api: widget.state.api!,
          node: node,
          nodeName: name,
          data: data,
        ),
      ),
    );
    if (group != null && mounted) await openGroup(group, node, data);
  }

  Widget _groupSection(BuildContext c, Bootstrap b) {
    final q = query.toLowerCase();
    final groups = b.groups
        .where((g) => q.isEmpty || g.title.toLowerCase().contains(q))
        .toList();
    if (q.isNotEmpty && groups.isEmpty) return const SizedBox.shrink();
    return Column(
      key: const Key('home-group-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  S.of(c, 'grpSection'),
                  style: Theme.of(c).textTheme.labelLarge?.copyWith(
                    color: Theme.of(c).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              IconButton(
                key: const Key('home-group-new'),
                tooltip: S.of(c, 'grpNew'),
                icon: const Icon(Icons.group_add_outlined, size: 22),
                onPressed: loading || current == null
                    ? null
                    : () => createGroup(current!, b),
              ),
            ],
          ),
        ),
        for (final g in groups)
          GroupRow(
            key: Key('group-row-${g.id}'),
            group: g,
            onTap: loading ? null : () => openGroup(g, current!, b),
          ),
        const SizedBox(height: 4),
      ],
    );
  }

  Future<void> openApproval(Json approval) async {
    final node = approval['_node']?.toString() ?? current;
    final id = approval['session_id']?.toString();
    if (node == null || id == null || id.isEmpty) return;
    try {
      final detail = await widget.state.api!.sessionDetail(id, node: node);
      final data = await widget.state.api!.bootstrap(node: node);
      if (mounted) {
        await openChat(
          detail.session,
          node,
          data,
          initialPermissionId: approval['id']?.toString(),
        );
      }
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
    WidgetsBinding.instance.removeObserver(this);
    _groupTimer?.cancel();
    _pageController.dispose();
    _pageProgress.dispose();
    approvalTimer?.cancel();
    _deviceStatusTimer?.cancel();
    _linkTimer?.cancel();
    super.dispose();
  }

  List<Widget> _roster(BuildContext c, Bootstrap b) {
    final q = query.toLowerCase();
    final agents = b.agents.where((a) => a.available).toList()
      ..sort((a, other) {
        final first = _agentOrder.indexOf(a.name);
        final second = _agentOrder.indexOf(other.name);
        return (first < 0 ? 1 << 20 : first).compareTo(
          second < 0 ? 1 << 20 : second,
        );
      });
    final sessions = [...b.sessions]
      ..sort((x, y) => y.updatedAt.compareTo(x.updatedAt));
    final visibleAgents = agents
        .where(
          (a) => q.isEmpty || '${a.label} ${a.name}'.toLowerCase().contains(q),
        )
        .toList();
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
      _groupSection(c, b),
      if (q.isEmpty && visibleAgents.length > 1)
        ReorderableListView.builder(
          key: const Key('home-agent-order'),
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          itemCount: visibleAgents.length,
          onReorderItem: (oldIndex, newIndex) =>
              _reorderAgents(visibleAgents, oldIndex, newIndex),
          proxyDecorator: (child, index, animation) =>
              Material(color: Colors.transparent, elevation: 0, child: child),
          itemBuilder: (context, index) {
            final a = visibleAgents[index];
            return ReorderableDelayedDragStartListener(
              key: ValueKey('home-agent-${a.name}'),
              index: index,
              child: _AgentRow(
                agent: a,
                latest: sessions.where((x) => x.agent == a.name).firstOrNull,
                onTap: loading ? null : () => openDraft(a.name, current!, b),
                reorderable: true,
              ),
            );
          },
        )
      else
        for (final a in visibleAgents)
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

  Future<void> _reorderAgents(
    List<Agent> ordered,
    int oldIndex,
    int newIndex,
  ) async {
    final names = ordered.map((agent) => agent.name).toList();
    if (oldIndex < 0 ||
        oldIndex >= names.length ||
        newIndex < 0 ||
        newIndex >= names.length ||
        oldIndex == newIndex) {
      return;
    }
    final moved = names.removeAt(oldIndex);
    names.insert(newIndex, moved);
    final allNames = [
      ..._agentOrder.where((name) => !names.contains(name)),
      ...names,
    ];
    setState(() => _agentOrder = allNames);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('agent_order:${current ?? 'local'}', allNames);
  }

  Widget _deviceSwitcher(
    BuildContext c,
    Bootstrap? b,
    Node? selected, {
    bool primary = true,
  }) => MenuAnchor(
    onOpen: refreshDevices,
    menuChildren: [
      if (nodes.isEmpty) MenuItemButton(child: Text(S.of(c, 'noDevices'))),
      for (final n in nodes)
        MenuItemButton(
          onPressed: () => load(n.id),
          leadingIcon: Icon(
            n.id == current ? Icons.check : Icons.circle,
            size: 14,
            color: n.id == current
                ? (_link == NodeLink.online
                      ? Colors.green
                      : _link == NodeLink.offline
                      ? Colors.red
                      : Colors.grey)
                : (n.online ? Colors.green : Colors.grey),
          ),
          child: Text(
            (n.id == current
                    ? _link != NodeLink.offline
                    : n.online || n.raw['checking'] == true)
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
                cwd:
                    (b.config['default_cwd']?.toString().trim().isNotEmpty ??
                        false)
                    ? b.config['default_cwd'].toString().trim()
                    : '~',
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
                initialPath:
                    (b.config['default_cwd']?.toString().trim().isNotEmpty ??
                        false)
                    ? b.config['default_cwd'].toString().trim()
                    : '~',
              ),
            ),
          ),
          child: Text(S.chat(c, '浏览文件')),
        ),
      ],
    ],
    builder: (context, controller, child) {
      final dark = Theme.of(c).brightness == Brightness.dark;
      final darkGlass = !primary || dark;
      return Align(
        alignment: Alignment.centerLeft,
        widthFactor: primary ? null : 1.0,
        heightFactor: 1.0,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(100),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                key: primary
                    ? const Key('device-switcher')
                    : const Key('office-device-switcher'),
                borderRadius: BorderRadius.circular(100),
                onTap: () =>
                    controller.isOpen ? controller.close() : controller.open(),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(15, 8, 10, 8),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(100),
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: darkGlass
                          ? const [Color(0xA8242C38), Color(0x8F181E27)]
                          : const [Color(0xD8FFFFFF), Color(0xB8ECEFF1)],
                    ),
                    border: Border.all(
                      color: darkGlass
                          ? Colors.white.withValues(alpha: 0.28)
                          : Colors.black.withValues(alpha: 0.10),
                      width: 1.0,
                    ),
                  ),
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
                            color: darkGlass
                                ? Colors.white
                                : Theme.of(c).colorScheme.onSurface,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      LinkIndicator(
                        link: _link,
                        spinnerColor: darkGlass
                            ? Colors.white70
                            : Theme.of(c).colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        Icons.expand_more,
                        size: 18,
                        color: darkGlass
                            ? Colors.white.withValues(alpha: 0.85)
                            : Theme.of(c).colorScheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _chatTab(BuildContext c, Bootstrap? b, Node? selected, bool showHero) {
    final isEmpty =
        failure != null ||
        b == null ||
        (b.sessions.isEmpty && !b.agents.any((a) => a.available));
    return Scaffold(
      appBar: AppBar(
        centerTitle: false,
        automaticallyImplyLeading: false,
        titleSpacing: 16,
        title: _deviceSwitcher(c, b, selected),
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
              icon: BellWiggleIcon(count: pendingApprovals.length),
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
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (showHero && !searching)
            const Positioned.fill(child: Center(child: HomeHero())),
          if (isEmpty)
            Align(
              alignment: const Alignment(0, 0.45),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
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
                    TextButton(onPressed: load, child: Text(S.of(c, 'retry'))),
                  ],
                ],
              ),
            )
          else
            ListView(
              padding: const EdgeInsets.only(top: 4, bottom: 112),
              children: [
                if (selected != null && _link == NodeLink.offline)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                    child: Text(
                      S.of(c, '节点离线'),
                      style: TextStyle(color: Theme.of(c).colorScheme.error),
                    ),
                  ),
                ..._roster(c, b),
              ],
            ),
        ],
      ),
    );
  }

  Future<void> _manualRefreshOffice() async {
    if (_officeRefreshing || current == null) return;
    setState(() => _officeRefreshing = true);
    try {
      await Future.wait([refreshBootstrap(current!), refreshApprovals()]);
    } finally {
      if (mounted) setState(() => _officeRefreshing = false);
    }
  }

  Widget _officeStatusPill(BuildContext c, {required NodeLink link}) {
    final online = link == NodeLink.online;
    final isZh = Localizations.localeOf(c).languageCode == 'zh';
    final label = _officeRefreshing
        ? (isZh ? '刷新中' : 'Syncing')
        : link == NodeLink.connecting
        ? S.of(c, 'connecting')
        : online
        ? (isZh ? '已连接' : 'Connected')
        : S.of(c, 'offline');
    final dotColor = online ? const Color(0xFF34D399) : const Color(0xFFEF4444);
    return ClipRRect(
      borderRadius: BorderRadius.circular(100),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: const Key('office-status-pill'),
            borderRadius: BorderRadius.circular(100),
            onTap: _manualRefreshOffice,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(100),
                gradient: const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xA8242C38), Color(0x8F181E27)],
                ),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.28),
                  width: 1.0,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_officeRefreshing || link == NodeLink.connecting)
                    const SizedBox(
                      width: 10,
                      height: 10,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.5,
                        color: Colors.white,
                      ),
                    )
                  else
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: dotColor,
                        shape: BoxShape.circle,
                        boxShadow: online
                            ? [
                                BoxShadow(
                                  color: dotColor.withValues(alpha: 0.7),
                                  blurRadius: 6,
                                ),
                              ]
                            : null,
                      ),
                    ),
                  const SizedBox(width: 6),
                  Text(
                    label,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _officeTab(BuildContext c, Bootstrap? b, Node? selected) {
    return Stack(
      fit: StackFit.expand,
      children: [
        OfficeScreen(
          active: tabIndex == 1,
          nodeId: current,
          nodeOnline: _link != NodeLink.offline,
          loading: loading,
          bootstrap: b,
          topInset: MediaQuery.paddingOf(c).top + 100,
          bottomInset: MediaQuery.paddingOf(c).bottom + 82,
          onOpenAgent: (agentName) {
            if (b != null && current != null) {
              openDraft(agentName, current!, b);
            }
          },
          onOpenSession: (session) {
            if (b != null && current != null) {
              openChat(session, current!, b);
            }
          },
          onOpenApproval: openApproval,
        ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Row(
                children: [
                  Expanded(
                    child: _deviceSwitcher(c, b, selected, primary: false),
                  ),
                  const SizedBox(width: 8),
                  _officeStatusPill(c, link: _link),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext c) {
    final b = bootstrap;
    final selected = nodes.where((n) => n.id == current).firstOrNull;
    final viewport = MediaQuery.of(c);
    final showHero =
        viewport.viewInsets.bottom == 0 && viewport.size.height > 560;
    final currentApprovals = (b?.permissions ?? const <Json>[])
        .where((p) => p['status'] == 'pending' && p['kind'] != 'question')
        .length;

    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: [
          PageView(
            controller: _pageController,
            physics: const BouncingScrollPhysics(),
            onPageChanged: (index) {
              if (index != tabIndex) selectTab(index, animatePage: false);
            },
            children: [
              _KeepAlivePage(child: _chatTab(c, b, selected, showHero)),
              _KeepAlivePage(child: _officeTab(c, b, selected)),
              _KeepAlivePage(
                child: settingsVisited
                    ? SettingsScreen(state: widget.state, embedded: true)
                    : const SizedBox.shrink(),
              ),
            ],
          ),
          if (viewport.viewInsets.bottom == 0)
            Positioned(
              left: 16,
              right: 16,
              bottom: 12,
              child: SafeArea(
                top: false,
                child: LiquidGlassNavBar(
                  selectedIndex: tabIndex,
                  pageProgress: _pageProgress,
                  onSelect: selectTab,
                  items: [
                    LiquidNavItem(
                      key: const Key('nav-chat'),
                      icon: Icons.chat_bubble_outline,
                      activeIcon: Icons.chat_bubble,
                      label: S.of(c, 'navChat'),
                    ),
                    LiquidNavItem(
                      key: const Key('nav-office'),
                      icon: Icons.apartment_outlined,
                      activeIcon: Icons.apartment,
                      label: S.of(c, 'navOffice'),
                      badge: currentApprovals,
                    ),
                    LiquidNavItem(
                      key: const Key('home-settings-button'),
                      icon: Icons.settings_outlined,
                      activeIcon: Icons.settings,
                      label: S.of(c, 'navSettings'),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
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
    this.reorderable = false,
  });
  final Agent agent;
  final Session? latest;
  final VoidCallback? onTap;
  final bool reorderable;
  @override
  Widget build(BuildContext c) {
    final colors = Theme.of(c).colorScheme;
    final last = latest;
    return InkWell(
      key: ValueKey('agent-row-${agent.name}'),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 72),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              RymeshTheme.agentGlyph(c, agent.name, size: 56),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            agent.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(c).textTheme.titleMedium?.copyWith(
                              fontSize: 17,
                              height: 24 / 17,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (last != null) ...[
                          const SizedBox(width: 8),
                          Text(
                            relativeTime(c, last.updatedAt),
                            style: Theme.of(c).textTheme.bodySmall?.copyWith(
                              fontSize: 13,
                              height: 18 / 13,
                              color: colors.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      last == null
                          ? S.chat(c, '开始新对话')
                          : (last.title.isEmpty ? S.of(c, 'new') : last.title),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(c).textTheme.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                        fontSize: 15,
                        height: 20 / 15,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
              if (reorderable)
                Padding(
                  padding: const EdgeInsets.only(left: 10),
                  child: Icon(
                    Icons.drag_handle,
                    color: colors.onSurfaceVariant.withValues(alpha: .65),
                  ),
                ),
            ],
          ),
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
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 72),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              RymeshTheme.agentGlyph(c, x.agent, size: 56),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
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
                            style: Theme.of(c).textTheme.titleMedium?.copyWith(
                              fontSize: 17,
                              height: 24 / 17,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          relativeTime(c, x.updatedAt),
                          style: Theme.of(c).textTheme.bodySmall?.copyWith(
                            fontSize: 13,
                            height: 18 / 13,
                            color: colors.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _basename(x.cwd),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(c).textTheme.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                        fontSize: 15,
                        height: 20 / 15,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _KeepAlivePage extends StatefulWidget {
  const _KeepAlivePage({required this.child});
  final Widget child;

  @override
  State<_KeepAlivePage> createState() => _KeepAlivePageState();
}

class _KeepAlivePageState extends State<_KeepAlivePage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
