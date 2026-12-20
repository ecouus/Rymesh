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
    this.raw = const {},
  });
  final List<Agent> agents;
  final List<Session> sessions;
  final String csrf;
  final Json config, profiles, raw;
  final List<Task> tasks;
  final List<Json> permissions;

  Json toSnapshotJson() {
    final rawSessions = (raw['sessions'] as List? ?? const [])
        .whereType<Map>()
        .toList()
      ..sort(
        (a, b) => (b['updated_at']?.toString() ?? '').compareTo(
          a['updated_at']?.toString() ?? '',
        ),
      );
    return {
      'agents': raw['agents'] is List ? raw['agents'] : const [],
      'sessions': rawSessions.take(60).toList(),
      'config': config,
      'profiles': profiles,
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
    raw: j,
  );
}

List<T> _list<T>(dynamic v, T Function(Json) parse) =>
    (v as List? ?? const []).map((e) => parse(Json.from(e as Map))).toList();
