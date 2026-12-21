typedef Json = Map<String, dynamic>;

class Agent {
  const Agent(this.name, this.label, this.available, this.raw);
  final String name, label;
  final bool available;
  final Json raw;
  factory Agent.fromJson(Json j) => Agent(
    j['name'] ?? '',
    j['label'] ?? j['name'] ?? 'Agent',
    j['available'] ?? false,
    j,
  );
}

class Device {
  const Device(this.id, this.name, this.raw);
  final String id, name;
  final Json raw;
  factory Device.fromJson(Json j) =>
      Device(j['id'] ?? '', j['name'] ?? 'Device', j);
}

class Node {
  const Node(this.id, this.name, this.online, this.raw);
  final String id, name;
  final bool online;
  final Json raw;
  factory Node.fromJson(Json j) => Node(
    j['id'] ?? '',
    j['name'] ?? j['id'] ?? 'Device',
    j['online'] == true,
    j,
  );
}

class NodeList {
  const NodeList(this.nodes, this.hubOnly, this.current);
  final List<Node> nodes;
  final bool hubOnly;
  final String current;
  String? resolve(String preferred) {
    if (nodes.any((node) => node.id == preferred)) return preferred;
    if (!hubOnly) return 'local';
    for (final node in nodes) {
      if (node.online) return node.id;
    }
    return nodes.firstOrNull?.id;
  }

  factory NodeList.fromJson(Json j) => NodeList(
    _list(j['nodes'], Node.fromJson),
    j['hub_only'] == true,
    j['current'] ?? 'local',
  );
}

class Session {
  const Session(
    this.id,
    this.agent,
    this.cwd,
    this.title,
    this.updatedAt,
    this.source,
    this.readOnly,
    this.raw,
  );
  final String id, agent, cwd, title, updatedAt, source, readOnly;
  final Json raw;
  factory Session.fromJson(Json j) => Session(
    j['id'] ?? '',
    j['agent'] ?? '',
    j['cwd'] ?? '',
    j['title'] ?? '',
    j['updated_at'] ?? '',
    j['source'] ?? '',
    j['read_only']?.toString() ?? '',
    j,
  );
}

class Task {
  const Task(this.id, this.sessionId, this.status, this.queueAhead, this.raw);
  final String id, sessionId, status;
  final int queueAhead;
  final Json raw;
  factory Task.fromJson(Json j) => Task(
    j['id'] ?? '',
    j['session_id'] ?? '',
    j['status'] ?? '',
    (j['queue_ahead'] as num?)?.toInt() ?? 0,
    j,
  );
}

class SessionActivity {
  const SessionActivity({
    this.tasks = const [],
    this.permissions = const [],
    this.sessionStatus,
  });
  final List<Task> tasks;
  final List<Json> permissions;
  final String? sessionStatus;

  factory SessionActivity.fromJson(Json json) => SessionActivity(
    tasks: _list(json['tasks'], Task.fromJson),
    permissions: _list(json['permissions'], (value) => value),
    sessionStatus: json['session_status'] as String?,
  );

  Task? get activeTask =>
      tasks
          .where(
            (task) =>
                task.status == 'running' || task.status == 'waiting_input',
          )
          .firstOrNull ??
      tasks.where((task) => task.status == 'pending').firstOrNull;

  String get status => activeTask?.status ?? sessionStatus ?? 'idle';
  List<Json> get pendingPermissions =>
      permissions.where((p) => p['status'] == 'pending').toList();
}

class SessionDetail {
  const SessionDetail(this.session, this.activity, this.rawSettings);
  final Session session;
  final SessionActivity activity;
  final Json rawSettings;

  factory SessionDetail.fromJson(Json json) => SessionDetail(
    Session.fromJson(Json.from(json['session'] as Map)),
    SessionActivity.fromJson(json),
    Json.from(json['settings'] as Map? ?? const {}),
  );
}

class ConversationEvent {
  const ConversationEvent(
    this.seq,
    this.taskId,
    this.kind,
    this.payload,
    this.ts,
  );
  final int seq;
  final String taskId, kind, ts;
  final Json payload;
  factory ConversationEvent.fromJson(Json j) => ConversationEvent(
    (j['seq'] as num?)?.toInt() ?? 0,
    j['task_id'] ?? '',
    j['kind'] ?? 'unknown',
    Json.from(j['payload'] as Map? ?? const {}),
    j['ts'] ?? '',
  );
}

