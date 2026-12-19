import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../strings.dart';
import '../theme.dart';

enum _ActorState { idle, working, waiting, approval }

enum _IdleActivity { stroll, sofa, foosball, slacking, coffee, mart }

enum _BossActivity { desk, tea, patrol }

/// Waypoint graph calibrated to the 2x2 desk + central aisle + convenience store
/// floorplan of assets/office/office_a_day.jpg so nobody ever teleports or clips.
class _OfficeNavGraph {
  static const Map<String, Offset> nodes = {
    // Upper executive room
    'exec_door': Offset(0.495, 0.318),
    'exec_mid': Offset(0.495, 0.265),
    'exec_sofa_entry': Offset(0.260, 0.255),
    'exec_sofa': Offset(0.115, 0.232),
    'boss_entry': Offset(0.754, 0.275),
    'boss_chair': Offset(0.754, 0.222),

    // Wide central vertical aisle (between left 2 and right 2 desks!)
    'spine_top': Offset(0.495, 0.382),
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

    // Open lounge stroll spots
    'stroll_a': Offset(0.445, 0.684),
    'stroll_b': Offset(0.575, 0.684),
    'stroll_c': Offset(0.545, 0.724),

    // Outdoor front doors -> walkway -> convenience store!
    'front_door': Offset(0.495, 0.785),
    'walkway_mid': Offset(0.495, 0.865),
    'walkway_mart': Offset(0.495, 0.947),
    'mart_path': Offset(0.735, 0.947),
    'mart_door': Offset(0.735, 0.916),
  };

  static const Map<String, List<String>> edges = {
    'exec_door': ['exec_mid', 'spine_top'],
    'exec_mid': ['exec_door', 'exec_sofa_entry', 'boss_entry'],
    'exec_sofa_entry': ['exec_mid', 'exec_sofa'],
    'exec_sofa': ['exec_sofa_entry'],
    'boss_entry': ['exec_mid', 'boss_chair'],
    'boss_chair': ['boss_entry'],

    'spine_top': ['exec_door', 'spine_upper'],
    'spine_upper': ['spine_top', 'desk0_entry', 'desk1_entry', 'spine_lower'],
    'spine_lower': ['spine_upper', 'desk2_entry', 'desk3_entry', 'lounge_door'],

    'desk0_entry': ['spine_upper', 'desk0_chair', 'desk0_stand'],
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

    'lounge_right': ['lounge_hub', 'sofa_0', 'sofa_1', 'sofa_2', 'stroll_b'],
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
  String? activeBubble;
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
  String? activeBubble;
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
  int _tick = 0; // 50ms per tick -> 20fps
  bool _foreground = true;
  final math.Random _rng = math.Random();
  final Map<String, _AgentWalker> _walkers = {};
  late final _BossWalker _boss = _BossWalker(
    // Boss stays at desk first for ~45–90s before first tea/patrol chance.
    nextDecisionTick: 900 + _rng.nextInt(900),
  );

  static const _zhBubbles = <_IdleActivity, List<String>>{
    _IdleActivity.sofa: ['沙发好舒服…', '躺平一会儿', '歇会儿再写'],
    _IdleActivity.foosball: ['进一球！', '防守防守！', '再来一局！', '这球太帅了'],
    _IdleActivity.slacking: ['老板不在，打把游戏', '摸鱼刷剧中…', '假装在看日志', '这集太好看了'],
    _IdleActivity.coffee: ['续一杯冰美式', '排个队接咖啡', '聊聊新需求？'],
    _IdleActivity.stroll: ['活动一下筋骨', '随时待命！'],
    _IdleActivity.mart: ['去便利店买瓶可乐', '买点小零食回来'],
  };

  static const _enBubbles = <_IdleActivity, List<String>>{
    _IdleActivity.sofa: ['Comfy sofa…', 'Taking a breather'],
    _IdleActivity.foosball: ['Goal!!', 'Nice shot!', 'Rematch!'],
    _IdleActivity.slacking: [
      'Gaming on the sly…',
      'Binge-watching…',
      'Pretending to read logs',
    ],
    _IdleActivity.coffee: ['Refilling espresso…', 'Waiting for coffee'],
    _IdleActivity.stroll: ['Stretching my legs', 'Standing by!'],
    _IdleActivity.mart: ['Grabbing a snack', 'Quick mart run'],
  };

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
      _boss.navigateTo('boss_desk', _BossActivity.desk);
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
        setState(() => _tick++);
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
    super.dispose();
  }

