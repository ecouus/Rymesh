import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../strings.dart';
import '../theme.dart';

enum _ActorState { idle, working, waiting, approval }

enum _IdleActivity {
  stroll,
  sofa,
  nap,
  foosball,
  slacking,
  coffee,
  mart,
  water,
  visit,
  gossip,
  restroom,
}

enum _BossActivity { desk, tea, patrol, whiteboard, bookshelf }

/// Waypoint graph calibrated to the 2x2 desk + central aisle + convenience store
/// floorplan of assets/office/office_a_day.jpg so nobody ever teleports or clips.
class _OfficeNavGraph {
  static const Map<String, Offset> nodes = {
    // Upper executive room
    'exec_door': Offset(0.495, 0.318),
    'exec_mid': Offset(0.495, 0.265),
    'exec_whiteboard': Offset(0.495, 0.178),
    'exec_sofa_entry': Offset(0.260, 0.255),
    'exec_bookshelf': Offset(0.185, 0.195),
    'exec_sofa': Offset(0.115, 0.232),
    'boss_entry': Offset(0.754, 0.275),
    'boss_chair': Offset(0.754, 0.222),

    // Wide central vertical aisle (between left 2 and right 2 desks!)
    'spine_top': Offset(0.495, 0.382),
    'water_cooler': Offset(0.305, 0.365),
    'spine_upper': Offset(0.495, 0.452),
    'spine_lower': Offset(0.495, 0.545),

    // Left 2 desks (Desk 0 = upper-left, Desk 2 = lower-left)
    'desk0_entry': Offset(0.368, 0.452),
    'desk0_chair': Offset(0.228, 0.448),
    'desk0_stand': Offset(0.358, 0.435),

    'desk2_entry': Offset(0.368, 0.545),
    'desk2_chair': Offset(0.228, 0.542),
    'desk2_stand': Offset(0.358, 0.532),

    // Right 2 desks (Desk 1 = upper-right, Desk 3 = lower-right)
    'desk1_entry': Offset(0.625, 0.452),
    'desk1_chair': Offset(0.772, 0.448),
    'desk1_stand': Offset(0.638, 0.435),

    'desk3_entry': Offset(0.625, 0.545),
    'desk3_chair': Offset(0.772, 0.542),
    'desk3_stand': Offset(0.638, 0.532),

    // Lower doorway to break lounge
    'lounge_door': Offset(0.495, 0.602),

    // Break lounge corridors
    'lounge_hub': Offset(0.495, 0.655),
    'lounge_low': Offset(0.495, 0.722),
    'lounge_left_hi': Offset(0.405, 0.648),
    'lounge_left_lo': Offset(0.415, 0.728),
    'lounge_right': Offset(0.635, 0.655),

    // Non-overlapping kitchenette / coffee queue spots
    'coffee_0': Offset(0.305, 0.634),
    'coffee_1': Offset(0.368, 0.642),
    'coffee_2': Offset(0.225, 0.634),

    // Foosball opposite sides
    'foosball_top': Offset(0.265, 0.654),
    'foosball_bot': Offset(0.295, 0.728),

    // Distinct lounge sofa seats
    'sofa_0': Offset(0.742, 0.638),
    'sofa_1': Offset(0.808, 0.638),
    'sofa_2': Offset(0.888, 0.695),

    // Open lounge stroll & gossip spots
    'stroll_a': Offset(0.445, 0.684),
    'stroll_b': Offset(0.575, 0.684),
    'stroll_c': Offset(0.545, 0.724),
    'gossip_left': Offset(0.466, 0.688),
    'gossip_right': Offset(0.524, 0.688),
    'wc_door': Offset(0.656, 0.630),

    // Outdoor front doors -> walkway -> convenience store!
    'front_door': Offset(0.495, 0.785),
    'walkway_mid': Offset(0.495, 0.865),
    'walkway_mart': Offset(0.495, 0.947),
    'mart_path': Offset(0.735, 0.947),
    'mart_door': Offset(0.735, 0.916),
  };

  static const Map<String, List<String>> edges = {
    'exec_door': ['exec_mid', 'spine_top'],
    'exec_mid': [
      'exec_door',
      'exec_whiteboard',
      'exec_sofa_entry',
      'boss_entry',
    ],
    'exec_whiteboard': ['exec_mid'],
    'exec_sofa_entry': ['exec_mid', 'exec_sofa', 'exec_bookshelf'],
    'exec_bookshelf': ['exec_sofa_entry'],
    'exec_sofa': ['exec_sofa_entry'],
    'boss_entry': ['exec_mid', 'boss_chair'],
    'boss_chair': ['boss_entry'],

    'spine_top': ['exec_door', 'spine_upper', 'water_cooler'],
    'water_cooler': ['spine_top', 'desk0_entry'],
    'spine_upper': ['spine_top', 'desk0_entry', 'desk1_entry', 'spine_lower'],
    'spine_lower': ['spine_upper', 'desk2_entry', 'desk3_entry', 'lounge_door'],

    'desk0_entry': [
      'spine_upper',
      'desk0_chair',
      'desk0_stand',
      'water_cooler',
    ],
    'desk0_chair': ['desk0_entry'],
    'desk0_stand': ['desk0_entry'],

    'desk1_entry': ['spine_upper', 'desk1_chair', 'desk1_stand'],
    'desk1_chair': ['desk1_entry'],
    'desk1_stand': ['desk1_entry'],

    'desk2_entry': ['spine_lower', 'desk2_chair', 'desk2_stand'],
    'desk2_chair': ['desk2_entry'],
    'desk2_stand': ['desk2_entry'],

    'desk3_entry': ['spine_lower', 'desk3_chair', 'desk3_stand'],
    'desk3_chair': ['desk3_entry'],
    'desk3_stand': ['desk3_entry'],

    'lounge_door': ['spine_lower', 'lounge_hub'],
    'lounge_hub': [
      'lounge_door',
      'lounge_left_hi',
      'lounge_right',
      'lounge_low',
      'stroll_a',
      'stroll_b',
      'gossip_left',
      'gossip_right',
    ],
    'lounge_left_hi': [
      'lounge_hub',
      'coffee_0',
      'coffee_1',
      'coffee_2',
      'foosball_top',
    ],
    'coffee_0': ['lounge_left_hi', 'coffee_1', 'coffee_2'],
    'coffee_1': ['lounge_left_hi', 'coffee_0'],
    'coffee_2': ['lounge_left_hi', 'coffee_0'],
    'foosball_top': ['lounge_left_hi'],

    'lounge_low': ['lounge_hub', 'lounge_left_lo', 'stroll_c', 'front_door'],
    'lounge_left_lo': ['lounge_low', 'foosball_bot'],
    'foosball_bot': ['lounge_left_lo'],

    'lounge_right': [
      'lounge_hub',
      'sofa_0',
      'sofa_1',
      'sofa_2',
      'stroll_b',
      'wc_door',
    ],
    'wc_door': ['lounge_right'],
    'gossip_left': ['lounge_hub', 'stroll_a'],
    'gossip_right': ['lounge_hub', 'stroll_b'],
    'sofa_0': ['lounge_right'],
    'sofa_1': ['lounge_right'],
    'sofa_2': ['lounge_right'],

    'stroll_a': ['lounge_hub', 'lounge_low', 'stroll_b'],
    'stroll_b': ['lounge_hub', 'lounge_right', 'stroll_a', 'stroll_c'],
    'stroll_c': ['lounge_low', 'stroll_b'],

    'front_door': ['lounge_low', 'walkway_mid'],
    'walkway_mid': ['front_door', 'walkway_mart'],
    'walkway_mart': ['walkway_mid', 'mart_path'],
    'mart_path': ['walkway_mart', 'mart_door'],
    'mart_door': ['mart_path'],
  };

  static String nearestNode(Offset pos) {
    var best = 'lounge_hub';
    var bestDist = double.infinity;
    for (final entry in nodes.entries) {
      final d = (entry.value - pos).distanceSquared;
      if (d < bestDist) {
        bestDist = d;
        best = entry.key;
      }
    }
    return best;
  }

  static List<Offset> findPath(String fromId, String toId) {
    if (fromId == toId) {
      final p = nodes[toId];
      return p == null ? const [] : [p];
    }
    final queue = Queue<String>()..add(fromId);
    final parent = <String, String?>{fromId: null};
    while (queue.isNotEmpty) {
      final cur = queue.removeFirst();
      if (cur == toId) break;
      for (final next in edges[cur] ?? const <String>[]) {
        if (!parent.containsKey(next)) {
          parent[next] = cur;
          queue.add(next);
        }
      }
    }
    if (!parent.containsKey(toId)) {
      final p = nodes[toId];
      return p == null ? const [] : [p];
    }
    final rev = <Offset>[];
    String? cur = toId;
    while (cur != null && cur != fromId) {
      rev.add(nodes[cur]!);
      cur = parent[cur];
    }
    return rev.reversed.toList();
  }
}

class _AgentWalker {
  _AgentWalker({
    required this.pos,
    required this.targetNodeId,
    required this.activity,
    required this.nextDecisionTick,
  });

  Offset pos;
  String targetNodeId;
  _IdleActivity activity;
  int nextDecisionTick;
  int bubbleUntilTick = 0;
  int startledUntilTick = 0;
  String? activeBubble;
  String? visitHostId;
  bool visitGreeted = false;
  int strollHopsLeft = 0;
  bool gossipReplied = false;
  final List<Offset> path = [];
  bool facingBack = false;
  int walkSteps = 0;

  bool get isMoving => path.isNotEmpty;

  void navigateTo(String destNodeId, _IdleActivity newActivity) {
    activity = newActivity;
    if (destNodeId == targetNodeId && path.isEmpty) {
      final exact = _OfficeNavGraph.nodes[destNodeId];
      if (exact != null && (pos - exact).distance < 0.004) return;
    }
    final startId = _OfficeNavGraph.nearestNode(pos);
    final route = _OfficeNavGraph.findPath(startId, destNodeId);
    targetNodeId = destNodeId;
    path
      ..clear()
      ..addAll(route);
  }

  void step(double speed) {
    if (path.isEmpty) return;
    final next = path.first;
    final diff = next - pos;
    final dist = diff.distance;
    if (dist <= speed) {
      pos = next;
      path.removeAt(0);
    } else {
      final dir = diff / dist;
      pos = pos + dir * speed;
      facingBack = dir.dy < -0.25;
      walkSteps++;
    }
  }
}