class Bootstrap {
  const Bootstrap(
    this.agents,
    this.sessions,
    this.csrf,
    this.config, {
    this.profiles = const {},
    this.tasks = const [],
    this.permissions = const [],
    this.groups = const [],
    this.raw = const {},
  });
  final List<Agent> agents;
  final List<Session> sessions;
  final String csrf;
  final Json config, profiles, raw;
  final List<Task> tasks;
  final List<Json> permissions;
  final List<Group> groups;

  /// The same bootstrap with another group list (home auto-refresh).
  Bootstrap withGroups(List<Group> next) => Bootstrap(
    agents,
    sessions,
    csrf,
    config,
    profiles: profiles,
    tasks: tasks,
    permissions: permissions,
    groups: next,
    raw: raw,
  );

  Json toSnapshotJson() {
    final rawSessions =
        (raw['sessions'] as List? ?? const []).whereType<Map>().toList()..sort(
          (a, b) => (b['updated_at']?.toString() ?? '').compareTo(
            a['updated_at']?.toString() ?? '',
          ),
        );
    return {
      'agents': raw['agents'] is List ? raw['agents'] : const [],
      'sessions': rawSessions.take(60).toList(),
      'config': config,
      'profiles': profiles,
      'groups': raw['groups'] is List ? raw['groups'] : const [],
    };
  }

  String defaultProfile(String agent) {
    final modes = (profiles[agent] as List? ?? const []).whereType<Map>();
    for (final mode in modes) {
      if (mode['dangerous'] != true) return mode['id'] as String;
    }
    return modes.firstOrNull?['id'] as String? ??
        switch (agent) {
          'claude' => 'manual',
          'hermes' || 'agy' || 'pi' || 'dsh' => 'default',
          _ => 'read-only',
        };
  }

  factory Bootstrap.fromJson(Json j) => Bootstrap(
    _list(j['agents'], Agent.fromJson),
    _list(j['sessions'], Session.fromJson),
    j['csrf'] ?? '',
    Json.from(j['config'] as Map? ?? const {}),
    profiles: Json.from(j['profiles'] as Map? ?? const {}),
    tasks: _list(j['tasks'], Task.fromJson),
    permissions: _list(j['permissions'], (v) => v),
    groups: _list(j['groups'], Group.fromJson),
    raw: j,
  );
}

double? _num(dynamic v) => v is num ? v.toDouble() : null;

/// Used and total bytes of memory, swap or a disk (a disk also has [label]).
class UsageBar {
  const UsageBar(this.used, this.total, this.percent, {this.label = ''});
  final double used, total, percent;
  final String label;

  static UsageBar? from(dynamic v, {String labelKey = 'path'}) {
    if (v is! Map) return null;
    final total = _num(v['total']);
    if (total == null || total <= 0) return null;
    final used = _num(v['used']) ?? 0;
    return UsageBar(
      used,
      total,
      _num(v['percent']) ?? 100 * used / total,
      label: v[labelKey]?.toString() ?? '',
    );
  }
}

class GpuStats {
  const GpuStats({
    this.name = '',
    this.percent,
    this.tempC,
    this.powerW,
    this.mhz,
    this.vramUsed,
    this.vramTotal,
  });
  final String name;
  final double? percent, tempC, powerW, mhz, vramUsed, vramTotal;

  double? get vramPercent =>
      vramTotal != null && vramTotal! > 0 && vramUsed != null
      ? 100 * vramUsed! / vramTotal!
      : null;

  factory GpuStats.fromJson(Json j) => GpuStats(
    name: j['name']?.toString() ?? '',
    percent: _num(j['percent']),
    tempC: _num(j['temp_c']),
    powerW: _num(j['power_w']),
    mhz: _num(j['mhz']),
    vramUsed: _num(j['vram_used']),
    vramTotal: _num(j['vram_total']),
  );
}

/// One reading of a machine's hardware, from `GET /api/stats`. A value the
/// machine cannot tell is null (never a fake zero).
class MachineStats {
  const MachineStats({
    this.time = 0,
    this.os = '',
    this.hostname = '',
    this.supported = true,
    this.error = '',
    this.cpuName = '',
    this.cpuPercent,
    this.cpuCores = const [],
    this.cpuTempC,
    this.cpuPowerW,
    this.mem,
    this.swap,
    this.disks = const [],
    this.gpus = const [],
    this.uptime,
    this.powerW,
  });
  final int time;
  final String os, hostname, error, cpuName;
  final bool supported;
  final double? cpuPercent, cpuTempC, cpuPowerW, powerW;
  final List<double> cpuCores;
  final UsageBar? mem, swap;
  final List<UsageBar> disks;
  final List<GpuStats> gpus;
  final int? uptime;

