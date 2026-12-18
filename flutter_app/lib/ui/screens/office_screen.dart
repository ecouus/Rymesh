import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../strings.dart';

enum _ActorState { idle, working, approval }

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
    'walkway_mart': Offset(0.495, 0.916),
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
    'walkway_mart': ['walkway_mid', 'mart_door'],
    'mart_door': ['walkway_mart'],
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
    required this.id,
    required this.agentName,
    required this.spriteKey,
    required this.label,
    required this.slotIndex,
    required this.monitorX,
    required this.monitorY,
    required this.state,
    required this.walker,
    this.session,
    this.approval,
    this.bubble,
  });

  final String id;
  final String agentName;
  final String spriteKey;
  final String label;
  final int slotIndex;
  final double monitorX;
  final double monitorY;
  final _ActorState state;
  final _AgentWalker walker;
  final Session? session;
  final Json? approval;
  final String? bubble;
}

class _RenderedSprite {
  const _RenderedSprite({
    required this.asset,
    required this.center,
    required this.width,
    required this.height,
    required this.showShadow,
  });

  final String asset;
  final Offset center;
  final double width;
  final double height;
  final bool showShadow;
}

class OfficeScreen extends StatefulWidget {
  const OfficeScreen({
    super.key,
    required this.active,
    required this.nodeName,
    required this.nodeOnline,
    required this.loading,
    required this.bootstrap,
    required this.pendingApprovals,
    required this.onOpenAgent,
    required this.onOpenSession,
    required this.onOpenApproval,
  });

  final bool active;
  final String nodeName;
  final bool nodeOnline;
  final bool loading;
  final Bootstrap? bootstrap;
  final List<Json> pendingApprovals;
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
  final Map<String, Rect> _hitZones = {};

  static const _bgAsset = 'assets/office/office_a_day.jpg';
  static const _bgAspect = 756.0 / 1344.0;