class _BossWalker {
  _BossWalker({required this.nextDecisionTick})
    : pos = _OfficeNavGraph.nodes['boss_chair']!,
      targetNodeId = 'boss_chair';

  Offset pos;
  String targetNodeId;
  _BossActivity activity = _BossActivity.desk;
  int nextDecisionTick;
  int bubbleUntilTick = 0;
  int startledUntilTick = 0;
  String? activeBubble;
  String? visitHostId;
  bool visitGreeted = false;
  int strollHopsLeft = 0;
  bool gossipReplied = false;
  final List<Offset> path = [];
  bool facingBack = true;
  int walkSteps = 0;

  bool get isMoving => path.isNotEmpty;

  void navigateTo(String destNodeId, _BossActivity nextAct) {
    activity = nextAct;
    final startId = _OfficeNavGraph.nearestNode(pos);
    final route = _OfficeNavGraph.findPath(startId, destNodeId);
    targetNodeId = destNodeId;
    path
      ..clear()
      ..addAll(route);
  }

  void step(double speed) {
    if (path.isEmpty) return;
    final next = path.first;
    final diff = next - pos;
    final dist = diff.distance;
    if (dist <= speed) {
      pos = next;
      path.removeAt(0);
    } else {
      final dir = diff / dist;
      pos = pos + dir * speed;
      facingBack = dir.dy < -0.25;
      walkSteps++;
    }
  }
}

class _OfficeActor {
  _OfficeActor({
    required this.spriteKey,
    required this.monitorX,
    required this.monitorY,
    required this.walker,
    required this.status,
    this.bubble,
  });

  final String spriteKey;
  final double monitorX;
  final double monitorY;
  final _AgentWalker walker;
  final _OfficeAgentStatus status;
  final String? bubble;

  String get agentName => status.agent.name;
  String get label => status.agent.label;
  _ActorState get state => status.state;
}

class _OfficeAgentStatus {
  const _OfficeAgentStatus(this.agent, this.state, this.session, this.requests);

  final Agent agent;
  final _ActorState state;
  final Session? session;
  final List<Json> requests;
}

class _RenderedSprite {
  const _RenderedSprite({
    required this.asset,
    required this.center,
    required this.width,
    required this.height,
    required this.showShadow,
    this.actor,
    this.chair,
  });

  final String asset;
  final Offset center;
  final double width;
  final double height;
  final bool showShadow;
  final _OfficeActor? actor;
  final Offset? chair;
}

class OfficeScreen extends StatefulWidget {
  const OfficeScreen({
    super.key,
    required this.active,
    required this.nodeId,
    required this.nodeOnline,
    required this.loading,
    required this.bootstrap,
    required this.topInset,
    required this.bottomInset,
    required this.onOpenAgent,
    required this.onOpenSession,
    required this.onOpenApproval,
  });

  final bool active;
  final String? nodeId;
  final bool nodeOnline;
  final bool loading;
  final Bootstrap? bootstrap;
  final double topInset;
  final double bottomInset;
  final void Function(String agentName) onOpenAgent;
  final void Function(Session session) onOpenSession;
  final void Function(Json approval) onOpenApproval;

  @override
  State<OfficeScreen> createState() => _OfficeScreenState();
}