  /// The highest GPU load, for the one-line strip.
  double? get gpuPercent {
    double? best;
    for (final g in gpus) {
      if (g.percent != null && (best == null || g.percent! > best)) {
        best = g.percent;
      }
    }
    return best;
  }

  factory MachineStats.fromJson(Json j) {
    final cpu = j['cpu'] is Map
        ? Json.from(j['cpu'] as Map)
        : const <String, dynamic>{};
    return MachineStats(
      time: (j['time'] as num?)?.toInt() ?? 0,
      os: j['os']?.toString() ?? '',
      hostname: j['hostname']?.toString() ?? '',
      supported: j['supported'] != false,
      error: j['error']?.toString() ?? '',
      cpuName: cpu['name']?.toString() ?? '',
      cpuPercent: _num(cpu['percent']),
      cpuCores: [
        for (final c in cpu['cores'] as List? ?? const [])
          if (c is num) c.toDouble(),
      ],
      cpuTempC: _num(cpu['temp_c']),
      cpuPowerW: _num(cpu['power_w']),
      mem: UsageBar.from(j['mem']),
      swap: UsageBar.from(j['swap']),
      disks: [
        for (final d in j['disks'] as List? ?? const [])
          if (UsageBar.from(d) case final bar?) bar,
      ],
      gpus: _list(j['gpus'], GpuStats.fromJson),
      uptime: (j['uptime'] as num?)?.toInt(),
      powerW: _num(j['power_w']),
    );
  }
}

/// Phases a group moves through in a round. `idle` is the resting state
/// between rounds (older servers said `done`, read as idle).
const groupPhases = [
  'discuss',
  'awaiting_approval',
  'execute',
  'review',
  'idle',
];

class GroupSettings {
  const GroupSettings({
    this.maxHops = 3,
    this.maxReplies = 10,
    this.maxContinue = 5,
    this.maxParallel = 3,
    this.maxDepth = 2,
    this.maxRework = 2,
    this.blockRetry = 2,
    this.profile = '',
  });
  final int maxHops, maxReplies, maxContinue, maxParallel, maxDepth;
  final int maxRework, blockRetry;
  final String profile;
  factory GroupSettings.fromJson(Json j) => GroupSettings(
    maxHops: _int(j['max_hops'], 3),
    maxReplies: _int(j['max_replies'], 10),
    maxContinue: _int(j['max_continue'], 5),
    maxParallel: _int(j['max_parallel'], 3),
    maxDepth: _int(j['max_depth'], 2),
    maxRework: _int(j['max_rework'], 2),
    blockRetry: _int(j['block_retry'], 2),
    profile: j['profile']?.toString() ?? '',
  );
}

class GroupMember {
  const GroupMember(
    this.name,
    this.agent,
    this.sessionId,
    this.role,
    this.model,
    this.effort,
    this.state,
  );
  final String name, agent, sessionId, role, model, effort, state;
  bool get isHost => role == 'host';
  bool get busy => state == 'running' || state == 'queued';
  factory GroupMember.fromJson(Json j) {
    final settings = j['settings'] is Map
        ? Json.from(j['settings'] as Map)
        : const <String, dynamic>{};
    return GroupMember(
      j['name']?.toString() ?? '',
      j['agent']?.toString() ?? '',
      j['session_id']?.toString() ?? '',
      j['role']?.toString() ?? 'member',
      settings['model']?.toString() ?? '',
      settings['effort']?.toString() ?? '',
      j['state']?.toString() ?? 'idle',
    );
  }
}

/// Finished / total executor tasks of the current round.
class GroupProgress {
  const GroupProgress([this.done = 0, this.total = 0]);
  final int done, total;
}