  static String _spriteKeyFor(String agent) => switch (agent) {
    'claude' => 'claude',
    'hermes' => 'hermes',
    'agy' => 'boss',
    _ => 'codex',
  };

  /// Realistic low-frequency stay duration: 3 to 10 minutes (3600..12000 ticks @ 50ms).
  int _nextStayTicks() => 3600 + _rng.nextInt(8400);

  void _updateBoss(bool isZh) {
    if (_boss.isMoving || _tick < _boss.nextDecisionTick) return;
    if (_boss.activity != _BossActivity.desk) {
      // Return to desk after tea or patrol.
      _boss.navigateTo('boss_chair', _BossActivity.desk);
      _boss.nextDecisionTick =
          _tick + 4800 + _rng.nextInt(7200); // 4–10 min at desk
      return;
    }
    // At desk: 55% chance to keep working, 25% tea on sofa, 20% slow patrol!
    final roll = _rng.nextInt(100);
    if (roll < 55) {
      _boss.nextDecisionTick = _tick + 2400 + _rng.nextInt(3600);
    } else if (roll < 80) {
      _boss.navigateTo('exec_sofa', _BossActivity.tea);
      _boss.activeBubble = isZh ? '喝杯茶歇会儿…' : 'Time for tea…';
      _boss.bubbleUntilTick = _tick + 260;
      _boss.nextDecisionTick =
          _tick + 1200 + _rng.nextInt(1800); // 1–2.5 min tea
    } else {
      const patrolStops = ['spine_upper', 'spine_lower', 'lounge_hub'];
      final stop = patrolStops[_rng.nextInt(patrolStops.length)];
      _boss.navigateTo(stop, _BossActivity.patrol);
      _boss.activeBubble = isZh ? '巡视一下进度…' : 'Checking in…';
      _boss.bubbleUntilTick = _tick + 260;
      _boss.nextDecisionTick =
          _tick + 600 + _rng.nextInt(800); // 30–70s patrol pause
    }
  }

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
    return [
      for (final agent in data.agents.where((agent) => agent.available))
        _OfficeAgentStatus(
          agent,
          agentsWithApprovals.contains(agent.name)
              ? _ActorState.approval
              : requestSessions.containsKey(agent.name) ||
                    waitingByAgent.containsKey(agent.name)
              ? _ActorState.waiting
              : workingByAgent.containsKey(agent.name)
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
        // Stagger initial decision times (40s..180s) so agents don't move in unison.
        final firstChange = _tick + 800 + i * 600 + _rng.nextInt(1200);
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

      // Real tasks & approvals ALWAYS override idle behavior immediately!
      if (state == _ActorState.working) {
        if (walker.targetNodeId != chairNode) {
          occupied.remove(walker.targetNodeId);
          walker.navigateTo(chairNode, _IdleActivity.slacking);
          occupied.add(chairNode);
        }
      } else if (state == _ActorState.approval ||
          state == _ActorState.waiting) {
        if (walker.targetNodeId != standNode) {
          occupied.remove(walker.targetNodeId);
          walker.navigateTo(standNode, _IdleActivity.stroll);
          occupied.add(standNode);
        }
      } else if (!walker.isMoving && _tick >= walker.nextDecisionTick) {
        // Only long-stay activities (sofa / desk slacking) can roll a stay extension;
        // coffee, convenience store, and hallway strolls never freeze in place!
        final canExtend =
            walker.activity == _IdleActivity.sofa ||
            walker.activity == _IdleActivity.slacking;
        if (canExtend && _rng.nextInt(100) < 40 && walker.targetNodeId != standNode) {
          walker.nextDecisionTick = _tick + _nextStayTicks();
        } else {
          occupied.remove(walker.targetNodeId);
          final roll = _rng.nextInt(100);
          _IdleActivity nextAct = _IdleActivity.slacking;
          String dest = chairNode;

          if (roll < 30) {
            // Secretly gaming / watching drama at own desk
            nextAct = _IdleActivity.slacking;
            dest = chairNode;
          } else if (roll < 52) {
            final seat = pickFree(['sofa_0', 'sofa_1', 'sofa_2']);
            if (seat != null) {
              nextAct = _IdleActivity.sofa;
              dest = seat;
            }
          } else if (roll < 70) {
            // Coffee break with non-overlapping queue spots!
            final spot = pickFree(['coffee_0', 'coffee_1', 'coffee_2']);
            if (spot != null) {
              nextAct = _IdleActivity.coffee;
              dest = spot;
            }
          } else if (roll < 84) {
            // Foosball: join an existing player or start a match!
            final spot = pickFree(['foosball_top', 'foosball_bot']);
            if (spot != null) {
              nextAct = _IdleActivity.foosball;
              dest = spot;
            }
          } else if (roll < 93) {
            // Convenience store snack run!
            final spot = pickFree(['mart_door']);
            if (spot != null) {
              nextAct = _IdleActivity.mart;
              dest = spot;
            }
          } else {
            final spot = pickFree(['stroll_a', 'stroll_b', 'stroll_c']);
            if (spot != null) {
              nextAct = _IdleActivity.stroll;
              dest = spot;
            }
          }

          walker.navigateTo(dest, nextAct);
          occupied.add(dest);
          final list = bubbleBank[nextAct]!;
          walker.activeBubble = list[_rng.nextInt(list.length)];
          walker.bubbleUntilTick =
              _tick + 220; // show bubble ~11s after deciding/arriving
          // Realistic durations: stroll ~5-12s, coffee/mart ~15-35s, sofa/slacking ~3-8 min.
          walker.nextDecisionTick = switch (nextAct) {
            _IdleActivity.mart ||
            _IdleActivity.coffee => _tick + 300 + _rng.nextInt(400),
            _IdleActivity.stroll => _tick + 100 + _rng.nextInt(140),
            _ => _tick + _nextStayTicks(),
          };
        }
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
    final actors = _buildActors(context, statuses);
    final runningCount =
        b?.tasks.where((task) => task.status == 'running').length ?? 0;
    final approvalSessions = approvals
        .map((request) => request['session_id'])
        .toSet();
    final waitingSessions = {
      for (final task in b?.tasks ?? <Task>[])
        if (task.status == 'waiting_input' &&
            !approvalSessions.contains(task.sessionId))
          task.sessionId,
      for (final request in requests)
        if (request['kind'] == 'question') request['session_id'],
    };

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
        final desks = {
          for (final actor in actors)
            actor: Rect.fromCenter(
              center: pt(actor.monitorX, actor.monitorY - 0.023),
              width: size.width * 0.24,
              height: 30,
            ),
        };

        final sprites = <_RenderedSprite>[];
        final alerts = <(Offset, _ActorState)>[];
        final bubbles = <(Offset, String, bool)>[];

        // Boss character (at desk, sipping tea on executive sofa, or strolling patrol!)
        final bossSeated =
            !_boss.isMoving && _boss.activity == _BossActivity.desk;
        final bossCenter = pt(
          _boss.pos.dx,
          _boss.pos.dy,
        ).translate(0, bossSeated ? -spriteH * 0.16 : 0);
        final String bossPose;
        final bool bossShadow;
        if (_boss.isMoving) {
          final stepFrame = (_boss.walkSteps ~/ 4) % 2;
          bossPose = _boss.facingBack ? 'back_$stepFrame' : 'front_$stepFrame';
          bossShadow = true;
        } else if (_boss.activity == _BossActivity.desk) {
          final bossStep = widget.nodeOnline && runningCount > 0
              ? (_tick ~/ 8) % 2
              : 0;
          bossPose = 'back_$bossStep';
          bossShadow = false;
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
        if (_tick < _boss.bubbleUntilTick && _boss.activeBubble != null) {
          bubbles.add((
            bossCenter.translate(0, -spriteH * 0.56),
            _boss.activeBubble!,
            false,
          ));
        }

        var foosballArrived = 0;
        var coffeeActive = false;

        for (var i = 0; i < actors.length; i++) {
          final actor = actors[i];
          final walker = actor.walker;
          var charCenter = pt(walker.pos.dx, walker.pos.dy);
          final String pose;
          final bool showShadow;

          final seated =
              !walker.isMoving &&
              (actor.state == _ActorState.working ||
                  (actor.state == _ActorState.idle &&
                      walker.activity == _IdleActivity.slacking));
          if (seated) charCenter = charCenter.translate(0, -spriteH * 0.16);

          if (walker.isMoving) {
            final stepFrame = (walker.walkSteps ~/ 4) % 2;
            pose = walker.facingBack ? 'back_$stepFrame' : 'front_$stepFrame';
            showShadow = true;
          } else if (actor.state == _ActorState.working) {
            pose = 'back_${(_tick ~/ 6 + i) % 2}';
            showShadow = false;
          } else if (actor.state == _ActorState.approval) {
            final bounce = ((_tick ~/ 6) % 2 == 0) ? -p * 1.4 : 0.0;
            charCenter = charCenter.translate(0, bounce);
            pose = 'front_1';
            showShadow = true;
          } else if (actor.state == _ActorState.waiting) {
            pose = 'front_0';
            showShadow = true;
          } else {
            switch (walker.activity) {
              case _IdleActivity.sofa:
                final chillBob = ((_tick ~/ 20 + i) % 2 == 0) ? 0.0 : -p * 0.45;
                charCenter = charCenter.translate(0, chillBob);
                pose = 'front_0';
                showShadow = false;
              case _IdleActivity.foosball:
                foosballArrived++;
                final isTop = walker.targetNodeId == 'foosball_top';
                final jitter = ((_tick ~/ 6 + i) % 2 == 0) ? -p * 0.8 : p * 0.8;
                charCenter = charCenter.translate(isTop ? jitter : -jitter, 0);
                pose = isTop
                    ? 'front_${(_tick ~/ 6) % 2}'
                    : 'back_${(_tick ~/ 6) % 2}';
                showShadow = true;
              case _IdleActivity.slacking:
                pose = 'back_${(_tick ~/ 8 + i) % 2}';
                showShadow = false;
              case _IdleActivity.coffee:
                coffeeActive = true;
                pose = walker.targetNodeId == 'coffee_1' ? 'front_0' : 'back_0';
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
          sprites.add(
            _RenderedSprite(
              asset: 'assets/office/sprites/${actor.spriteKey}_$pose.png',
              center: charCenter,
              width: spriteW,
              height: spriteH,
              showShadow: showShadow,
              actor: actor,
              chair: seated ? walker.pos : null,
            ),
          );

          if (actor.bubble != null && actor.bubble!.isNotEmpty) {
            bubbles.add((
              charCenter.translate(0, -spriteH * 0.56),
              actor.bubble!,
              actor.state == _ActorState.approval,
            ));
          }
        }

        sprites.sort((a, b) => a.center.dy.compareTo(b.center.dy));

        return Stack(
          fit: StackFit.expand,
          children: [
            RepaintBoundary(
              child: Stack(
                fit: StackFit.expand,
                children: scene.backdrop(size, dark),
              ),
            ),
            CustomPaint(
              size: size,
              painter: _OfficeUnderlayPainter(
                scene: scene,
                tick: _tick,
                dark: dark,
                nodeOnline: widget.nodeOnline,
                runningCount: runningCount,
                actors: actors,
                foosballActive: foosballArrived > 0,
                coffeeActive: coffeeActive,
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
                child: _sprite(s),
              ),
              if (s.chair case final chair?) scene.chairBack(chair, dark),
            ],
            IgnorePointer(
              child: CustomPaint(
                size: size,
                painter: _OfficeHudPainter(
                  imageRect: scene.rect,
                  dark: dark,
                  alerts: alerts,
                  bubbles: bubbles,
                  deskLabels: [
                    for (final rect in desks.values.toList().reversed)
                      Rect.fromCenter(
                        center: rect.center,
                        width: rect.width,
                        height: 20,
                      ),
                  ],
                ),
              ),
            ),
            for (final actor in actors)
              Positioned.fromRect(
                rect: desks[actor]!,
                child: Semantics(
                  button: true,
                  label: _actorLabel(context, actor),
                  excludeSemantics: true,
                  child: GestureDetector(
                    key: ValueKey('office-desk-${actor.agentName}'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _openAgent(actor.status),
                    child: _nameplate(actor.label, dark),
                  ),
                  onTap: () => _openAgent(actor.status),
                ),
              ),
            Positioned(
              top: math.max(0, widget.topInset - 44),
              left: 12,
              right: 12,
              height: 40,
              child: _officeStats(
                context,
                runningCount,
                waitingSessions.length,
                b?.sessions.length ?? 0,
                approvals,
                statuses.skip(actors.length).toList(),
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

  Widget _sprite(_RenderedSprite sprite) {
    final image = Image.asset(
      sprite.asset,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.none,
      gaplessPlayback: true,
      excludeFromSemantics: true,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    );
    final actor = sprite.actor;
    if (actor == null) return IgnorePointer(child: image);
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

  Widget _nameplate(String label, bool dark) => Center(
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
  );

  Widget _officeStats(
    BuildContext context,
    int running,
    int waiting,
    int sessions,
    List<Json> approvals,
    List<_OfficeAgentStatus> otherAgents,
  ) {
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
                    accent: running > 0 ? const Color(0xFF6EE7B7) : null,
                  ),
                ),
                divider,
                Expanded(
                  child: _stat(
                    context,
                    'officeWaiting',
                    waiting,
                    accent: waiting > 0 ? const Color(0xFFC4B5FD) : null,
                  ),
                ),
                divider,
                Expanded(
                  child: _stat(
                    context,
                    'officeApprovals',
                    approvals.length,
                    accent: approvals.isNotEmpty
                        ? const Color(0xFFFBBF24)
                        : null,
                    onTap: approvals.isEmpty
                        ? null
                        : () => _showRequests(approvals),
                  ),
                ),
                divider,
                Expanded(child: _stat(context, 'officeSessions', sessions)),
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
      key: const Key('office-approvals'),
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
  });

  final _OfficeSceneLayout scene;
  final int tick;
  final bool dark;
  final bool nodeOnline;
  final int runningCount;
  final List<_OfficeActor> actors;
  final bool foosballActive;
  final bool coffeeActive;

  Offset _pt(double x, double y) => scene.point(x, y);

  @override
  void paint(Canvas canvas, Size size) {
    final p = (scene.rect.width / 160).clamp(1.8, 3.6);

    // Boss whiteboard pixel chart decoration so it feels alive without cramped text.
    _drawWhiteboardArt(canvas);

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
      old.coffeeActive != coffeeActive;
}

class _OfficeHudPainter extends CustomPainter {
  _OfficeHudPainter({
    required this.imageRect,
    required this.dark,
    required this.alerts,
    required this.bubbles,
    required this.deskLabels,
  });

  final Rect imageRect;
  final bool dark;
  final List<(Offset, _ActorState)> alerts;
  final List<(Offset, String, bool)> bubbles;
  final List<Rect> deskLabels;

  @override
  void paint(Canvas canvas, Size size) {
    final p = (imageRect.width / 160).clamp(1.8, 3.6);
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
          ..color = const Color(0xFF231F20)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4,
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

    for (final (anchor, text, urgent) in bubbles) {
      final middle = imageRect.center.dx;
      final sideMargin = imageRect.width * 0.10;
      final minX = anchor.dx > middle + sideMargin
          ? middle + 3
          : imageRect.left + 8;
      final maxX = anchor.dx < middle - sideMargin
          ? middle - 3
          : imageRect.right - 8;
      final horizontalPadding = p * 5.4;
      final tp =
          TextPainter(
            text: TextSpan(
              text: text,
              style: TextStyle(
                fontSize: (p * 3.8).clamp(10.5, 13.0),
                fontWeight: urgent ? FontWeight.w700 : FontWeight.w600,
                color: urgent
                    ? const Color(0xFF6B3200)
                    : (dark
                          ? const Color(0xFFF3F4F6)
                          : const Color(0xFF1F2329)),
              ),
            ),
            maxLines: 1,
            ellipsis: '…',
            textDirection: TextDirection.ltr,
          )..layout(
            maxWidth: math.max(
              0,
              math.min(imageRect.width * 0.56, maxX - minX - horizontalPadding),
            ),
          );

      final bw = tp.width + horizontalPadding;
      final bh = tp.height + p * 3.0;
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
      final rect = RRect.fromRectAndRadius(bounds, Radius.circular(p * 1.8));

      canvas.drawRRect(
        rect,
        Paint()
          ..color = urgent
              ? const Color(0xFFFFF3E0)
              : (dark ? const Color(0xF022262E) : const Color(0xF8FFFFFF)),
      );
      canvas.drawRRect(
        rect,
        Paint()
          ..color = urgent ? const Color(0xFFE67E22) : const Color(0xFF231F20)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6,
      );
      tp.paint(canvas, bounds.topLeft.translate(p * 2.7, p * 1.5));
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