  static const _zhBubbles = <_IdleActivity, List<String>>{
    _IdleActivity.sofa: ['沙发好舒服…', '躺平一会儿', '歇会儿再写'],
    _IdleActivity.foosball: ['进一球！', '防守防守！', '再来一局！', '这球太帅了'],
    _IdleActivity.slacking: [
      '老板不在，打把游戏',
      '摸鱼刷剧中…',
      '假装在看日志',
      '这集太好看了',
    ],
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
    if (oldWidget.nodeName != widget.nodeName) {
      // Fresh random office layout whenever switching devices!
      _walkers.clear();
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

  Rect _computeImageRect(Size size) {
    final viewAspect = size.width / size.height;
    if (viewAspect < _bgAspect) {
      final drawW = size.width;
      final drawH = drawW / _bgAspect;
      final top = (size.height - drawH) * 0.48;
      return Rect.fromLTWH(0, top, drawW, drawH);
    }
    final drawH = size.height;
    final drawW = drawH * _bgAspect;
    final left = (size.width - drawW) * 0.5;
    return Rect.fromLTWH(left, 0, drawW, drawH);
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
      _boss.nextDecisionTick = _tick + 4800 + _rng.nextInt(7200); // 4–10 min at desk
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
      _boss.nextDecisionTick = _tick + 1200 + _rng.nextInt(1800); // 1–2.5 min tea
    } else {
      const patrolStops = ['spine_upper', 'spine_lower', 'lounge_hub'];
      final stop = patrolStops[_rng.nextInt(patrolStops.length)];
      _boss.navigateTo(stop, _BossActivity.patrol);
      _boss.activeBubble = isZh ? '巡视一下进度…' : 'Checking in…';
      _boss.bubbleUntilTick = _tick + 260;
      _boss.nextDecisionTick = _tick + 600 + _rng.nextInt(800); // 30–70s patrol pause
    }
  }

  List<_OfficeActor> _buildActors(BuildContext context) {
    final b = widget.bootstrap;
    if (b == null) return const [];
    final isZh = Localizations.localeOf(context).languageCode == 'zh';
    final bubbleBank = isZh ? _zhBubbles : _enBubbles;

    _updateBoss(isZh);

    final agents = b.agents.where((a) => a.available).toList();
    final sessionsById = {for (final s in b.sessions) s.id: s};
    final sortedSessions = [...b.sessions]
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

    final approvalBySession = <String, Json>{};
    for (final p in widget.pendingApprovals) {
      if (p['_node'] != null) continue;
      final sid = p['session_id']?.toString();
      if (sid != null && sid.isNotEmpty) {
        approvalBySession.putIfAbsent(sid, () => p);
      }
    }
    for (final p in b.permissions) {
      if (p['status'] != 'pending') continue;
      final sid = p['session_id']?.toString();
      if (sid != null && sid.isNotEmpty) {
        approvalBySession.putIfAbsent(sid, () => p);
      }
    }

    final activeTasks = b.tasks
        .where(
          (t) =>
              t.status == 'running' ||
              t.status == 'waiting_input' ||
              t.status == 'pending',
        )
        .toList();

    // Calibrated to the 2x2 desks in office_a_day.jpg (left 2 + right 2).
    const monitorCoords = [
      (0.228, 0.398), // Desk 0: top-left
      (0.772, 0.398), // Desk 1: top-right
      (0.228, 0.492), // Desk 2: bottom-left
      (0.772, 0.492), // Desk 3: bottom-right
    ];

    final count = math.min(agents.length, monitorCoords.length);
    final resolvedStates = <_ActorState>[];
    final resolvedPending = <Json?>[];
    final resolvedSessions = <Session?>[];

    for (var i = 0; i < count; i++) {
      final agent = agents[i];
      Json? pending;
      Session? pendingSession;
      for (final entry in approvalBySession.entries) {
        final s = sessionsById[entry.key];
        if (s != null && s.agent == agent.name) {
          pending = entry.value;
          pendingSession = s;
          break;
        }
      }
      Task? activeTask;
      Session? activeSession;
      for (final t in activeTasks) {
        final s = sessionsById[t.sessionId];
        if (s != null && s.agent == agent.name) {
          activeTask = t;
          activeSession = s;
          break;
        }
      }
      final latestSession = sortedSessions
          .where((s) => s.agent == agent.name)
          .firstOrNull;
      final chosenSession = pendingSession ?? activeSession ?? latestSession;

      final state = (pending != null || activeTask?.status == 'waiting_input')
          ? _ActorState.approval
          : activeTask != null
          ? _ActorState.working
          : _ActorState.idle;
      resolvedStates.add(state);
      resolvedPending.add(pending);
      resolvedSessions.add(chosenSession);
    }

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
      final agent = agents[i];
      final id = 'agent:${agent.name}';
      final state = resolvedStates[i];
      final chairNode = 'desk${i}_chair';
      final standNode = 'desk${i}_stand';

      final walker = _walkers.putIfAbsent(
        id,
        () {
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
          if (state == _ActorState.approval) {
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
        },
      );

      // Real tasks & approvals ALWAYS override idle behavior immediately!
      if (state == _ActorState.working) {
        if (walker.targetNodeId != chairNode) {
          occupied.remove(walker.targetNodeId);
          walker.navigateTo(chairNode, _IdleActivity.slacking);
          occupied.add(chairNode);
        }
      } else if (state == _ActorState.approval) {
        if (walker.targetNodeId != standNode) {
          occupied.remove(walker.targetNodeId);
          walker.navigateTo(standNode, _IdleActivity.stroll);
          occupied.add(standNode);
        }
      } else if (!walker.isMoving && _tick >= walker.nextDecisionTick) {
        // Low-frequency probabilistic decision: 40% chance to stay right where they are!
        if (_rng.nextInt(100) < 40 && walker.targetNodeId != standNode) {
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
          walker.bubbleUntilTick = _tick + 220; // show bubble ~11s after deciding/arriving
          // Mart & coffee breaks are shorter (~1.5–3 min); sofa/slacking longer (~4–10 min)!
          walker.nextDecisionTick = switch (nextAct) {
            _IdleActivity.mart || _IdleActivity.coffee =>
              _tick + 1800 + _rng.nextInt(1800),
            _IdleActivity.stroll => _tick + 900 + _rng.nextInt(1200),
            _ => _tick + _nextStayTicks(),
          };
        }
      }

      String? bubble;
      if (state == _ActorState.approval && !walker.isMoving) {
        bubble = S.of(context, 'officeNeedsApproval');
      } else if (state == _ActorState.working && !walker.isMoving) {
        final title = resolvedSessions[i]?.title.trim() ?? '';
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
          id: id,
          agentName: agent.name,
          spriteKey: _spriteKeyFor(agent.name),
          label: agent.label,
          slotIndex: i,
          monitorX: monitorCoords[i].$1,
          monitorY: monitorCoords[i].$2,
          state: state,
          walker: walker,
          session: resolvedSessions[i],
          approval: resolvedPending[i],
          bubble: bubble,
        ),
      );
    }

    return actors;
  }