class Group {
  const Group({
    required this.id,
    this.title = '',
    this.cwd = '',
    this.phase = 'idle',
    this.host = '',
    this.settings = const GroupSettings(),
    this.members = const [],
    this.approvedPlanSeq = 0,
    this.lastSeq = 0,
    this.needsYou = false,
    this.merged = false,
    this.round = 0,
    this.pendingBranches = const [],
    this.progress = const GroupProgress(),
    this.unread = 0,
    this.createdAt = '',
    this.updatedAt = '',
  });
  final String id, title, cwd, phase, host, createdAt, updatedAt;
  final GroupSettings settings;
  final List<GroupMember> members;
  final int approvedPlanSeq, lastSeq, unread, round;
  final bool needsYou, merged;
  final List<String> pendingBranches;
  final GroupProgress progress;

  /// Everything a group row shows; equal signatures need no rebuild.
  String get signature => [
    id,
    title,
    phase,
    host,
    lastSeq,
    needsYou,
    merged,
    round,
    pendingBranches.join(','),
    '${progress.done}/${progress.total}',
    unread,
    updatedAt,
    for (final m in members) '${m.name}:${m.state}:${m.role}',
  ].join('|');
  GroupMember? member(String name) =>
      members.where((m) => m.name == name).firstOrNull;
  factory Group.fromJson(Json j) => Group(
    id: j['id']?.toString() ?? '',
    title: j['title']?.toString() ?? '',
    cwd: j['cwd']?.toString() ?? '',
    phase: _phase(j['phase']),
    host: j['host']?.toString() ?? '',
    settings: GroupSettings.fromJson(
      j['settings'] is Map ? Json.from(j['settings'] as Map) : const {},
    ),
    members: (j['members'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => GroupMember.fromJson(Json.from(e)))
        .toList(),
    approvedPlanSeq: _int(j['approved_plan_seq'], 0),
    lastSeq: _int(j['last_seq'], 0),
    needsYou: j['needs_you'] == true,
    merged: j['merged'] == true,
    round: _int(j['round'], 0),
    pendingBranches: (j['pending_branches'] as List? ?? const [])
        .map((e) => e.toString())
        .toList(),
    progress: j['progress'] is Map
        ? GroupProgress(
            _int((j['progress'] as Map)['done'], 0),
            _int((j['progress'] as Map)['total'], 0),
          )
        : const GroupProgress(),
    unread: _int(j['unread'], 0),
    createdAt: j['created_at']?.toString() ?? '',
    updatedAt: j['updated_at']?.toString() ?? '',
  );
}

String _phase(dynamic v) {
  final p = v?.toString() ?? 'idle';
  return p == 'done' ? 'idle' : p;
}

class GroupEvent {
  const GroupEvent({
    required this.seq,
    this.groupId = '',
    this.kind = 'unknown',
    this.root = 0,
    this.sender = '',
    this.target = '',
    this.hop = 0,
    this.depth = 0,
    this.taskId = '',
    this.body = '',
    this.meta = const {},
    this.ts = '',
    this.round = 0,
  });
  final int seq, root, hop, depth, round;
  final String groupId, kind, sender, target, taskId, body, ts;
  final Json meta;

  GroupEvent withBody(String b) => GroupEvent(
    seq: seq,
    groupId: groupId,
    kind: kind,
    root: root,
    sender: sender,
    target: target,
    hop: hop,
    depth: depth,
    taskId: taskId,
    body: b,
    meta: meta,
    ts: ts,
    round: round,
  );

  bool get fromUser => sender == 'user';
  bool get fromSystem => sender == 'system';

  /// Events that never show on the timeline (quiet replies).
  bool get hidden => kind == 'msg' && meta['quiet'] == true;

  factory GroupEvent.fromJson(Json j) => GroupEvent(
    seq: _int(j['seq'], 0),
    groupId: j['group_id']?.toString() ?? '',
    kind: j['kind']?.toString() ?? 'unknown',
    root: _int(j['root'], 0),
    sender: j['sender']?.toString() ?? '',
    target: j['target']?.toString() ?? '',
    hop: _int(j['hop'], 0),
    depth: _int(j['depth'], 0),
    taskId: j['task_id']?.toString() ?? '',
    body: j['body']?.toString() ?? '',
    meta: j['meta'] is Map ? Json.from(j['meta'] as Map) : const {},
    ts: j['ts']?.toString() ?? '',
    round: _int(j['round'], 0),
  );
}

int _int(dynamic v, int fallback) => (v as num?)?.toInt() ?? fallback;

List<T> _list<T>(dynamic v, T Function(Json) parse) =>
    (v as List? ?? const []).map((e) => parse(Json.from(e as Map))).toList();