class _OfficeScreenState extends State<OfficeScreen>
    with WidgetsBindingObserver {
  Timer? _ticker;
  final ValueNotifier<int> _tickNotifier = ValueNotifier<int>(0);
  int get _tick => _tickNotifier.value; // 50ms per tick -> 20fps
  bool _foreground = true;
  final math.Random _rng = math.Random();
  final Map<String, _AgentWalker> _walkers = {};
  late final _BossWalker _boss = _BossWalker(
    // Boss makes first move after ~10–22s so the office feels immediately alive.
    nextDecisionTick: 200 + _rng.nextInt(240),
  );

  static const _zhBubbles = <_IdleActivity, List<String>>{
    _IdleActivity.sofa: ['沙发好舒服…', '躺平一会儿', '歇会儿再写'],
    _IdleActivity.nap: ['先眯五分钟…', '昨晚改 bug 熬太晚了', '困得睁不开眼…'],
    _IdleActivity.foosball: ['进一球！', '防守防守！', '再来一局！', '这球太帅了'],
    _IdleActivity.slacking: ['老板不在，打把游戏', '摸鱼刷剧中…', '假装在看日志', '这集太好看了'],
    _IdleActivity.coffee: ['续一杯冰美式', '排个队接咖啡', '聊聊新需求？'],
    _IdleActivity.stroll: ['溜达一圈醒醒神', '到处转转～', '活动一下筋骨'],
    _IdleActivity.mart: ['去便利店买瓶可乐', '买点小零食回来'],
    _IdleActivity.water: ['接杯温水润润喉', '多喝热水～', '吨吨吨补水'],
    _IdleActivity.visit: ['这报错帮我看看？', '你那边进度咋样', '中午吃啥呀？'],
    _IdleActivity.gossip: ['听说又要加需求了…', '你看见那个 PR 了吗…', '中午点啥外卖呀？'],
    _IdleActivity.restroom: ['带薪蹲坑中…', '去趟洗手间～', '刷会儿手机就出来'],
  };

  static const _enBubbles = <_IdleActivity, List<String>>{
    _IdleActivity.sofa: ['Comfy sofa…', 'Taking a breather'],
    _IdleActivity.nap: ['Power nap…', 'Too sleepy…', '5 min snooze…'],
    _IdleActivity.foosball: ['Goal!!', 'Nice shot!', 'Rematch!'],
    _IdleActivity.slacking: [
      'Gaming on the sly…',
      'Binge-watching…',
      'Pretending to read logs',
    ],
    _IdleActivity.coffee: ['Refilling espresso…', 'Waiting for coffee'],
    _IdleActivity.stroll: ['Wandering around…', 'Stretching my legs'],
    _IdleActivity.mart: ['Grabbing a snack', 'Quick mart run'],
    _IdleActivity.water: ['Hydration check!', 'Refilling water…'],
    _IdleActivity.visit: ['Got a sec?', 'Seen this bug?', 'Lunch plans?'],
    _IdleActivity.gossip: [
      'Psst, new scope…',
      'Did you see that PR?',
      'Lunch ideas?',
    ],
    _IdleActivity.restroom: [
      'Bio break…',
      'Be right back!',
      'Paid phone break…',
    ],
  };

  static const _zhGossipReplies = ['嘘！小声点！', '哈哈哈真的假的？', '别提了我也服了', '走，偷偷点杯奶茶'];
  static const _enGossipReplies = [
    'Shh! Keep it down!',
    'No way haha!',
    'Tell me about it!',
    'Boba run later?',
  ];

  static const _zhVisitReplies = ['重启试试看！', '加个日志瞅瞅', '我刚也遇到过', '走，点外卖去'];
  static const _enVisitReplies = [
    'Try restarting it!',
    'Add a log line!',
    'Saw that too!',
    'Count me in!',
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant OfficeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.nodeId != widget.nodeId) {
      // Fresh random office layout whenever switching devices!
      _walkers.clear();
      _boss.navigateTo('boss_chair', _BossActivity.desk);
    }
    if (oldWidget.active != widget.active) _syncTicker();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final fg = state == AppLifecycleState.resumed;
    if (fg != _foreground) {
      _foreground = fg;
      _syncTicker();
    }
  }

  void _syncTicker() {
    if (widget.active && _foreground) {
      _ticker ??= Timer.periodic(const Duration(milliseconds: 50), (_) {
        if (!mounted) return;
        for (final w in _walkers.values) {
          w.step(0.0052);
        }
        // Boss strolls slightly more leisurely!
        _boss.step(0.0038);
        _tickNotifier.value++;
      });
    } else {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker?.cancel();
    _tickNotifier.dispose();
    super.dispose();
  }

  static String _spriteKeyFor(String agent) => switch (agent) {
    'claude' => 'claude',
    'hermes' || 'agy' => 'hermes',
    _ => 'codex',
  };

  /// Lively stay duration: 18 to 45 seconds (360..900 ticks @ 50ms).
  int _nextStayTicks() => 360 + _rng.nextInt(540);

  void _updateBoss(bool isZh) {
    if (_boss.isMoving || _tick < _boss.nextDecisionTick) return;
    if (_boss.activity != _BossActivity.desk) {
      // Return to desk after tea, whiteboard, bookshelf, or patrol.
      _boss.navigateTo('boss_chair', _BossActivity.desk);
      _boss.nextDecisionTick =
          _tick + 500 + _rng.nextInt(600); // 25–55s at desk
      return;
    }
    // At desk: whiteboard, bookshelf, tea on sofa, or downstairs patrol!
    final roll = _rng.nextInt(100);
    if (roll < 22) {
      _boss.nextDecisionTick = _tick + 320 + _rng.nextInt(380);
    } else if (roll < 44) {
      _boss.navigateTo('exec_whiteboard', _BossActivity.whiteboard);
      _boss.activeBubble = isZh ? '画下这周架构图…' : 'Sketching the roadmap…';
      _boss.bubbleUntilTick = _tick + 180;
      _boss.nextDecisionTick = _tick + 280 + _rng.nextInt(260);
    } else if (roll < 60) {
      _boss.navigateTo('exec_bookshelf', _BossActivity.bookshelf);
      _boss.activeBubble = isZh ? '翻翻旧文档…' : 'Checking old docs…';
      _boss.bubbleUntilTick = _tick + 160;
      _boss.nextDecisionTick = _tick + 240 + _rng.nextInt(220);
    } else if (roll < 78) {
      _boss.navigateTo('exec_sofa', _BossActivity.tea);
      _boss.activeBubble = isZh ? '喝杯茶歇会儿…' : 'Time for tea…';
      _boss.bubbleUntilTick = _tick + 180;
      _boss.nextDecisionTick = _tick + 320 + _rng.nextInt(320);
    } else {
      const patrolStops = ['spine_upper', 'spine_lower', 'lounge_hub'];
      final stop = patrolStops[_rng.nextInt(patrolStops.length)];
      _boss.navigateTo(stop, _BossActivity.patrol);
      _boss.activeBubble = isZh ? '巡视一下进度…' : 'Checking in…';
      _boss.bubbleUntilTick = _tick + 180;
      _boss.nextDecisionTick = _tick + 260 + _rng.nextInt(260);
    }
  }

  /// Agent names that have a running group member (never throws on odd data).
  static Set<String> _groupWorkingAgents(Bootstrap data) => {
    for (final group in data.groups)
      if (group.phase != 'paused' && group.phase != 'done')
        for (final member in group.members)
          if (member.state == 'running') member.agent,
  };

  List<_OfficeAgentStatus> _agentStatuses(Bootstrap data, List<Json> requests) {
    final sessionsById = {
      for (final session in data.sessions) session.id: session,
    };
    final latestByAgent = <String, Session>{};
    for (final session in data.sessions) {
      final previous = latestByAgent[session.agent];
      if (previous == null ||
          session.updatedAt.compareTo(previous.updatedAt) > 0) {
        latestByAgent[session.agent] = session;
      }
    }
    final requestsByAgent = <String, List<Json>>{};
    final requestSessions = <String, Session>{};
    final agentsWithApprovals = <String>{};
    for (final request in requests) {
      final session = sessionsById[request['session_id']];
      if (session == null) continue;
      (requestsByAgent[session.agent] ??= []).add(request);
      requestSessions.putIfAbsent(session.agent, () => session);
      if (request['kind'] != 'question' &&
          agentsWithApprovals.add(session.agent)) {
        requestSessions[session.agent] = session;
      }
    }
    final waitingByAgent = <String, Session>{};
    final workingByAgent = <String, Session>{};
    for (final task in data.tasks) {
      final session = sessionsById[task.sessionId];
      if (session == null) continue;
      switch (task.status) {
        case 'waiting_input':
          waitingByAgent.putIfAbsent(session.agent, () => session);
        case 'running' || 'pending':
          workingByAgent.putIfAbsent(session.agent, () => session);
      }
    }
    // Members of a group that is working sit at their agent's desk.
    final groupWorking = _groupWorkingAgents(data);
    return [
      for (final agent in data.agents.where((agent) => agent.available))
        _OfficeAgentStatus(
          agent,
          agentsWithApprovals.contains(agent.name)
              ? _ActorState.approval
              : requestSessions.containsKey(agent.name) ||
                    waitingByAgent.containsKey(agent.name)
              ? _ActorState.waiting
              : workingByAgent.containsKey(agent.name) ||
                    groupWorking.contains(agent.name)
              ? _ActorState.working
              : _ActorState.idle,
          requestSessions[agent.name] ??
              waitingByAgent[agent.name] ??
              workingByAgent[agent.name] ??
              latestByAgent[agent.name],
          requestsByAgent[agent.name] ?? const [],
        ),
    ];
  }

  List<_OfficeActor> _buildActors(
    BuildContext context,
    List<_OfficeAgentStatus> statuses,
  ) {
    final isZh = Localizations.localeOf(context).languageCode == 'zh';
    final bubbleBank = isZh ? _zhBubbles : _enBubbles;
    if (widget.bootstrap != null) _updateBoss(isZh);

    const monitorCoords = [
      (0.228, 0.398),
      (0.772, 0.398),
      (0.228, 0.492),
      (0.772, 0.492),
    ];
    final count = math.min(statuses.length, monitorCoords.length);
    final assigned = statuses
        .take(count)
        .map((status) => status.agent.name)
        .toSet();
    _walkers.removeWhere((name, _) => !assigned.contains(name));

    // Track occupied nodes so NO two agents ever overlap at coffee/sofa/foosball!
    final occupied = <String>{_boss.targetNodeId};
    for (final w in _walkers.values) {
      occupied.add(w.targetNodeId);
    }

    String? pickFree(List<String> candidates) {
      for (final c in candidates) {
        if (!occupied.contains(c)) return c;
      }
      return null;
    }

    final actors = <_OfficeActor>[];
    for (var i = 0; i < count; i++) {
      final status = statuses[i];
      final agent = status.agent;
      final id = agent.name;
      final state = status.state;
      final chairNode = 'desk${i}_chair';
      final standNode = 'desk${i}_stand';

      final walker = _walkers.putIfAbsent(id, () {
        // Stagger initial decision times (5s..20s) so someone moves soon after opening.
        final firstChange = _tick + 100 + i * 110 + _rng.nextInt(150);
        if (state == _ActorState.working) {
          occupied.add(chairNode);
          return _AgentWalker(
            pos: _OfficeNavGraph.nodes[chairNode]!,
            targetNodeId: chairNode,
            activity: _IdleActivity.slacking,
            nextDecisionTick: firstChange,
          );
        }
        if (state == _ActorState.approval || state == _ActorState.waiting) {
          occupied.add(standNode);
          return _AgentWalker(
            pos: _OfficeNavGraph.nodes[standNode]!,
            targetNodeId: standNode,
            activity: _IdleActivity.stroll,
            nextDecisionTick: firstChange,
          );
        }
        // Spawn idle agents in varied, non-overlapping spots right from frame 1
        // so the office feels naturally lived-in the moment you open it!
        final initPools = [
          (_IdleActivity.slacking, [chairNode]),
          (_IdleActivity.sofa, ['sofa_0', 'sofa_1', 'sofa_2']),
          (_IdleActivity.coffee, ['coffee_0', 'coffee_1', 'coffee_2']),
          (_IdleActivity.foosball, ['foosball_top', 'foosball_bot']),
          (_IdleActivity.stroll, ['stroll_a', 'stroll_b', 'stroll_c']),
        ]..shuffle(_rng);
        var initAct = _IdleActivity.slacking;
        var initNode = chairNode;
        for (final (act, spots) in initPools) {
          final free = pickFree(spots);
          if (free != null) {
            initAct = act;
            initNode = free;
            break;
          }
        }
        occupied.add(initNode);
        return _AgentWalker(
          pos: _OfficeNavGraph.nodes[initNode]!,
          targetNodeId: initNode,
          activity: initAct,
          nextDecisionTick: firstChange,
        );
      });

      // Boss patrol catches slacking agents at their desks!
      if (state == _ActorState.idle &&
          !walker.isMoving &&
          walker.activity == _IdleActivity.slacking &&
          _boss.activity == _BossActivity.patrol &&
          _tick >= walker.startledUntilTick &&
          (_boss.pos - walker.pos).distance < 0.25) {
        walker.startledUntilTick = _tick + 150;
        walker.activeBubble = isZh ? '老板来了快切屏！' : 'Boss! Alt-Tab!';
        walker.bubbleUntilTick = _tick + 110;
      }

      // Colleague visit pair dialogue once visitor arrives at host's desk
      if (state == _ActorState.idle &&
          !walker.isMoving &&
          walker.activity == _IdleActivity.visit &&
          !walker.visitGreeted &&
          walker.visitHostId != null) {
        walker.visitGreeted = true;
        final host = _walkers[walker.visitHostId!];
        if (host != null && !host.isMoving) {
          final replies = isZh ? _zhVisitReplies : _enVisitReplies;
          host.activeBubble = replies[_rng.nextInt(replies.length)];
          host.bubbleUntilTick = _tick + 140;
        }
      }

      // Multi-stop strolling: keep wandering across corridors/lounge/walkway
      if (state == _ActorState.idle &&
          !walker.isMoving &&
          walker.activity == _IdleActivity.stroll &&
          walker.strollHopsLeft > 0) {
        const scenicSpots = [
          'spine_top',
          'spine_upper',
          'spine_lower',
          'lounge_hub',
          'stroll_a',
          'stroll_b',
          'stroll_c',
          'front_door',
          'walkway_mid',
        ];
        final candidates = scenicSpots
            .where((s) => s != walker.targetNodeId && !occupied.contains(s))
            .toList();
        if (candidates.isNotEmpty) {
          final nextHop = candidates[_rng.nextInt(candidates.length)];
          occupied.remove(walker.targetNodeId);
          walker.navigateTo(nextHop, _IdleActivity.stroll);
          occupied.add(nextHop);
          walker.strollHopsLeft--;
        } else {
          walker.strollHopsLeft = 0;
        }
      }

      // Gossip pair reply once both whisperers arrive at gossip_left & gossip_right
      if (state == _ActorState.idle &&
          !walker.isMoving &&
          walker.activity == _IdleActivity.gossip &&
          walker.targetNodeId == 'gossip_right' &&
          !walker.gossipReplied) {
        final partner = _walkers.values
            .where(
              (w) =>
                  !identical(w, walker) &&
                  w.targetNodeId == 'gossip_left' &&
                  !w.isMoving,
            )
            .firstOrNull;
        if (partner != null) {
          walker.gossipReplied = true;
          final replies = isZh ? _zhGossipReplies : _enGossipReplies;
          walker.activeBubble = replies[_rng.nextInt(replies.length)];
          walker.bubbleUntilTick = _tick + 150;
          final starters = bubbleBank[_IdleActivity.gossip]!;
          partner.activeBubble = starters[_rng.nextInt(starters.length)];
          partner.bubbleUntilTick = _tick + 150;
        }
      }

      // Real tasks & approvals ALWAYS override idle behavior immediately!
      if (state == _ActorState.working) {
        if (walker.targetNodeId != chairNode) {
          occupied.remove(walker.targetNodeId);
          walker.visitHostId = null;
          walker.strollHopsLeft = 0;
          walker.navigateTo(chairNode, _IdleActivity.slacking);
          occupied.add(chairNode);
        }
      } else if (state == _ActorState.approval ||
          state == _ActorState.waiting) {
        if (walker.targetNodeId != standNode) {
          occupied.remove(walker.targetNodeId);
          walker.visitHostId = null;
          walker.strollHopsLeft = 0;
          walker.navigateTo(standNode, _IdleActivity.stroll);
          occupied.add(standNode);
        }
      } else if (!walker.isMoving && _tick >= walker.nextDecisionTick) {
        occupied.remove(walker.targetNodeId);
        walker.visitHostId = null;
        walker.visitGreeted = false;
        walker.gossipReplied = false;
        walker.strollHopsLeft = 0;
        _IdleActivity nextAct = _IdleActivity.slacking;
        String dest = chairNode;
        String? customBubble;

        // If someone is waiting to gossip at gossip_left, 60% chance to join!
        final soloGossip =
            occupied.contains('gossip_left') &&
            !occupied.contains('gossip_right');
        // If someone is already playing foosball solo, 55% chance to join 1v1!
        final soloTop =
            occupied.contains('foosball_top') &&
            !occupied.contains('foosball_bot');
        final soloBot =
            occupied.contains('foosball_bot') &&
            !occupied.contains('foosball_top');
        if (soloGossip && _rng.nextInt(100) < 60) {
          nextAct = _IdleActivity.gossip;
          dest = 'gossip_right';
          customBubble = isZh ? '细说细说！' : 'Tell me more!';
        } else if ((soloTop || soloBot) && _rng.nextInt(100) < 55) {
          nextAct = _IdleActivity.foosball;
          dest = soloTop ? 'foosball_bot' : 'foosball_top';
          customBubble = isZh ? '我来凑一局！' : 'Count me in!';
        } else {
          final roll = _rng.nextInt(100);
          if (roll < 14) {
            nextAct = _IdleActivity.slacking;
            dest = chairNode;
          } else if (roll < 28) {
            // Nap at own desk or on the lounge sofa!
            final sofaSpot = _rng.nextBool()
                ? pickFree(['sofa_0', 'sofa_1', 'sofa_2'])
                : null;
            nextAct = _IdleActivity.nap;
            dest = sofaSpot ?? chairNode;
          } else if (roll < 40) {
            final spot = pickFree(['gossip_left', 'gossip_right']);
            if (spot != null) {
              nextAct = _IdleActivity.gossip;
              dest = spot;
            }
          } else if (roll < 52) {
            final spot = pickFree(['wc_door']);
            if (spot != null) {
              nextAct = _IdleActivity.restroom;
              dest = spot;
            }
          } else if (roll < 64) {
            const scenic = [
              'spine_top',
              'spine_lower',
              'lounge_hub',
              'stroll_a',
              'stroll_b',
              'stroll_c',
              'front_door',
              'walkway_mid',
            ];
            final pool = scenic.where((s) => !occupied.contains(s)).toList();
            if (pool.isNotEmpty) {
              nextAct = _IdleActivity.stroll;
              dest = pool[_rng.nextInt(pool.length)];
              walker.strollHopsLeft = 1 + _rng.nextInt(2);
            }
          } else if (roll < 74) {
            final spot = pickFree(['coffee_0', 'coffee_1', 'coffee_2']);
            if (spot != null) {
              nextAct = _IdleActivity.coffee;
              dest = spot;
            }
          } else if (roll < 82) {
            final spot = pickFree(['water_cooler']);
            if (spot != null) {
              nextAct = _IdleActivity.water;
              dest = spot;
            }
          } else if (roll < 89) {
            final spot = pickFree(['foosball_top', 'foosball_bot']);
            if (spot != null) {
              nextAct = _IdleActivity.foosball;
              dest = spot;
            }
          } else if (roll < 95) {
            for (var j = 0; j < count; j++) {
              if (j == i) continue;
              final hostId = statuses[j].agent.name;
              final hostWalker = _walkers[hostId];
              final hostStand = 'desk${j}_stand';
              if (hostWalker != null &&
                  !hostWalker.isMoving &&
                  hostWalker.targetNodeId == 'desk${j}_chair' &&
                  !occupied.contains(hostStand)) {
                nextAct = _IdleActivity.visit;
                dest = hostStand;
                walker.visitHostId = hostId;
                break;
              }
            }
          } else {
            final spot = pickFree(['mart_door']);
            if (spot != null) {
              nextAct = _IdleActivity.mart;
              dest = spot;
            }
          }
        }

        walker.navigateTo(dest, nextAct);
        occupied.add(dest);
        final list = bubbleBank[nextAct]!;
        walker.activeBubble = customBubble ?? list[_rng.nextInt(list.length)];
        walker.bubbleUntilTick = _tick + 180;
        walker.nextDecisionTick = switch (nextAct) {
          _IdleActivity.stroll => _tick + 60 + _rng.nextInt(80),
          _IdleActivity.restroom => _tick + 180 + _rng.nextInt(140),
          _IdleActivity.gossip ||
          _IdleActivity.water ||
          _IdleActivity.visit => _tick + 200 + _rng.nextInt(180),
          _IdleActivity.mart ||
          _IdleActivity.coffee => _tick + 240 + _rng.nextInt(260),
          _ => _tick + _nextStayTicks(),
        };
      }

      String? bubble;
      if (state == _ActorState.approval && !walker.isMoving) {
        bubble = S.of(context, 'officeNeedsApproval');
      } else if (state == _ActorState.waiting && !walker.isMoving) {
        bubble = S.of(context, 'officeWaitingInput');
      } else if (state == _ActorState.working && !walker.isMoving) {
        final title = status.session?.title.trim() ?? '';
        bubble = title.isNotEmpty
            ? (title.length > 16 ? '${title.substring(0, 16)}…' : title)
            : S.of(context, 'officeWorking');
      } else if (state == _ActorState.idle &&
          !walker.isMoving &&
          _tick < walker.bubbleUntilTick) {
        bubble = walker.activeBubble;
      }

      actors.add(
        _OfficeActor(
          spriteKey: _spriteKeyFor(agent.name),
          monitorX: monitorCoords[i].$1,
          monitorY: monitorCoords[i].$2,
          walker: walker,
          status: status,
          bubble: bubble,
        ),
      );
    }

    return actors;
  }

  String _statusLabel(BuildContext context, _ActorState state) =>
      S.of(context, switch (state) {
        _ActorState.idle => 'officeIdle',
        _ActorState.working => 'officeWorking',
        _ActorState.waiting => 'officeWaitingInput',
        _ActorState.approval => 'officeNeedsApproval',
      });

  void _openAgent(_OfficeAgentStatus status) {
    if (status.requests.length > 1) {
      _showRequests(status.requests);
    } else if (status.requests.isNotEmpty) {
      widget.onOpenApproval(status.requests.single);
    } else if (status.session != null && status.state != _ActorState.idle) {
      widget.onOpenSession(status.session!);
    } else {
      widget.onOpenAgent(status.agent.name);
    }
  }

  Future<void> _showRequests(List<Json> requests) async {
    final sessions = {
      for (final session in widget.bootstrap?.sessions ?? <Session>[])
        session.id: session,
    };
    final selected = await showModalBottomSheet<Json>(
      context: context,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final request in requests)
              ListTile(
                leading: Icon(
                  request['kind'] == 'question'
                      ? Icons.chat_bubble_outline
                      : Icons.pending_actions,
                ),
                title: Text(
                  request['session_title']?.toString() ??
                      sessions[request['session_id']]?.title ??
                      S.of(
                        sheet,
                        request['kind'] == 'question'
                            ? 'officeWaitingInput'
                            : 'officeNeedsApproval',
                      ),
                ),
                subtitle: Text(
                  [request['tool_name'], request['created_at']]
                      .whereType<String>()
                      .where((value) => value.isNotEmpty)
                      .join(' · '),
                ),
                onTap: () => Navigator.pop(sheet, request),
              ),
          ],
        ),
      ),
    );
    if (mounted && selected != null) widget.onOpenApproval(selected);
  }

  Future<void> _showOtherAgents(List<_OfficeAgentStatus> statuses) async {
    final selected = await showModalBottomSheet<_OfficeAgentStatus>(
      context: context,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final status in statuses)
              ListTile(
                leading: RymeshTheme.agentGlyph(
                  sheet,
                  status.agent.name,
                  size: 32,
                ),
                title: Text(status.agent.label),
                subtitle: Text(_statusLabel(sheet, status.state)),
                onTap: () => Navigator.pop(sheet, status),
              ),
          ],
        ),
      ),
    );
    if (mounted && selected != null) _openAgent(selected);
  }

  Future<void> _showSessionsSheet(
    String heading,
    List<Session> sessions, {
    String? subtitleOverride,
  }) async {
    final selected = await showModalBottomSheet<Session>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
              child: Text(
                heading,
                style: Theme.of(sheet).textTheme.titleSmall
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final session in sessions)
                    ListTile(
                      leading: RymeshTheme.agentGlyph(
                        sheet,
                        session.agent,
                        size: 30,
                      ),
                      title: Text(
                        session.title.isEmpty
                            ? S.of(sheet, 'new')
                            : session.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        subtitleOverride ?? session.agent,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => Navigator.pop(sheet, session),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (mounted && selected != null) widget.onOpenSession(selected);
  }

  void _tapBoss(int runningCount, int waitingCount, int approvalCount) {
    final isZh = Localizations.localeOf(context).languageCode == 'zh';
    final String line;
    if (approvalCount > 0) {
      line = isZh
          ? '有 $approvalCount 条待审批，记得看看～'
          : '$approvalCount approval(s) waiting!';
    } else if (waitingCount > 0) {
      line = isZh
          ? '有 $waitingCount 个对话在等你回复'
          : '$waitingCount chat(s) waiting on you';
    } else if (runningCount > 0) {
      line = isZh
          ? '$runningCount 个任务正在推进，稳！'
          : '$runningCount task(s) running smoothly!';
    } else {
      final quips = isZh
          ? const ['全员摸鱼中，随时发活！', '今天也很太平～', '喝口茶，有活随时喊他们']
          : const [
              'Everyone is on standby!',
              'All quiet on the floor…',
              'Ready whenever you are!',
            ];
      line = quips[_rng.nextInt(quips.length)];
    }
    _boss.activeBubble = line;
    _boss.bubbleUntilTick = _tick + 110;
    _tickNotifier.value++;
  }

  static String _shortName(String agentName, String label) =>
      switch (agentName) {
        'codex' => 'Codex',
        'claude' => 'Claude',
        'agy' => 'Agy',
        'hermes' => 'Hermes',
        _ => label,
      };

  static Color _statusDotColor(_ActorState state) => switch (state) {
    _ActorState.working => const Color(0xFF34D399),
    _ActorState.approval => const Color(0xFFF59E0B),
    _ActorState.waiting => const Color(0xFFA78BFA),
    _ActorState.idle => const Color(0xFF94A3B8),
  };

  static const _monitorCoords = [
    (0.228, 0.398),
    (0.772, 0.398),
    (0.228, 0.492),
    (0.772, 0.492),
  ];

  @override
  Widget build(BuildContext context) {
    final b = widget.bootstrap;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final requests =
        b?.permissions
            .where((request) => request['status'] == 'pending')
            .toList() ??
        const <Json>[];
    final approvals = requests
        .where((request) => request['kind'] != 'question')
        .toList();
    final statuses = b == null
        ? const <_OfficeAgentStatus>[]
        : _agentStatuses(b, requests);
    final sessionsById = {
      for (final s in b?.sessions ?? const <Session>[]) s.id: s,
    };
    final runningSessionIds = {
      for (final task in b?.tasks ?? const <Task>[])
        if (task.status == 'running') task.sessionId,
    };
    final runningSessions = [
      for (final id in runningSessionIds)
        if (sessionsById[id] != null) sessionsById[id]!,
    ];
    // The lead of a working group counts as running so the boss keeps typing.
    final groupLeadRunning = [
      for (final group in b?.groups ?? const <Group>[])
        if (group.phase != 'paused' &&
            group.phase != 'done' &&
            group.member(group.host)?.state == 'running')
          group,
    ].length;
    final runningCount =
        (b?.tasks.where((task) => task.status == 'running').length ?? 0) +
        groupLeadRunning;
    final approvalSessions = approvals
        .map((request) => request['session_id'])
        .toSet();
    final waitingSessionIds = {
      for (final task in b?.tasks ?? <Task>[])
        if (task.status == 'waiting_input' &&
            !approvalSessions.contains(task.sessionId))
          task.sessionId,
      for (final request in requests)
        if (request['kind'] == 'question') request['session_id'],
    };
    final waitingSessionsList = [
      for (final id in waitingSessionIds)
        if (sessionsById[id] != null) sessionsById[id]!,
    ];
    final recentSessions = [...(b?.sessions ?? const <Session>[])]
      ..sort((x, y) => y.updatedAt.compareTo(x.updatedAt));
    final deskCount = math.min(statuses.length, _monitorCoords.length);

    return LayoutBuilder(
      key: const Key('office-canvas'),
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        final scene = _OfficeSceneLayout(
          Rect.fromLTRB(
            0,
            widget.topInset.clamp(0.0, size.height),
            size.width,
            math.max(
              widget.topInset.clamp(0.0, size.height),
              size.height - widget.bottomInset,
            ),
          ),
        );
        final spriteH = math.min(size.width * 0.125, scene.rect.height * 0.10);
        final spriteW = spriteH * (160.0 / 192.0);
        final p = (size.width / 160).clamp(1.8, 3.6);
        final pt = scene.point;
        final deskRects = <Rect>[
          for (var i = 0; i < deskCount; i++)
            Rect.fromCenter(
              center: pt(_monitorCoords[i].$1, _monitorCoords[i].$2 - 0.023),
              width: size.width * 0.24,
              height: 30,
            ),
        ];

        return Stack(
          fit: StackFit.expand,
          children: [
            RepaintBoundary(
              child: Stack(
                fit: StackFit.expand,
                children: scene.backdrop(size, dark),
              ),
            ),
            ValueListenableBuilder<int>(
              valueListenable: _tickNotifier,
              builder: (context, tick, _) {
                final actors = _buildActors(context, statuses);
                final sprites = <_RenderedSprite>[];
                final alerts = <(Offset, _ActorState)>[];
                final bubbles = <(Offset, String, bool)>[];
                final particles = <(Offset, String, Color, double)>[];
                final isZh =
                    Localizations.localeOf(context).languageCode == 'zh';

                // Boss character (at desk, whiteboard, bookshelf, tea, or patrol!)
                final bossSeated =
                    !_boss.isMoving && _boss.activity == _BossActivity.desk;
                final bossBob = _boss.isMoving && (_boss.walkSteps % 4 < 2)
                    ? -p * 0.85
                    : 0.0;
                final bossCenter = pt(
                  _boss.pos.dx,
                  _boss.pos.dy,
                ).translate(0, (bossSeated ? -spriteH * 0.16 : 0) + bossBob);
                final String bossPose;
                final bool bossShadow;
                if (_boss.isMoving) {
                  final stepFrame = (_boss.walkSteps ~/ 4) % 2;
                  bossPose = _boss.facingBack
                      ? 'back_$stepFrame'
                      : 'front_$stepFrame';
                  bossShadow = true;
                } else if (_boss.activity == _BossActivity.desk) {
                  final bossStep = widget.nodeOnline && runningCount > 0
                      ? (tick ~/ 8) % 2
                      : 0;
                  bossPose = 'back_$bossStep';
                  bossShadow = false;
                } else if (_boss.activity == _BossActivity.whiteboard ||
                    _boss.activity == _BossActivity.bookshelf) {
                  bossPose = 'back_${(tick ~/ 14) % 2}';
                  bossShadow = true;
                } else {
                  bossPose = 'front_0';
                  bossShadow = _boss.activity == _BossActivity.patrol;
                }
                sprites.add(
                  _RenderedSprite(
                    asset: 'assets/office/sprites/boss_$bossPose.png',
                    center: bossCenter,
                    width: spriteW,
                    height: spriteH,
                    showShadow: bossShadow,
                    chair: bossSeated ? _boss.pos : null,
                  ),
                );
                if (tick < _boss.bubbleUntilTick &&
                    _boss.activeBubble != null) {
                  bubbles.add((
                    bossCenter.translate(0, -spriteH * 0.56),
                    '${isZh ? '老板' : 'Boss'} · ${_boss.activeBubble!}',
                    false,
                  ));
                }

                var foosballArrived = 0;
                var coffeeActive = false;
                var restroomOccupied = false;

                for (var i = 0; i < actors.length; i++) {
                  final actor = actors[i];
                  final walker = actor.walker;
                  var charCenter = pt(walker.pos.dx, walker.pos.dy);
                  final String pose;
                  final bool showShadow;
                  var insideRestroom = false;

                  final isDeskChair = walker.targetNodeId.endsWith('_chair');
                  final seated =
                      !walker.isMoving &&
                      (actor.state == _ActorState.working ||
                          (actor.state == _ActorState.idle &&
                              (walker.activity == _IdleActivity.slacking ||
                                  (walker.activity == _IdleActivity.nap &&
                                      isDeskChair))));
                  if (seated) {
                    charCenter = charCenter.translate(0, -spriteH * 0.16);
                  }

                  if (walker.isMoving) {
                    final stepFrame = (walker.walkSteps ~/ 4) % 2;
                    final walkBob = (walker.walkSteps % 4 < 2) ? -p * 0.9 : 0.0;
                    charCenter = charCenter.translate(0, walkBob);
                    pose = walker.facingBack
                        ? 'back_$stepFrame'
                        : 'front_$stepFrame';
                    showShadow = true;
                  } else if (actor.state == _ActorState.working) {
                    final sway = ((tick ~/ 6 + i) % 2 == 0)
                        ? -p * 0.25
                        : p * 0.25;
                    charCenter = charCenter.translate(sway, 0);
                    pose = 'back_${(tick ~/ 5 + i) % 2}';
                    showShadow = false;
                    // Gentle floating code symbols above working agents
                    final phase = ((tick + i * 19) % 44) / 44.0;
                    final sym = (tick ~/ 44 + i).isEven ? '</>' : '{}';
                    particles.add((
                      charCenter.translate(
                        math.sin(phase * math.pi * 2) * p * 1.4,
                        -spriteH * 0.45 - phase * p * 6.5,
                      ),
                      sym,
                      const Color(0xFF10B981),
                      (1.0 - phase).clamp(0.0, 0.85),
                    ));
                  } else if (actor.state == _ActorState.approval) {
                    final bounce = ((tick ~/ 6) % 2 == 0) ? -p * 1.4 : 0.0;
                    charCenter = charCenter.translate(0, bounce);
                    pose = 'front_1';
                    showShadow = true;
                  } else if (actor.state == _ActorState.waiting) {
                    final idleBob = ((tick ~/ 16 + i) % 2 == 0)
                        ? 0.0
                        : -p * 0.4;
                    charCenter = charCenter.translate(0, idleBob);
                    pose = 'front_0';
                    showShadow = true;
                  } else {
                    switch (walker.activity) {
                      case _IdleActivity.sofa:
                      case _IdleActivity.nap:
                        final chillBob = ((tick ~/ 20 + i) % 2 == 0)
                            ? 0.0
                            : -p * 0.55;
                        charCenter = charCenter.translate(0, chillBob);
                        pose = isDeskChair ? 'back_0' : 'front_0';
                        showShadow = false;
                        // Floating Zzz while napping on sofa or desk
                        final phase = ((tick + i * 23) % 48) / 48.0;
                        particles.add((
                          charCenter.translate(
                            spriteW * 0.22 + phase * p * 2.6,
                            -spriteH * 0.36 - phase * p * 6.5,
                          ),
                          phase < 0.5 ? 'z' : 'Z',
                          const Color(0xFF6366F1),
                          (1.0 - phase).clamp(0.0, 0.88),
                        ));
                      case _IdleActivity.gossip:
                        final isLeft = walker.targetNodeId == 'gossip_left';
                        final leanX = isLeft ? p * 0.65 : -p * 0.65;
                        final talkBob = ((tick ~/ 9 + i) % 2 == 0)
                            ? 0.0
                            : -p * 0.45;
                        charCenter = charCenter.translate(leanX, talkBob);
                        pose = 'front_${(tick ~/ 12 + i) % 2}';
                        showShadow = true;
                        final phase = ((tick + i * 17) % 42) / 42.0;
                        particles.add((
                          charCenter.translate(
                            isLeft ? spriteW * 0.28 : -spriteW * 0.28,
                            -spriteH * 0.38 - phase * p * 4.5,
                          ),
                          '…',
                          const Color(0xFFEC4899),
                          (1.0 - phase).clamp(0.0, 0.85),
                        ));
                      case _IdleActivity.restroom:
                        restroomOccupied = true;
                        insideRestroom = true;
                        pose = 'back_0';
                        showShadow = false;
                      case _IdleActivity.foosball:
                        foosballArrived++;
                        final isTop = walker.targetNodeId == 'foosball_top';
                        final jitter = ((tick ~/ 6 + i) % 2 == 0)
                            ? -p * 0.8
                            : p * 0.8;
                        charCenter = charCenter.translate(
                          isTop ? jitter : -jitter,
                          0,
                        );
                        pose = isTop
                            ? 'front_${(tick ~/ 6) % 2}'
                            : 'back_${(tick ~/ 6) % 2}';
                        showShadow = true;
                      case _IdleActivity.slacking:
                        final startled = tick < walker.startledUntilTick;
                        if (startled) {
                          final jump = ((tick ~/ 3) % 2 == 0) ? -p * 1.1 : 0.0;
                          charCenter = charCenter.translate(0, jump);
                          pose = 'back_${(tick ~/ 3) % 2}';
                        } else {
                          pose = 'back_${(tick ~/ 8 + i) % 2}';
                          final phase = ((tick + i * 29) % 56) / 56.0;
                          particles.add((
                            charCenter.translate(
                              math.sin(phase * math.pi * 2) * p * 1.8,
                              -spriteH * 0.42 - phase * p * 6.0,
                            ),
                            '♪',
                            const Color(0xFFF59E0B),
                            (1.0 - phase).clamp(0.0, 0.8),
                          ));
                        }
                        showShadow = false;
                      case _IdleActivity.coffee:
                        coffeeActive = true;
                        pose = walker.targetNodeId == 'coffee_1'
                            ? 'front_0'
                            : 'back_0';
                        showShadow = true;
                      case _IdleActivity.water:
                        final sipBob = ((tick ~/ 14 + i) % 2 == 0)
                            ? 0.0
                            : -p * 0.4;
                        charCenter = charCenter.translate(0, sipBob);
                        pose = 'back_0';
                        showShadow = true;
                        final phase = ((tick + i * 17) % 44) / 44.0;
                        particles.add((
                          charCenter.translate(
                            spriteW * 0.18,
                            -spriteH * 0.34 - phase * p * 5.0,
                          ),
                          '°',
                          const Color(0xFF38BDF8),
                          (1.0 - phase).clamp(0.0, 0.85),
                        ));
                      case _IdleActivity.visit:
                        final chatBob = ((tick ~/ 10 + i) % 2 == 0)
                            ? 0.0
                            : -p * 0.45;
                        charCenter = charCenter.translate(0, chatBob);
                        pose = 'front_${(tick ~/ 14) % 2}';
                        showShadow = true;
                      case _IdleActivity.mart:
                        pose = 'back_0';
                        showShadow = true;
                      case _IdleActivity.stroll:
                        pose = 'front_0';
                        showShadow = true;
                    }
                  }

                  if (actor.state == _ActorState.approval ||
                      actor.state == _ActorState.waiting) {
                    alerts.add((
                      charCenter.translate(spriteW * 0.27, -spriteH * 0.33),
                      actor.state,
                    ));
                  }
                  if (!insideRestroom) {
                    sprites.add(
                      _RenderedSprite(
                        asset:
                            'assets/office/sprites/${actor.spriteKey}_$pose.png',
                        center: charCenter,
                        width: spriteW,
                        height: spriteH,
                        showShadow: showShadow,
                        actor: actor,
                        chair: seated ? walker.pos : null,
                      ),
                    );
                  }

                  if (actor.bubble != null && actor.bubble!.isNotEmpty) {
                    final bubblePos = insideRestroom
                        ? pt(0.656, 0.580)
                        : charCenter.translate(0, -spriteH * 0.56);
                    bubbles.add((
                      bubblePos,
                      '${_shortName(actor.agentName, actor.label)} · ${actor.bubble!}',
                      actor.state == _ActorState.approval,
                    ));
                  }
                }

                sprites.sort((a, b) => a.center.dy.compareTo(b.center.dy));

                return Stack(
                  fit: StackFit.expand,
                  children: [
                    CustomPaint(
                      size: size,
                      painter: _OfficeUnderlayPainter(
                        scene: scene,
                        tick: tick,
                        dark: dark,
                        nodeOnline: widget.nodeOnline,
                        runningCount: runningCount,
                        actors: actors,
                        foosballActive: foosballArrived > 0,
                        coffeeActive: coffeeActive,
                        restroomOccupied: restroomOccupied,
                      ),
                    ),
                    for (final s in sprites) ...[
                      if (s.showShadow)
                        Positioned(
                          left: s.center.dx - s.width * 0.34,
                          top: s.center.dy + s.height * 0.38,
                          width: s.width * 0.68,
                          height: s.height * 0.14,
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.28),
                                borderRadius: BorderRadius.circular(99),
                              ),
                            ),
                          ),
                        ),
                      Positioned.fromRect(
                        rect: Rect.fromCenter(
                          center: s.center,
                          width: s.width,
                          height: s.height,
                        ),
                        child: _sprite(
                          s,
                          onTapBoss: () => _tapBoss(
                            runningCount,
                            waitingSessionIds.length,
                            approvals.length,
                          ),
                        ),
                      ),
                      if (s.chair case final chair?)
                        scene.chairBack(chair, dark),
                    ],
                    IgnorePointer(
                      child: CustomPaint(
                        size: size,
                        painter: _OfficeHudPainter(
                          imageRect: scene.rect,
                          dark: dark,
                          alerts: alerts,
                          bubbles: bubbles,
                          particles: particles,
                          deskLabels: [
                            for (final rect in deskRects.reversed)
                              Rect.fromCenter(
                                center: rect.center,
                                width: rect.width,
                                height: 20,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
            for (var i = 0; i < deskCount; i++)
              Positioned.fromRect(
                rect: deskRects[i],
                child: RepaintBoundary(
                  child: Semantics(
                    button: true,
                    label:
                        '${statuses[i].agent.label}, ${_statusLabel(context, statuses[i].state)}',
                    excludeSemantics: true,
                    child: GestureDetector(
                      key: ValueKey('office-desk-${statuses[i].agent.name}'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _openAgent(statuses[i]),
                      child: _nameplate(
                        statuses[i].agent.label,
                        statuses[i].state,
                        dark,
                      ),
                    ),
                    onTap: () => _openAgent(statuses[i]),
                  ),
                ),
              ),
            Positioned(
              top: math.max(0, widget.topInset - 44),
              left: 12,
              right: 12,
              height: 40,
              child: RepaintBoundary(
                child: _officeStats(
                  context,
                  runningCount,
                  waitingSessionIds.length,
                  b?.sessions.length ?? 0,
                  approvals,
                  statuses.skip(deskCount).toList(),
                  onTapRunning: runningSessions.isEmpty
                      ? null
                      : () => _showSessionsSheet(
                          S.of(context, 'officeTasks'),
                          runningSessions,
                          subtitleOverride: S.of(context, 'officeWorking'),
                        ),
                  onTapWaiting: waitingSessionsList.isEmpty
                      ? null
                      : () => _showSessionsSheet(
                          S.of(context, 'officeWaiting'),
                          waitingSessionsList,
                          subtitleOverride: S.of(context, 'officeWaitingInput'),
                        ),
                  onTapSessions: recentSessions.isEmpty
                      ? null
                      : () => _showSessionsSheet(
                          S.of(context, 'officeSessions'),
                          recentSessions.take(15).toList(),
                        ),
                ),
              ),
            ),
            if (widget.loading && b == null)
              const Center(child: CircularProgressIndicator()),
          ],
        );
      },
    );
  }

  String _actorLabel(BuildContext context, _OfficeActor actor) =>
      '${actor.label}, ${_statusLabel(context, actor.state)}';

  Widget _sprite(_RenderedSprite sprite, {VoidCallback? onTapBoss}) {
    final image = Image.asset(
      sprite.asset,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.none,
      gaplessPlayback: true,
      excludeFromSemantics: true,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    );
    final actor = sprite.actor;
    if (actor == null) {
      if (onTapBoss == null) return IgnorePointer(child: image);
      return GestureDetector(
        key: const Key('office-actor-boss'),
        behavior: HitTestBehavior.opaque,
        onTap: onTapBoss,
        child: image,
      );
    }
    return Semantics(
      label: _actorLabel(context, actor),
      button: true,
      child: GestureDetector(
        key: ValueKey('office-actor-${actor.agentName}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => _openAgent(actor.status),
        child: image,
      ),
    );
  }

  Widget _nameplate(String label, _ActorState state, bool dark) => Center(
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: dark ? const Color(0xE8222A36) : const Color(0xEEFFF9EC),
        border: Border.all(
          color: dark ? const Color(0xFF72839C) : const Color(0xFF7A5A3E),
          width: 0.9,
        ),
        borderRadius: BorderRadius.circular(4),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.14),
            blurRadius: 2,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 5,
            height: 5,
            decoration: BoxDecoration(
              color: _statusDotColor(state),
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 3.5),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 9.5,
                height: 1.2,
                fontWeight: FontWeight.w700,
                color: dark ? const Color(0xFFF4F7FA) : const Color(0xFF36281E),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _officeStats(
    BuildContext context,
    int running,
    int waiting,
    int sessions,
    List<Json> approvals,
    List<_OfficeAgentStatus> otherAgents, {
    VoidCallback? onTapRunning,
    VoidCallback? onTapWaiting,
    VoidCallback? onTapSessions,
  }) {
    final divider = VerticalDivider(
      width: 1,
      thickness: 0.7,
      indent: 10,
      endIndent: 10,
      color: Colors.white.withValues(alpha: 0.18),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(100),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: Material(
          type: MaterialType.transparency,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(100),
              gradient: const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xA4222A36), Color(0x88161C26)],
              ),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.24),
                width: 0.9,
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _stat(
                    context,
                    'officeTasks',
                    running,
                    statKey: const Key('office-running'),
                    accent: running > 0 ? const Color(0xFF6EE7B7) : null,
                    onTap: onTapRunning,
                  ),
                ),
                divider,
                Expanded(
                  child: _stat(
                    context,
                    'officeWaiting',
                    waiting,
                    statKey: const Key('office-waiting'),
                    accent: waiting > 0 ? const Color(0xFFC4B5FD) : null,
                    onTap: onTapWaiting,
                  ),
                ),
                divider,
                Expanded(
                  child: _stat(
                    context,
                    'officeApprovals',
                    approvals.length,
                    statKey: const Key('office-approvals'),
                    accent: approvals.isNotEmpty
                        ? const Color(0xFFFBBF24)
                        : null,
                    onTap: approvals.isEmpty
                        ? null
                        : () => _showRequests(approvals),
                  ),
                ),
                divider,
                Expanded(
                  child: _stat(
                    context,
                    'officeSessions',
                    sessions,
                    statKey: const Key('office-sessions'),
                    onTap: onTapSessions,
                  ),
                ),
                if (otherAgents.isNotEmpty) ...[
                  divider,
                  SizedBox(
                    width: 44,
                    child: IconButton(
                      key: const Key('office-other-agents'),
                      padding: EdgeInsets.zero,
                      onPressed: () => _showOtherAgents(otherAgents),
                      tooltip: S.of(context, 'officeOtherAgents'),
                      icon: Text(
                        '+${otherAgents.length}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF93C5FD),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _stat(
    BuildContext context,
    String label,
    int count, {
    Key? statKey,
    Color? accent,
    VoidCallback? onTap,
  }) {
    final value = '${S.of(context, label)} $count';
    final text = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Text(
        value,
        textAlign: TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: accent ?? Colors.white.withValues(alpha: 0.92),
        ),
      ),
    );
    if (onTap == null) return Center(child: text);
    return InkWell(
      key: statKey,
      onTap: onTap,
      child: Center(child: text),
    );
  }
}

class _OfficeSceneLayout {
  const _OfficeSceneLayout(this.rect);

  final Rect rect;
  static const _asset = 'assets/office/office_a_day.jpg';
  static const _sourceY = [0.0, 0.28, 0.38, 0.59, 0.75, 1.0];
  static const _screenY = [0.0, 0.20, 0.29, 0.61, 0.80, 1.0];

  Offset point(double x, double y) {
    var band = 0;
    while (band < _sourceY.length - 2 && y > _sourceY[band + 1]) {
      band++;
    }
    final fraction =
        (y - _sourceY[band]) / (_sourceY[band + 1] - _sourceY[band]);
    final mappedY =
        _screenY[band] + fraction * (_screenY[band + 1] - _screenY[band]);
    return Offset(rect.left + x * rect.width, rect.top + mappedY * rect.height);
  }

  List<Widget> backdrop(Size size, bool dark) => [
    if (rect.top > 0)
      Positioned(
        left: 0,
        top: 0,
        right: 0,
        height: rect.top + 2,
        child: IgnorePointer(
          child: CustomPaint(painter: _TopGrassPainter(dark: dark)),
        ),
      ),
    for (var i = 0; i < _sourceY.length - 1; i++)
      _slice(
        Rect.fromLTRB(0, _sourceY[i], 1, _sourceY[i + 1]),
        Rect.fromPoints(point(0, _sourceY[i]), point(1, _sourceY[i + 1])),
        dark,
        overlapBottom: true,
      ),
    _slice(
      const Rect.fromLTRB(0, 0.99, 1, 1),
      Rect.fromLTRB(0, rect.bottom, size.width, size.height),
      dark,
    ),
    if (dark)
      IgnorePointer(child: CustomPaint(painter: _OfficeLightsPainter(this))),
  ];

  Widget chairBack(Offset chair, bool dark) {
    final source = Rect.fromLTRB(
      chair.dx - 0.023,
      chair.dy - 0.014,
      chair.dx + 0.023,
      chair.dy + 0.001,
    );
    return _slice(
      source,
      Rect.fromPoints(
        point(source.left, source.top),
        point(source.right, source.bottom),
      ),
      dark,
      radius: rect.width * 0.008,
    );
  }

  Widget _slice(
    Rect source,
    Rect target,
    bool dark, {
    double radius = 0,
    bool overlapBottom = false,
  }) {
    final width = target.width / source.width;
    final height = target.height / source.height;
    return Positioned.fromRect(
      rect: overlapBottom
          ? Rect.fromLTRB(
              target.left,
              target.top,
              target.right,
              target.bottom + 1,
            )
          : target,
      child: IgnorePointer(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          clipBehavior: radius == 0 ? Clip.hardEdge : Clip.antiAlias,
          child: Stack(
            children: [
              Positioned(
                left: -source.left * width,
                top: -source.top * height,
                width: width,
                height: height,
                child: Image.asset(
                  _asset,
                  fit: BoxFit.fill,
                  filterQuality: FilterQuality.none,
                  excludeFromSemantics: true,
                  color: dark ? const Color(0xFF697C9C) : null,
                  colorBlendMode: BlendMode.multiply,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OfficeLightsPainter extends CustomPainter {
  const _OfficeLightsPainter(this.scene);

  final _OfficeSceneLayout scene;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (x, y, radius, color) in const [
      (0.716, 0.108, 0.08, Color(0xB0FFE0A2)),
      (0.763, 0.115, 0.09, Color(0x704EBEE5)),
      (0.751, 0.172, 0.12, Color(0x456EEEDC)),
      (0.826, 0.894, 0.17, Color(0x90FFC978)),
    ]) {
      final center = scene.point(x, y);
      final spread = scene.rect.width * radius;
      final bounds = Rect.fromCircle(center: center, radius: spread);
      canvas.drawCircle(
        center,
        spread,
        Paint()
          ..shader = RadialGradient(colors: [color, color.withValues(alpha: 0)])
              .createShader(bounds),
      );
    }
  }

  @override
  bool shouldRepaint(_OfficeLightsPainter oldDelegate) =>
      oldDelegate.scene.rect != scene.rect;
}

class _OfficeUnderlayPainter extends CustomPainter {
  _OfficeUnderlayPainter({
    required this.scene,
    required this.tick,
    required this.dark,
    required this.nodeOnline,
    required this.runningCount,
    required this.actors,
    required this.foosballActive,
    required this.coffeeActive,
    required this.restroomOccupied,
  });

  final _OfficeSceneLayout scene;
  final int tick;
  final bool dark;
  final bool nodeOnline;
  final int runningCount;
  final List<_OfficeActor> actors;
  final bool foosballActive;
  final bool coffeeActive;
  final bool restroomOccupied;

  Offset _pt(double x, double y) => scene.point(x, y);

  @override
  void paint(Canvas canvas, Size size) {
    final p = (scene.rect.width / 160).clamp(1.8, 3.6);

    // Boss whiteboard pixel chart decoration so it feels alive without cramped text.
    _drawWhiteboardArt(canvas);
    // Pixel-art WC door on the lounge upper-right wall.
    _drawRestroomDoor(canvas);

    // Boss monitor glow
    _drawMonitorGlow(
      canvas,
      _pt(0.754, 0.172),
      scene.rect.width * 0.072,
      (_pt(0, 0.183).dy - _pt(0, 0.161).dy),
      nodeOnline
          ? (runningCount > 0
                ? const Color(0xFF66F2C2)
                : const Color(0xFF9EE4FF))
          : const Color(0xFF343A42),
      active: nodeOnline,
    );

    for (final actor in actors) {
      final monCenter = _pt(actor.monitorX, actor.monitorY);
      final arrived = !actor.walker.isMoving;
      final isSlacking =
          arrived &&
          actor.state == _ActorState.idle &&
          actor.walker.activity == _IdleActivity.slacking;
      final isWorking = arrived && actor.state == _ActorState.working;
      final isApproval = arrived && actor.state == _ActorState.approval;
      final isWaiting = arrived && actor.state == _ActorState.waiting;

      final screenColor = isWorking
          ? const Color(0xFF66D9E8)
          : isApproval
          ? const Color(0xFFFFB74D)
          : isWaiting
          ? const Color(0xFFB4A8FA)
          : isSlacking
          ? const Color(0xFF9EE4FF)
          : const Color(0xFF424B54);

      _drawMonitorGlow(
        canvas,
        monCenter,
        scene.rect.width * 0.068,
        _pt(0, actor.monitorY + 0.010).dy - _pt(0, actor.monitorY - 0.010).dy,
        screenColor,
        active: isWorking || isApproval || isWaiting || isSlacking,
      );
    }

    if (foosballActive) {
      final bx = 0.280 + math.sin(tick * 0.24) * 0.045;
      final by = 0.694 + math.cos(tick * 0.34) * 0.011;
      final ball = _pt(bx, by);
      canvas.drawCircle(ball, p * 1.35, Paint()..color = Colors.white);
      canvas.drawCircle(
        ball,
        p * 1.35,
        Paint()
          ..color = const Color(0xFF231F20)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.9,
      );
    }

    if (coffeeActive) {
      final base = _pt(0.305, 0.594);
      for (var k = 0; k < 2; k++) {
        final dy = (((tick ~/ 3) + k * 4) % 8) * p * 0.7;
        final dx = math.sin(((tick ~/ 3) + k * 3) * 0.5) * p * 0.8;
        final alpha = (1.0 - dy / (p * 6)).clamp(0.15, 0.75);
        canvas.drawRect(
          Rect.fromCenter(
            center: base.translate(dx, -dy),
            width: p * 1.2,
            height: p * 1.2,
          ),
          Paint()..color = Colors.white.withValues(alpha: alpha),
        );
      }
    }
  }

  void _drawRestroomDoor(Canvas canvas) {
    final tl = _pt(0.626, 0.576);
    final br = _pt(0.686, 0.620);
    final rect = Rect.fromPoints(tl, br);
    final w = rect.width;
    final h = rect.height;
    if (w < 10 || h < 10) return;

    final frameColor = dark ? const Color(0xFF47372E) : const Color(0xFF6B4C35);
    final doorColor = dark ? const Color(0xFF69503E) : const Color(0xFFA67852);
    final panelColor = dark ? const Color(0xFF564132) : const Color(0xFF8C6240);
    final handleColor = dark
        ? const Color(0xFFD6B98C)
        : const Color(0xFFE8C872);

    // Outer wooden frame
    canvas.drawRect(
      rect,
      Paint()
        ..color = frameColor
        ..isAntiAlias = false,
    );
    // Inner door leaf
    final inner = Rect.fromLTRB(
      rect.left + 2,
      rect.top + 2,
      rect.right - 2,
      rect.bottom,
    );
    canvas.drawRect(
      inner,
      Paint()
        ..color = doorColor
        ..isAntiAlias = false,
    );
    // Lower inset panel
    canvas.drawRect(
      Rect.fromLTRB(
        inner.left + 3,
        inner.top + h * 0.52,
        inner.right - 3,
        inner.bottom - 3,
      ),
      Paint()
        ..color = panelColor
        ..isAntiAlias = false,
    );
    // Brass doorknob
    canvas.drawRect(
      Rect.fromLTWH(inner.right - 4.5, inner.top + h * 0.48, 2.2, 2.2),
      Paint()
        ..color = handleColor
        ..isAntiAlias = false,
    );
    // Small WC plaque + occupied/vacant status dot
    final signRect = Rect.fromLTWH(
      inner.left + 2.5,
      inner.top + 2.5,
      inner.width - 5,
      math.max(7.5, h * 0.30),
    );
    canvas.drawRect(
      signRect,
      Paint()
        ..color = dark ? const Color(0xFF263040) : const Color(0xFFF6EFE2)
        ..isAntiAlias = false,
    );
    _drawCenteredText(
      canvas,
      'WC',
      signRect.center,
      fontSize: (w * 0.24).clamp(6.5, 8.5),
      color: dark ? const Color(0xFFE2E8F0) : const Color(0xFF4A3728),
      bold: true,
    );
    // Subtle pixel occupied indicator (only visible while someone is inside)
    if (restroomOccupied) {
      canvas.drawRect(
        Rect.fromCenter(
          center: Offset(rect.right - 3.5, rect.top + 3.5),
          width: 3.2,
          height: 3.2,
        ),
        Paint()
          ..color = const Color(0xFFD9534F)
          ..isAntiAlias = false,
      );
    }
  }

  void _drawWhiteboardArt(Canvas canvas) {
    final tl = _pt(0.418, 0.098);
    final br = _pt(0.582, 0.136);
    final rect = Rect.fromPoints(tl, br);
    final w = rect.width;
    final h = rect.height;
    if (w < 16 || h < 8) return;

    // Pixel unit snapped to match the 16-bit RPG scene grid (no anti-aliased vectors).
    final px = (h / 10.0).clamp(1.2, 2.6);
    double snap(double v) => (v / px).round() * px;

    void block(double x, double y, double bw, double bh, Color color) {
      canvas.drawRect(
        Rect.fromLTWH(snap(x), snap(y), snap(bw), snap(bh)),
        Paint()
          ..color = color
          ..isAntiAlias = false,
      );
    }

    void stickyNote(double x, double y, Color fill, Color edge, Color pin) {
      final nw = px * 4.5;
      final nh = px * 4.2;
      // Subtle 1px drop edge
      block(x + px * 0.5, y + nh - px * 0.4, nw, px * 0.7, edge);
      // Note body
      block(x, y, nw, nh, fill);
      // Tiny pin/tape pixel at top center
      block(x + nw * 0.35, y - px * 0.4, px * 1.4, px * 0.8, pin);
      // Tiny scribbles inside note
      block(
        x + px * 0.8,
        y + px * 1.4,
        nw - px * 1.8,
        px * 0.6,
        edge.withValues(alpha: 0.75),
      );
      block(
        x + px * 0.8,
        y + px * 2.5,
        nw - px * 2.5,
        px * 0.6,
        edge.withValues(alpha: 0.60),
      );
    }

    final a = dark ? 0.78 : 0.94;
    // Left side: 2 retro pastel sticky notes (warm butter yellow & muted sage)
    stickyNote(
      rect.left + w * 0.07,
      rect.top + h * 0.16,
      const Color(0xFFF3E29A).withValues(alpha: a),
      const Color(0xFFBBA35A).withValues(alpha: a),
      const Color(0xFFC26A54).withValues(alpha: a),
    );
    stickyNote(
      rect.left + w * 0.25,
      rect.top + h * 0.26,
      const Color(0xFFC8DEC2).withValues(alpha: a),
      const Color(0xFF8AA882).withValues(alpha: a),
      const Color(0xFF7B8FA6).withValues(alpha: a),
    );

    // Right side: crisp pixel dry-erase marker lines (bullet points + notes)
    final ink = (dark ? const Color(0xFF94A3B8) : const Color(0xFF5A626E))
        .withValues(alpha: dark ? 0.72 : 0.78);
    final accentInk = (dark ? const Color(0xFFD99B66) : const Color(0xFFB86B4B))
        .withValues(alpha: dark ? 0.75 : 0.82);

    final rx = rect.left + w * 0.48;
    // Header underline
    block(rx, rect.top + h * 0.20, w * 0.26, px * 0.85, accentInk);
    // 3 short marker bullet rows
    final lineWidths = [0.40, 0.31, 0.36];
    for (var i = 0; i < 3; i++) {
      final ly = rect.top + h * (0.42 + i * 0.20);
      block(rx, ly, px * 0.9, px * 0.85, accentInk);
      block(rx + px * 1.8, ly, w * lineWidths[i], px * 0.75, ink);
    }
  }

  void _drawMonitorGlow(
    Canvas canvas,
    Offset center,
    double w,
    double h,
    Color color, {
    required bool active,
  }) {
    final rect = Rect.fromCenter(center: center, width: w, height: h);
    if (active) {
      canvas.drawRect(
        rect.inflate(dark ? 4 : 2),
        Paint()
          ..color = color.withValues(alpha: dark ? 0.30 : 0.18)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
      );
    }
    canvas.drawRect(
      rect,
      Paint()..color = color.withValues(alpha: active ? 0.62 : 0.35),
    );
  }

  @override
  bool shouldRepaint(covariant _OfficeUnderlayPainter old) =>
      old.scene.rect != scene.rect ||
      old.tick != tick ||
      old.dark != dark ||
      old.nodeOnline != nodeOnline ||
      old.runningCount != runningCount ||
      old.actors != actors ||
      old.foosballActive != foosballActive ||
      old.coffeeActive != coffeeActive ||
      old.restroomOccupied != restroomOccupied;
}

class _OfficeHudPainter extends CustomPainter {
  _OfficeHudPainter({
    required this.imageRect,
    required this.dark,
    required this.alerts,
    required this.bubbles,
    required this.particles,
    required this.deskLabels,
  });

  final Rect imageRect;
  final bool dark;
  final List<(Offset, _ActorState)> alerts;
  final List<(Offset, String, bool)> bubbles;
  final List<(Offset, String, Color, double)> particles;
  final List<Rect> deskLabels;

  @override
  void paint(Canvas canvas, Size size) {
    final p = (imageRect.width / 160).clamp(1.8, 3.6);
    for (final (pos, glyph, color, alpha) in particles) {
      if (alpha <= 0.05) continue;
      _drawCenteredText(
        canvas,
        glyph,
        pos,
        fontSize: (p * 3.4).clamp(8.5, 11.5),
        color: color.withValues(alpha: alpha),
        bold: true,
      );
    }
    for (final (pos, state) in alerts) {
      final approval = state == _ActorState.approval;
      final badge = Rect.fromCenter(
        center: pos,
        width: p * 5.6,
        height: p * 5.6,
      );
      canvas.drawRect(
        badge,
        Paint()
          ..color = approval
              ? const Color(0xFFE68113)
              : const Color(0xFF6B59B8),
      );
      canvas.drawRect(
        badge,
        Paint()
          ..color = const Color(0xFF5C4636)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
      _drawCenteredText(
        canvas,
        approval ? '!' : '?',
        pos,
        fontSize: (p * 4.2).clamp(11.0, 14.0),
        color: Colors.white,
        bold: true,
      );
    }

    final placedBubbles = <Rect>[];
    for (final (anchor, text, urgent) in bubbles) {
      final middle = imageRect.center.dx;
      final sideMargin = imageRect.width * 0.10;
      final minX = anchor.dx > middle + sideMargin
          ? middle + 3
          : imageRect.left + 8;
      final maxX = anchor.dx < middle - sideMargin
          ? middle - 3
          : imageRect.right - 8;
      final horizontalPadding = p * 5.0;
      final tp =
          TextPainter(
            text: TextSpan(
              text: text,
              style: TextStyle(
                fontSize: (p * 3.7).clamp(10.0, 12.5),
                fontWeight: urgent ? FontWeight.w700 : FontWeight.w600,
                color: urgent
                    ? const Color(0xFF6B3200)
                    : (dark
                          ? const Color(0xFFF3F4F6)
                          : const Color(0xFF2D231B)),
              ),
            ),
            maxLines: 1,
            ellipsis: '…',
            textDirection: TextDirection.ltr,
          )..layout(
            maxWidth: math.max(
              0,
              math.min(imageRect.width * 0.54, maxX - minX - horizontalPadding),
            ),
          );

      final bw = tp.width + horizontalPadding;
      final bh = tp.height + p * 2.8;
      final left = (anchor.dx - bw / 2)
          .clamp(minX, math.max(minX, maxX - bw))
          .toDouble();
      var bounds = Rect.fromLTWH(
        left,
        math.max(anchor.dy - bh, imageRect.top + 8),
        bw,
        bh,
      );
      for (final label in deskLabels) {
        if (bounds.overlaps(label)) {
          final top = math.max(label.top - bh - 3, imageRect.top + 8);
          bounds = bounds.shift(Offset(0, top - bounds.top));
        }
      }
      // Avoid overlapping previously placed speech bubbles
      for (var pass = 0; pass < 3; pass++) {
        var moved = false;
        for (final other in placedBubbles) {
          if (bounds.inflate(2).overlaps(other)) {
            final above = other.top - bh - 4;
            final targetTop = above >= imageRect.top + 8
                ? above
                : other.bottom + 4;
            bounds = bounds.shift(Offset(0, targetTop - bounds.top));
            moved = true;
          }
        }
        if (!moved) break;
      }
      placedBubbles.add(bounds);
      final rect = RRect.fromRectAndRadius(bounds, Radius.circular(p * 2.0));

      canvas.drawRRect(
        rect.shift(const Offset(0, 1.5)),
        Paint()..color = Colors.black.withValues(alpha: 0.14),
      );
      canvas.drawRRect(
        rect,
        Paint()
          ..color = urgent
              ? const Color(0xFFFFF4E3)
              : (dark ? const Color(0xEE222A36) : const Color(0xF6FFFBF2)),
      );
      canvas.drawRRect(
        rect,
        Paint()
          ..color = urgent
              ? const Color(0xFFE07B1F)
              : (dark ? const Color(0xFF64748B) : const Color(0xFF6B5340))
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.15,
      );
      tp.paint(canvas, bounds.topLeft.translate(p * 2.5, p * 1.4));
    }
  }

  @override
  bool shouldRepaint(covariant _OfficeHudPainter old) => true;
}

void _drawCenteredText(
  Canvas canvas,
  String text,
  Offset center, {
  required double fontSize,
  required Color color,
  bool bold = false,
  double maxWidth = 200,
}) {
  final tp = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontSize: fontSize,
        fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
        color: color,
      ),
    ),
    maxLines: 1,
    ellipsis: '…',
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: maxWidth);
  tp.paint(canvas, Offset(center.dx - tp.width / 2, center.dy - tp.height / 2));
}

class _TopGrassPainter extends CustomPainter {
  const _TopGrassPainter({required this.dark});
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final base = dark ? const Color(0xFF3A542B) : const Color(0xFF83AB50);
    final bladeDark = dark ? const Color(0xFF2E4521) : const Color(0xFF729A42);
    final bladeLight = dark ? const Color(0xFF476636) : const Color(0xFF94BC60);
    canvas.drawRect(Offset.zero & size, Paint()..color = base);
    const step = 22.0;
    final pDark = Paint()..color = bladeDark;
    final pLight = Paint()..color = bladeLight;
    for (var row = 0; row * step < size.height; row++) {
      final y = row * step + 6.0;
      for (var col = 0; col * step < size.width; col++) {
        final hash = (row * 31 + col * 17) % 11;
        final x = col * step + (hash * 1.7);
        if (hash < 4) {
          canvas.drawRect(Rect.fromLTWH(x, y, 2.5, 4.0), pDark);
          canvas.drawRect(Rect.fromLTWH(x + 3.0, y + 1.0, 2.5, 3.0), pDark);
        } else if (hash == 5 || hash == 8) {
          canvas.drawRect(Rect.fromLTWH(x, y + 2.0, 3.0, 2.5), pLight);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_TopGrassPainter old) => old.dark != dark;
}