  void _handleTap(TapUpDetails details, List<_OfficeActor> actors) {
    final pos = details.localPosition;
    for (final actor in actors) {
      final rect = _hitZones[actor.id];
      if (rect != null && rect.inflate(14).contains(pos)) {
        if (actor.approval != null) {
          widget.onOpenApproval(actor.approval!);
        } else if (actor.session != null &&
            (actor.state == _ActorState.working ||
                actor.state == _ActorState.approval)) {
          widget.onOpenSession(actor.session!);
        } else {
          widget.onOpenAgent(actor.agentName);
        }
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final b = widget.bootstrap;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final actors = _buildActors(context);
    final runningCount =
        b?.tasks
            .where((t) => t.status == 'running' || t.status == 'pending')
            .length ??
        0;
    final approvalCount = actors
        .where((a) => a.state == _ActorState.approval)
        .length;
    final sessionCount = b?.sessions.length ?? 0;

    return GestureDetector(
      key: const Key('office-canvas'),
      behavior: HitTestBehavior.opaque,
      onTapUp: (details) => _handleTap(details, actors),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = Size(constraints.maxWidth, constraints.maxHeight);
          final imageRect = _computeImageRect(size);
          final p = (imageRect.width / 160).clamp(1.8, 3.6);
          final spriteH = imageRect.height * 0.072;
          final spriteW = spriteH * (160.0 / 192.0);

          Offset pt(double nx, double ny) => Offset(
            imageRect.left + imageRect.width * nx,
            imageRect.top + imageRect.height * ny,
          );

          _hitZones.clear();
          final sprites = <_RenderedSprite>[];
          final alerts = <Offset>[];
          final bubbles = <(Offset, String, bool)>[];

          // Boss character (at desk, sipping tea on executive sofa, or strolling patrol!)
          final bossCenter = pt(_boss.pos.dx, _boss.pos.dy);
          final String bossPose;
          final bool bossShadow;
          if (_boss.isMoving) {
            final stepFrame = (_boss.walkSteps ~/ 4) % 2;
            bossPose = _boss.facingBack
                ? 'back_$stepFrame'
                : 'front_$stepFrame';
            bossShadow = true;
          } else if (_boss.activity == _BossActivity.desk) {
            final bossStep =
                widget.nodeOnline && runningCount > 0 ? (_tick ~/ 8) % 2 : 0;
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

            if (walker.isMoving) {
              final stepFrame = (walker.walkSteps ~/ 4) % 2;
              pose = walker.facingBack
                  ? 'back_$stepFrame'
                  : 'front_$stepFrame';
              showShadow = true;
            } else if (actor.state == _ActorState.working) {
              pose = 'back_${(_tick ~/ 6 + i) % 2}';
              showShadow = false;
            } else if (actor.state == _ActorState.approval) {
              final bounce = ((_tick ~/ 6) % 2 == 0) ? -p * 1.4 : 0.0;
              charCenter = charCenter.translate(0, bounce);
              pose = 'front_1';
              showShadow = true;
              alerts.add(charCenter.translate(spriteW * 0.44, -spriteH * 0.34));
            } else {
              switch (walker.activity) {
                case _IdleActivity.sofa:
                  final chillBob =
                      ((_tick ~/ 20 + i) % 2 == 0) ? 0.0 : -p * 0.45;
                  charCenter = charCenter.translate(0, chillBob);
                  pose = 'front_0';
                  showShadow = false;
                case _IdleActivity.foosball:
                  foosballArrived++;
                  final isTop = walker.targetNodeId == 'foosball_top';
                  final jitter =
                      ((_tick ~/ 6 + i) % 2 == 0) ? -p * 0.8 : p * 0.8;
                  charCenter = charCenter.translate(
                    isTop ? jitter : -jitter,
                    0,
                  );
                  pose = isTop
                      ? 'front_${(_tick ~/ 6) % 2}'
                      : 'back_${(_tick ~/ 6) % 2}';
                  showShadow = true;
                case _IdleActivity.slacking:
                  pose = 'back_${(_tick ~/ 8 + i) % 2}';
                  showShadow = false;
                case _IdleActivity.coffee:
                  coffeeActive = true;
                  pose = walker.targetNodeId == 'coffee_1'
                      ? 'front_0'
                      : 'back_0';
                  showShadow = true;
                case _IdleActivity.mart:
                  pose = 'back_0';
                  showShadow = true;
                case _IdleActivity.stroll:
                  pose = 'front_0';
                  showShadow = true;
              }
            }

            sprites.add(
              _RenderedSprite(
                asset: 'assets/office/sprites/${actor.spriteKey}_$pose.png',
                center: charCenter,
                width: spriteW,
                height: spriteH,
                showShadow: showShadow,
              ),
            );

            final charHit = Rect.fromCenter(
              center: charCenter,
              width: spriteW * 1.35,
              height: spriteH * 1.25,
            );
            final deskHit = Rect.fromCenter(
              center: pt(actor.monitorX, actor.monitorY + 0.03),
              width: imageRect.width * 0.22,
              height: imageRect.height * 0.085,
            );
            _hitZones[actor.id] = charHit.expandToInclude(deskHit);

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
              // Top grass letterbox + bottom outdoor asphalt/grass letterbox.
              Column(
                children: [
                  Expanded(
                    child: CustomPaint(
                      painter: _TopGrassFillPainter(dark: dark, p: p),
                    ),
                  ),
                  Expanded(
                    child: ColoredBox(
                      color: dark
                          ? const Color(0xFF252A30)
                          : const Color(0xFF6B7076),
                    ),
                  ),
                ],
              ),
              Positioned.fromRect(
                rect: imageRect,
                child: Image.asset(
                  _bgAsset,
                  fit: BoxFit.fill,
                  filterQuality: FilterQuality.none,
                  errorBuilder: (_, _, _) => const ColoredBox(
                    color: Color(0xFF8AB854),
                  ),
                ),
              ),
              CustomPaint(
                size: size,
                painter: _OfficeUnderlayPainter(
                  imageRect: imageRect,
                  tick: _tick,
                  dark: dark,
                  nodeOnline: widget.nodeOnline,
                  runningCount: runningCount,
                  approvalCount: approvalCount,
                  sessionCount: sessionCount,
                  tasksLabel: S.of(context, 'officeTasks'),
                  approvalsLabel: S.of(context, 'officeApprovals'),
                  sessionsLabel: S.of(context, 'officeSessions'),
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
                Positioned(
                  left: s.center.dx - s.width / 2,
                  top: s.center.dy - s.height / 2,
                  width: s.width,
                  height: s.height,
                  child: IgnorePointer(
                    child: Image.asset(
                      s.asset,
                      fit: BoxFit.contain,
                      filterQuality: FilterQuality.none,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => const SizedBox.shrink(),
                    ),
                  ),
                ),
              ],
              if (dark)
                Positioned.fromRect(
                  rect: imageRect,
                  child: const IgnorePointer(
                    child: ColoredBox(color: Color(0x4610162A)),
                  ),
                ),
              CustomPaint(
                size: size,
                painter: _OfficeHudPainter(
                  imageRect: imageRect,
                  dark: dark,
                  alerts: alerts,
                  bubbles: bubbles,
                ),
              ),
              if (widget.loading && b == null)
                const Center(child: CircularProgressIndicator()),
            ],
          );
        },
      ),
    );
  }
}

class _TopGrassFillPainter extends CustomPainter {
  const _TopGrassFillPainter({required this.dark, required this.p});
  final bool dark;
  final double p;

  @override
  void paint(Canvas canvas, Size size) {
    final base = dark ? const Color(0xFF33522D) : const Color(0xFF8AB854);
    final darkBlade = dark ? const Color(0xFF274023) : const Color(0xFF719F42);
    canvas.drawRect(Offset.zero & size, Paint()..color = base);
    final step = (p * 11.0).clamp(18.0, 32.0);
    for (var y = 10.0; y < size.height; y += step) {
      for (var x = 10.0; x < size.width; x += step) {
        if (((x.toInt() + y.toInt()) % 3) == 0) {
          canvas.drawRect(
            Rect.fromLTWH(x, y, p * 1.1, p * 1.4),
            Paint()..color = darkBlade,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_TopGrassFillPainter old) =>
      old.dark != dark || old.p != p;
}

class _OfficeUnderlayPainter extends CustomPainter {
  _OfficeUnderlayPainter({
    required this.imageRect,
    required this.tick,
    required this.dark,
    required this.nodeOnline,
    required this.runningCount,
    required this.approvalCount,
    required this.sessionCount,
    required this.tasksLabel,
    required this.approvalsLabel,
    required this.sessionsLabel,
    required this.actors,
    required this.foosballActive,
    required this.coffeeActive,
  });

  final Rect imageRect;
  final int tick;
  final bool dark;
  final bool nodeOnline;
  final int runningCount;
  final int approvalCount;
  final int sessionCount;
  final String tasksLabel;
  final String approvalsLabel;
  final String sessionsLabel;
  final List<_OfficeActor> actors;
  final bool foosballActive;
  final bool coffeeActive;

  Offset _pt(double nx, double ny) => Offset(
    imageRect.left + imageRect.width * nx,
    imageRect.top + imageRect.height * ny,
  );

  @override
  void paint(Canvas canvas, Size size) {
    final p = (imageRect.width / 160).clamp(1.8, 3.6);
    _drawWhiteboard(canvas, p);

    // Boss monitor glow
    _drawMonitorGlow(
      canvas,
      _pt(0.754, 0.172),
      imageRect.width * 0.072,
      imageRect.height * 0.023,
      nodeOnline
          ? (runningCount > 0
                ? const Color(0xFF66F2C2)
                : const Color(0xFF9EE4FF))
          : const Color(0xFF343A42),
      active: nodeOnline,
      slacking: false,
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

      final screenColor = isWorking
          ? ((tick ~/ 6).isEven
                ? const Color(0xFF6FF2C6)
                : const Color(0xFF66C7FF))
          : isApproval
          ? ((tick ~/ 6).isEven
                ? const Color(0xFFFFC15E)
                : const Color(0xFFFF8F3F))
          : isSlacking
          ? const [
              Color(0xFFFF5C93),
              Color(0xFF53C8FF),
              Color(0xFFFFD54F),
              Color(0xFF9C6BFF),
            ][(tick ~/ 6) % 4]
          : const Color(0xFF424B54);

      _drawMonitorGlow(
        canvas,
        monCenter,
        imageRect.width * 0.068,
        imageRect.height * 0.020,
        screenColor,
        active: isWorking || isApproval || isSlacking,
        slacking: isSlacking,
      );
      _drawNameplate(
        canvas,
        _pt(actor.monitorX, actor.monitorY - 0.028),
        actor.label,
        p,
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

  void _drawWhiteboard(Canvas canvas, double p) {
    final boardRect = Rect.fromLTRB(
      imageRect.left + imageRect.width * 0.405,
      imageRect.top + imageRect.height * 0.092,
      imageRect.left + imageRect.width * 0.595,
      imageRect.top + imageRect.height * 0.136,
    );
    if (dark) {
      canvas.drawRect(boardRect, Paint()..color = const Color(0xCC22262E));
    }
    final line1 = '$tasksLabel:$runningCount $approvalsLabel:$approvalCount';
    final line2 = '$sessionsLabel:$sessionCount · ${nodeOnline ? "ON" : "OFF"}';
    final fs = (p * 2.75).clamp(7.8, 10.2);
    _drawCenteredText(
      canvas,
      line1,
      Offset(boardRect.center.dx, boardRect.top + boardRect.height * 0.28),
      fontSize: fs,
      color: approvalCount > 0
          ? const Color(0xFFD96B16)
          : (dark ? const Color(0xFF7BE8B8) : const Color(0xFF1F2329)),
      bold: true,
      maxWidth: boardRect.width - 4,
    );
    _drawCenteredText(
      canvas,
      line2,
      Offset(boardRect.center.dx, boardRect.top + boardRect.height * 0.70),
      fontSize: fs * 0.94,
      color: dark ? const Color(0xFFDDE2EA) : const Color(0xFF3E444D),
      maxWidth: boardRect.width - 4,
    );
  }

  void _drawMonitorGlow(
    Canvas canvas,
    Offset center,
    double w,
    double h,
    Color color, {
    required bool active,
    required bool slacking,
  }) {
    final rect = Rect.fromCenter(center: center, width: w, height: h);
    if (active) {
      canvas.drawRect(
        rect.inflate(dark ? 5 : 2.5),
        Paint()
          ..color = color.withValues(alpha: dark ? 0.36 : 0.22)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
      );
    }
    canvas.drawRect(
      rect,
      Paint()..color = color.withValues(alpha: active ? 0.65 : 0.35),
    );
    if (slacking) {
      final bx =
          rect.left + 2 + (((tick ~/ 2) * 3) % math.max(1, (w - 6).round()));
      canvas.drawRect(
        Rect.fromLTWH(bx, rect.top + h * 0.35, 3.5, 3.5),
        Paint()..color = Colors.white,
      );
    } else if (active) {
      final lineY = rect.top + rect.height * (0.28 + (((tick ~/ 4) % 3) * 0.22));
      canvas.drawLine(
        Offset(rect.left + 2, lineY),
        Offset(rect.right - 3, lineY),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.75)
          ..strokeWidth = 1.2,
      );
    }
  }

  void _drawNameplate(Canvas canvas, Offset center, String label, double p) {
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: TextStyle(
          fontSize: (p * 2.85).clamp(8.0, 10.2),
          fontWeight: FontWeight.w700,
          color: dark ? const Color(0xFFF3F4F6) : const Color(0xFF231F20),
        ),
      ),
      maxLines: 1,
      ellipsis: '…',
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: imageRect.width * 0.22);

    final rect = Rect.fromCenter(
      center: center,
      width: tp.width + p * 3.0,
      height: tp.height + p * 1.4,
    );
    canvas.drawRect(
      rect,
      Paint()..color = dark ? const Color(0xE022262E) : const Color(0xF0FFFDF8),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..color = dark ? const Color(0xFF545D6B) : const Color(0xFF3E342D)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
    tp.paint(canvas, Offset(rect.left + p * 1.5, rect.top + p * 0.7));
  }

  @override
  bool shouldRepaint(covariant _OfficeUnderlayPainter old) =>
      old.imageRect != imageRect ||
      old.tick != tick ||
      old.dark != dark ||
      old.nodeOnline != nodeOnline ||
      old.runningCount != runningCount ||
      old.approvalCount != approvalCount ||
      old.sessionCount != sessionCount ||
      old.actors.length != actors.length ||
      old.foosballActive != foosballActive ||
      old.coffeeActive != coffeeActive;
}

class _OfficeHudPainter extends CustomPainter {
  _OfficeHudPainter({
    required this.imageRect,
    required this.dark,
    required this.alerts,
    required this.bubbles,
  });

  final Rect imageRect;
  final bool dark;
  final List<Offset> alerts;
  final List<(Offset, String, bool)> bubbles;

  @override
  void paint(Canvas canvas, Size size) {
    final p = (imageRect.width / 160).clamp(1.8, 3.6);
    for (final pos in alerts) {
      final badge = Rect.fromCenter(center: pos, width: p * 5.6, height: p * 5.6);
      canvas.drawRect(badge, Paint()..color = const Color(0xFFFF9800));
      canvas.drawRect(
        badge,
        Paint()
          ..color = const Color(0xFF231F20)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4,
      );
      _drawCenteredText(
        canvas,
        '!',
        pos,
        fontSize: (p * 4.2).clamp(11.0, 14.0),
        color: Colors.white,
        bold: true,
      );
    }

    for (final (anchor, text, urgent) in bubbles) {
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontSize: (p * 3.8).clamp(10.5, 13.0),
            fontWeight: urgent ? FontWeight.w700 : FontWeight.w600,
            color: urgent
                ? const Color(0xFF6B3200)
                : (dark ? const Color(0xFFF3F4F6) : const Color(0xFF1F2329)),
          ),
        ),
        maxLines: 1,
        ellipsis: '…',
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: imageRect.width * 0.56);

      final bw = tp.width + p * 5.4;
      final bh = tp.height + p * 3.0;
      final left = (anchor.dx - bw / 2).clamp(
        imageRect.left + 8.0,
        imageRect.right - bw - 8.0,
      );
      final top = (anchor.dy - bh).clamp(imageRect.top + 8.0, double.infinity);
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(left, top, bw, bh),
        Radius.circular(p * 1.8),
      );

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
      tp.paint(canvas, Offset(left + p * 2.7, top + p * 1.5));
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
