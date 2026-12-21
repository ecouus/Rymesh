import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'models.dart';
import 'sse_parser.dart';

/// An [HttpException] that also carries the HTTP status.
class ApiException extends HttpException {
  const ApiException(super.message, this.status);
  final int status;
}

class RymeshApi {
  RymeshApi(String url, {http.Client? client, String? cookie})
    : this._(
        Uri.parse(url.endsWith('/') ? url : '$url/'),
        client ?? http.Client(),
        cookie,
      );
  RymeshApi._(this.baseUrl, this._client, this._cookie);
  final Uri baseUrl;
  final http.Client _client;
  String csrf = '';
  String language = '';
  String? _cookie;
  String? get sessionCookie => _cookie;
  Uri _uri(String path, [String node = 'local']) => baseUrl.resolve(
    node == 'local' ? path : '/n/${Uri.encodeComponent(node)}$path',
  );
  Future<Json> _request(
    String method,
    String path, {
    Object? body,
    String node = 'local',
    bool hub = false,
  }) async {
    final headers = <String, String>{'Accept': 'application/json'};
    if (_cookie != null) headers['Cookie'] = _cookie!;
    if (csrf.isNotEmpty) headers['X-CSRF-Token'] = csrf;
    if (body != null) {
      headers['Content-Type'] = 'application/json';
    }
    final req = http.Request(method, _uri(path, hub ? 'local' : node))
      ..headers.addAll(headers);
    req.followRedirects = false;
    if (body != null) req.body = jsonEncode(body);
    final res = await http.Response.fromStream(await _client.send(req));
    final loginRedirect =
        path.startsWith('/api/login/ticket?') && res.statusCode == 302;
    final contentType = res.headers['content-type']
        ?.split(';')
        .first
        .trim()
        .toLowerCase();
    Object? decoded;
    if (contentType == 'application/json' && res.bodyBytes.isNotEmpty) {
      try {
        decoded = jsonDecode(utf8.decode(res.bodyBytes));
      } on FormatException {
        // Keep the HTTP status even when the error body is malformed.
      }
    }
    final data = decoded is Map<String, dynamic> ? decoded : null;
    final status = res.statusCode;
    if (!loginRedirect && (status < 200 || status >= 300)) {
      throw ApiException(
        data?['error']?.toString() ?? 'HTTP $status',
        status,
      );
    }
    final emptySnapshot =
        path.endsWith('/snapshot') &&
        (res.bodyBytes.isEmpty ||
            (contentType == 'application/json' && res.body.trim() == 'null'));
    if (!loginRedirect && data == null && !emptySnapshot) {
      throw ApiException('Unexpected console response (HTTP $status)', status);
    }
    if (loginRedirect) {
      final cookies = res.headers['set-cookie'] ?? '';
      for (final raw in cookies.split(RegExp(r',\s*(?=[^;,]+=)'))) {
        final pair = raw.split(';').first.trim();
        if (pair.startsWith('rymesh_session=')) _cookie = pair;
      }
    }
    return data ?? {};
  }

  void close() => _client.close();

  Future<List<Session>> sessions({
    String node = 'local',
    String? agent,
    String? query,
    bool all = false,
  }) async {
    final params = <String, String>{
      if (agent != null) 'agent': agent,
      if (query != null) 'q': query,
      if (all) 'all': '1',
    };
    final path =
        '/api/sessions${params.isEmpty ? '' : '?${Uri(queryParameters: params).query}'}';
    final d = await _request('GET', path, node: node);
    return _list(d['sessions'], Session.fromJson);
  }

  Future<bool> authenticate() async {
    final d = await _request('GET', '/api/session');
    csrf = d['csrf'] ?? '';
    language = d['language'] ?? '';
    return d['authenticated'] == true;
  }

  Future<void> loginWithTicket(String ticket) async {
    await _request(
      'GET',
      '/api/login/ticket?t=${Uri.encodeQueryComponent(ticket)}',
    );
    if (!await authenticate()) throw const HttpException('Login expired');
  }

  Future<Bootstrap> bootstrap({String node = 'local'}) async =>
      Bootstrap.fromJson(await _request('GET', '/api/bootstrap', node: node));
  Future<List<Device>> devices() async {
    final d = await _request('GET', '/api/devices', hub: true);
    return _list(d['devices'], Device.fromJson);
  }

  Future<Json> settings({String node = 'local'}) =>
      _request('GET', '/api/settings', node: node);
  Future<List<Json>> agentUpdates({required String node}) async => _jsonList(
    (await _request('GET', '/api/agents/updates', node: node))['updates'],
  );
  Future<Json> maintainAgent(
    String agent, {
    required String node,
    required bool restart,
  }) => _request(
    'POST',
    '/api/agents/${Uri.encodeComponent(agent)}/${restart ? 'restart' : 'update'}',
    node: node,
    body: {},
  );
  Future<Json> updateSettings(
    Json values, {
    String node = 'local',
    bool hub = false,
  }) => _request('PATCH', '/api/settings', body: values, node: node, hub: hub);
  Future<List<Json>> sshHosts() async =>
      _jsonList((await _request('GET', '/api/ssh/hosts', hub: true))['hosts']);
  Future<Json> createDevice(Json values) =>
      _request('POST', '/api/devices', body: values, hub: true);
  Future<Json> updateDevice(String id, Json values) => _request(
    'PATCH',
    '/api/devices/${Uri.encodeComponent(id)}',
    body: values,
    hub: true,
  );
  Future<Json> deleteDevice(String id) => _request(
    'DELETE',
    '/api/devices/${Uri.encodeComponent(id)}',
    body: {},
    hub: true,
  );
  Future<Json> reorderDevices(List<String> ids) =>
      _request('PUT', '/api/devices/order', body: {'ids': ids}, hub: true);
  Future<Json> testDevice(String id) => _request(
    'POST',
    '/api/devices/${Uri.encodeComponent(id)}/test',
    body: {},
    hub: true,
  );
  Future<Json> trustDevice(String id, String key) => _request(
    'POST',
    '/api/devices/${Uri.encodeComponent(id)}/trust',
    body: {'key': key},
    hub: true,
  );
  Future<Json> installDeviceKey(String id, String password) => _request(
    'POST',
    '/api/devices/${Uri.encodeComponent(id)}/install-key',
    body: {'password': password},
    hub: true,
  );
  Stream<Json> deployDevice(String id) =>
      _postStream('/api/devices/${Uri.encodeComponent(id)}/deploy');

  /// The newest GitHub release as the console sees it: current, latest, error.
  Future<Json> latestRelease({bool refresh = false}) => _request(
    'GET',
    '/api/update/latest${refresh ? '?refresh=1' : ''}',
    hub: true,
  );

  /// Downloads the newest app (verified by the console) and ends with a
  /// `done` event holding `path`, or `up_to_date`.
  Stream<Json> downloadAppUpdate() => _postStream('/api/update/app');

  Stream<Json> _postStream(String path) async* {
    final request = http.Request('POST', _uri(path))
      ..headers.addAll({
        'Accept': 'text/event-stream',
        if (_cookie != null) 'Cookie': _cookie!,
        if (csrf.isNotEmpty) 'X-CSRF-Token': csrf,
      });
    final response = await _client.send(request);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final body = await response.stream.bytesToString();
      String? message;
      try {
        final data = jsonDecode(body);
        if (data is Json) message = data['error'] as String?;
      } on FormatException {
        // Some console proxies return a plain HTTP error page.
      }
      throw HttpException(message ?? 'HTTP ${response.statusCode}');
    }
    final parser = SseParser();
    await for (final chunk in response.stream.transform(utf8.decoder)) {
      parser.add(chunk);
      for (final frame in parser.takeFrames()) {
        yield {...decodeSseData(frame), 'event': frame.event};
      }
    }
  }

  Future<Json> sshKeyInventory() => _request('GET', '/api/keys', hub: true);
  Future<List<Json>> sshKeys() async =>
      _jsonList((await sshKeyInventory())['keys']);
  Future<Json> importSshKey(String path, String passphrase) => _request(
    'POST',
    '/api/keys/import',
    hub: true,
    body: {'path': path, 'passphrase': passphrase},
  );
  Future<Json> generateSshKey(String name) =>
      _request('POST', '/api/keys/generate', body: {'name': name}, hub: true);
  Future<Json> renameSshKey(String id, String name) => _request(
    'PATCH',
    '/api/keys/${Uri.encodeComponent(id)}',
    body: {'name': name},
    hub: true,
  );
  Future<Json> deleteSshKey(String id) => _request(
    'DELETE',
    '/api/keys/${Uri.encodeComponent(id)}',
    body: {},
    hub: true,
  );
  Future<Json> exportVault(List<String> devices, {String? code}) => _request(
    'POST',
    '/api/vault/export',
    body: code == null
        ? {'devices': devices}
        : {'devices': devices, 'qr': true, 'code': code},
    hub: true,
  );
  Future<Json> importVault({
    required String code,
    String? bundle,
    String? qr,
  }) => _request(
    'POST',
    '/api/vault/import',
    body: {
      'code': code,
      if (bundle != null) 'bundle': bundle,
      if (qr != null) 'qr': qr,
    },
    hub: true,
  );

  Future<NodeList> nodes({bool fast = true}) async => NodeList.fromJson(
    await _request('GET', '/api/nodes${fast ? '?fast=1' : ''}', hub: true),
  );
  Future<void> useNode(String id) async {
    await _request(
      'POST',
      '/api/nodes/${Uri.encodeComponent(id)}/use',
      body: {},
      hub: true,
    );
  }

  Future<Json?> snapshot(String id) async {
    final d = await _request(
      'GET',
      '/api/nodes/${Uri.encodeComponent(id)}/snapshot',
      hub: true,
    );
    return d.isEmpty ? null : d;
  }

  Future<void> saveSnapshot(String id, Json body) async {
    await _request(
      'PUT',
      '/api/nodes/${Uri.encodeComponent(id)}/snapshot',
      body: body,
      hub: true,
    );
  }

  Future<Session> createSession({
    required String agent,
    required String cwd,
    String node = 'local',
  }) async {
    final d = await _request(
      'POST',
      '/api/sessions',
      body: {'agent': agent, 'cwd': cwd, 'title': ''},
      node: node,
    );
    return Session.fromJson(Json.from(d['session'] as Map));
  }

  Future<SessionDetail> sessionDetail(
    String id, {
    String node = 'local',
  }) async => SessionDetail.fromJson(
    await _request(
      'GET',
      '/api/sessions/${Uri.encodeComponent(id)}',
      node: node,
    ),
  );

  Future<void> cancelTask(String id, {String node = 'local'}) async {
    await _request(
      'POST',
      '/api/tasks/${Uri.encodeComponent(id)}/cancel',
      body: {},
      node: node,
    );
  }

  Future<List<Json>> permissions({
    String node = 'local',
    String? sessionId,
  }) async {
    final query = sessionId == null
        ? ''
        : '?session_id=${Uri.encodeQueryComponent(sessionId)}';
    final d = await _request('GET', '/api/permissions$query', node: node);
    return _jsonList(d['permissions']);
  }

  Future<Json> resolvePermission(
    String id,
    Json decision, {
    String node = 'local',
  }) => _request(
    'POST',
    '/api/permissions/${Uri.encodeComponent(id)}',
    body: decision,
    node: node,
  );

  Future<List<Json>> commands(String agent, {String node = 'local'}) async =>
      _jsonList(
        (await _request(
          'GET',
          '/api/agents/${Uri.encodeComponent(agent)}/commands',
          node: node,
        ))['commands'],
      );

  Future<List<Json>> models(String agent, {String node = 'local'}) async =>
      _jsonList(
        (await _request(
          'GET',
          '/api/agents/${Uri.encodeComponent(agent)}/models',
          node: node,
        ))['models'],
      );

  Future<Json> agentDetails(String agent, {String node = 'local'}) => _request(
    'GET',
    '/api/agents/${Uri.encodeComponent(agent)}/details',
    node: node,
  );

  Future<Json> rescanAgents({String node = 'local'}) =>
      _request('POST', '/api/agents/rescan', body: const {}, node: node);

  Future<Json> saveSessionSettings(
    String id,
    Json settings, {
    String node = 'local',
  }) => _request(
    'PATCH',
    '/api/sessions/${Uri.encodeComponent(id)}',
    body: {'settings': settings},
    node: node,
  );

  /// The machine's live hardware numbers. A device older than this feature
  /// answers 404 (an [ApiException] with that status).
  Future<MachineStats> machineStats({String node = 'local'}) async =>
      MachineStats.fromJson(await _request('GET', '/api/stats', node: node));

  Future<Json> files(String path, {String node = 'local'}) => _request(
    'GET',
    '/api/files?path=${Uri.encodeQueryComponent(path)}',
    node: node,
  );

  Future<Json> uploadFile(
    String directory,
    String name,
    Uint8List bytes, {
    String node = 'local',
  }) async {
    final uri = _uri(
      '/api/files/upload?dir=${Uri.encodeQueryComponent(directory)}&name=${Uri.encodeQueryComponent(name)}',
      node,
    );
    final request = http.Request('POST', uri)
      ..headers.addAll({
        'Accept': 'application/json',
        'Content-Type': 'application/octet-stream',
        'X-CSRF-Token': csrf,
        if (_cookie != null) 'Cookie': _cookie!,
      })
      ..bodyBytes = bytes;
    final response = await http.Response.fromStream(
      await _client.send(request),
    );
    final payload =
        jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException(
        payload['error']?.toString() ?? 'HTTP ${response.statusCode}',
      );
    }
    return payload;
  }

  Future<Uint8List> downloadFile(String path, {String node = 'local'}) async {
    final req =
        http.Request(
            'GET',
            _uri(
              '/api/files/download?path=${Uri.encodeQueryComponent(path)}',
              node,
            ),
          )
          ..headers.addAll({
            'Accept': '*/*',
            if (_cookie != null) 'Cookie': _cookie!,
          });
    final response = await http.Response.fromStream(await _client.send(req));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException('HTTP ${response.statusCode}');
    }
    return response.bodyBytes;
  }

  Future<Json> renameFile(String path, String name, {String node = 'local'}) =>
      _request(
        'POST',
        '/api/files/rename',
        body: {'path': path, 'name': name},
        node: node,
      );
  Future<Json> deleteFile(String path, {String node = 'local'}) =>
      _request('POST', '/api/files/delete', body: {'path': path}, node: node);

  Future<Json> createTerminal(
    String cwd,
    int cols,
    int rows, {
    String node = 'local',
  }) => _request(
    'POST',
    '/api/terminals',
    body: {'cwd': cwd, 'cols': cols, 'rows': rows},
    node: node,
  );
  Future<void> terminalInput(
    String id,
    String data, {
    String node = 'local',
  }) async {
    await _request(
      'POST',
      '/api/terminals/${Uri.encodeComponent(id)}/input',
      body: {'data': data},
      node: node,
    );
  }

  Future<void> terminalResize(
    String id,
    int cols,
    int rows, {
    String node = 'local',
  }) async {
    await _request(
      'POST',
      '/api/terminals/${Uri.encodeComponent(id)}/resize',
      body: {'cols': cols, 'rows': rows},
      node: node,
    );
  }

  Future<void> endTerminal(String id, {String node = 'local'}) async {
    await _request(
      'DELETE',
      '/api/terminals/${Uri.encodeComponent(id)}',
      node: node,
    );
  }

  Stream<Json> terminalOutput(
    String id, {
    int after = 0,
    String node = 'local',
  }) async* {
    final req =
        http.Request(
            'GET',
            _uri(
              '/api/terminals/${Uri.encodeComponent(id)}/stream?after=$after',
              node,
            ),
          )
          ..headers.addAll({
            'Accept': 'text/event-stream',
            if (_cookie != null) 'Cookie': _cookie!,
          });
    final response = await _client.send(req);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException('HTTP ${response.statusCode}');
    }
    final parser = SseParser();
    await for (final chunk in response.stream.transform(utf8.decoder)) {
      parser.add(chunk);
      for (final frame in parser.takeFrames()) {
        if (frame.event == 'out' || frame.event == 'exit') {
          yield {...decodeSseData(frame), 'event': frame.event};
        }
      }
    }
  }

  Future<void> downloadFileTo(
    String path,
    File destination, {
    String node = 'local',
  }) async {
    final req =
        http.Request(
            'GET',
            _uri(
              '/api/files/download?path=${Uri.encodeQueryComponent(path)}',
              node,
            ),
          )
          ..headers.addAll({
            'Accept': '*/*',
            if (_cookie != null) 'Cookie': _cookie!,
          });
    final response = await _client.send(req);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final body = await response.stream.bytesToString();
      throw HttpException('HTTP ${response.statusCode}: $body');
    }
    final sink = destination.openWrite();
    await response.stream.pipe(sink);
  }

  Future<ConversationEvent> event(
    String id,
    int seq, {
    String node = 'local',
  }) async {
    final data = await _request(
      'GET',
      '/api/sessions/${Uri.encodeComponent(id)}/events/$seq',
      node: node,
    );
    return ConversationEvent.fromJson(Json.from(data['event'] as Map));
  }

  /// Untruncated payload of a tool event whose stored copy is a preview.
  /// Throws (404) when the node can no longer find the original.
  Future<Json> eventFull(String id, int seq, {String node = 'local'}) async {
    final data = await _request(
      'GET',
      '/api/sessions/${Uri.encodeComponent(id)}/events/$seq/full',
      node: node,
    );
    return Json.from(data['payload'] as Map);
  }

  Future<({List<ConversationEvent> events, bool hasMore})> eventsPage(
    String id, {
    int? before,
    bool tail = false,
    int turns = 10,
    int limit = 400,
    String node = 'local',
  }) async {
    final q = before != null
        ? '?before=$before&turns=$turns&limit=$limit'
        : tail
        ? '?tail=1&turns=$turns&limit=$limit'
        : '?after=0&limit=$limit';
    final d = await _request(
      'GET',
      '/api/sessions/${Uri.encodeComponent(id)}/events$q',
      node: node,
    );
    return (
      events: _list(d['events'], ConversationEvent.fromJson),
      hasMore: d['has_more'] == true,
    );
  }

  Future<List<ConversationEvent>> events(
    String id, {
    int? after,
    bool tail = false,
    String node = 'local',
  }) async {
    final q = tail
        ? '?tail=1&turns=10&limit=400'
        : '?after=${after ?? 0}&limit=500';
    final d = await _request(
      'GET',
      '/api/sessions/${Uri.encodeComponent(id)}/events$q',
      node: node,
    );
    return _list(d['events'], ConversationEvent.fromJson);
  }

  Future<Task> send(
    String id,
    String text, {
    required String profile,
    String node = 'local',
  }) async {
    final d = await _request(
      'POST',
      '/api/sessions/${Uri.encodeComponent(id)}/messages',
      body: {
        'text': text,
        'profile': profile,
        'request_id': DateTime.now().microsecondsSinceEpoch.toString(),
      },
      node: node,
    );
    return Task.fromJson({
      ...?d['task'] as Map?,
      if (d['session'] is Map) '_session': d['session'],
      if (d.containsKey('queue_ahead')) 'queue_ahead': d['queue_ahead'],
      if (d.containsKey('queue_position'))
        'queue_position': d['queue_position'],
    });
  }

  Future<List<ConversationEvent>> catchUp(
    String id,
    int after, {
    String node = 'local',
  }) async {
    final out = <ConversationEvent>[];
    var cursor = after;
    while (true) {
      final d = await _request(
        'GET',
        '/api/sessions/${Uri.encodeComponent(id)}/events?after=$cursor&limit=500',
        node: node,
      );
      final batch = _list(d['events'], ConversationEvent.fromJson);
      out.addAll(batch.where((e) => e.seq > cursor));
      if (batch.isNotEmpty) cursor = batch.last.seq;
      if (d['has_more'] != true || batch.isEmpty) break;
    }
    return out;
  }

  // ---- Groups -------------------------------------------------------------

  String _g(String id) => '/api/groups/${Uri.encodeComponent(id)}';

  Future<List<Group>> groups({String node = 'local'}) async {
    final d = await _request('GET', '/api/groups', node: node);
    return _list(d['groups'], Group.fromJson);
  }

  Future<Group> createGroup({
    required String title,
    required String cwd,
    required List<Json> members,
    Json? settings,
    String node = 'local',
  }) async {
    final d = await _request(
      'POST',
      '/api/groups',
      body: {
        'title': title,
        'cwd': cwd,
        'members': members,
        if (settings != null) 'settings': settings,
      },
      node: node,
    );
    return Group.fromJson(Json.from(d['group'] as Map));
  }

  Future<Group> group(String id, {String node = 'local'}) async {
    final d = await _request('GET', _g(id), node: node);
    return Group.fromJson(Json.from((d['group'] ?? d) as Map));
  }

  Future<Group> patchGroup(
    String id,
    Json patch, {
    String node = 'local',
  }) async {
    final d = await _request('PATCH', _g(id), body: patch, node: node);
    return Group.fromJson(Json.from((d['group'] ?? d) as Map));
  }

  Future<void> deleteGroup(String id, {String node = 'local'}) async {
    await _request('DELETE', _g(id), node: node);
  }

  Future<({List<GroupEvent> events, bool hasMore})> groupEvents(
    String id, {
    int? after,
    int? before,
    int limit = 200,
    String node = 'local',
  }) async {
    // Neither cursor: the newest page (has_more says older ones exist).
    final q = before != null
        ? '?before=$before&limit=$limit'
        : after != null
        ? '?after=$after&limit=$limit'
        : '?limit=$limit';
    final d = await _request('GET', '${_g(id)}/events$q', node: node);
    return (
      events: _list(d['events'], GroupEvent.fromJson),
      hasMore: d['has_more'] == true,
    );
  }

  Future<GroupEvent?> sendGroupMessage(
    String id,
    String text, {
    String? requestId,
    String node = 'local',
  }) async {
    final d = await _request(
      'POST',
      '${_g(id)}/messages',
      body: {
        'text': text,
        'request_id':
            requestId ?? DateTime.now().microsecondsSinceEpoch.toString(),
      },
      node: node,
    );
    return d['event'] is Map
        ? GroupEvent.fromJson(Json.from(d['event'] as Map))
        : null;
  }

  /// Plain action posts: `continue`, `stop`, `resume`, `merge`.
  Future<void> groupAction(
    String id,
    String action, {
    String node = 'local',
  }) async {
    await _request('POST', '${_g(id)}/$action', body: const {}, node: node);
  }

  Future<void> approveGroupPlan(
    String id,
    int planSeq, {
    String? editedText,
    String mode = 'execute',
    String node = 'local',
  }) async {
    await _request(
      'POST',
      '${_g(id)}/approve',
      body: {
        'plan_seq': planSeq,
        'mode': mode,
        if (editedText != null) 'edited_text': editedText,
      },
      node: node,
    );
  }

  Future<void> rejectGroupPlan(
    String id,
    String note, {
    String node = 'local',
  }) async {
    await _request(
      'POST',
      '${_g(id)}/approve',
      body: {'reject': true, 'note': note},
      node: node,
    );
  }

  /// Live group events. [onGroup] receives the refreshed group snapshot.
  Stream<GroupEvent> watchGroup(
    String id, {
    int after = 0,
    String node = 'local',
    Duration retry = const Duration(seconds: 2),
    void Function(Group)? onGroup,
  }) {
    final abort = Completer<void>();
    late final StreamController<GroupEvent> controller;
    controller = StreamController<GroupEvent>(
      onListen: () async {
        try {
          await _watchGroup(id, after, node, retry, onGroup, abort).forEach((
            event,
          ) {
            if (!abort.isCompleted) controller.add(event);
          });
        } finally {
          unawaited(controller.close());
        }
      },
      onCancel: abort.complete,
    );
    return controller.stream;
  }

  Stream<GroupEvent> _watchGroup(
    String id,
    int after,
    String node,
    Duration retry,
    void Function(Group)? onGroup,
    Completer<void> abort,
  ) async* {
    var cursor = after;
    while (!abort.isCompleted) {
      try {
        final req =
            http.AbortableRequest(
                'GET',
                _uri('${_g(id)}/stream?after=$cursor', node),
                abortTrigger: abort.future,
              )
              ..followRedirects = false
              ..headers.addAll({
                'Accept': 'text/event-stream',
                'Last-Event-ID': '$cursor',
                if (_cookie != null) 'Cookie': _cookie!,
              });
        final response = await _client.send(req);
        if (response.statusCode < 200 || response.statusCode >= 300) {
          throw HttpException('SSE HTTP ${response.statusCode}');
        }
        final parser = SseParser();
        await for (final chunk in response.stream.transform(utf8.decoder)) {
          parser.add(chunk);
          for (final frame in parser.takeFrames()) {
            switch (frame.event) {
              case 'hello':
                final high =
                    (decodeSseData(frame)['last_seq'] as num?)?.toInt() ??
                    cursor;
                var more = high > cursor;
                while (more) {
                  final page = await groupEvents(
                    id,
                    after: cursor,
                    limit: 500,
                    node: node,
                  );
                  for (final event in page.events) {
                    if (event.seq > cursor) {
                      cursor = event.seq;
                      yield event;
                    }
                  }
                  more = page.hasMore && page.events.isNotEmpty;
                }
              case 'group':
                final data = decodeSseData(frame);
                final raw = data['group'];
                onGroup?.call(
                  Group.fromJson(raw is Map ? Json.from(raw) : data),
                );
              case 'message':
                final event = GroupEvent.fromJson(decodeSseData(frame));
                if (event.seq > cursor) {
                  cursor = event.seq;
                  yield event;
                }
              case 'error':
                throw HttpException(
                  decodeSseData(frame)['error']?.toString() ?? 'Stream error',
                );
            }
          }
        }
      } catch (_) {
        // Fall through to the retry delay below.
      }
      if (!abort.isCompleted) {
        await Future.any([Future<void>.delayed(retry), abort.future]);
      }
    }
  }

  Stream<ConversationEvent> watch(
    String id, {
    int after = 0,
    String node = 'local',
    Duration retry = const Duration(seconds: 2),
    void Function(Json)? onHello,
    void Function(Json)? onTasks,
    void Function(String)? onError,
  }) {
    final abort = Completer<void>();
    late final StreamController<ConversationEvent> controller;
    controller = StreamController<ConversationEvent>(
      onListen: () async {
        try {
          await _watch(
            id,
            after,
            node,
            retry,
            onHello,
            onTasks,
            onError,
            abort,
          ).forEach((event) {
            if (!abort.isCompleted) controller.add(event);
          });
        } finally {
          unawaited(controller.close());
        }
      },
      onCancel: abort.complete,
    );
    return controller.stream;
  }

  Stream<ConversationEvent> _watch(
    String id,
    int after,
    String node,
    Duration retry,
    void Function(Json)? onHello,
    void Function(Json)? onTasks,
    void Function(String)? onError,
    Completer<void> abort,
  ) async* {
    var cursor = after;
    while (!abort.isCompleted) {
      try {
        final req =
            http.AbortableRequest(
                'GET',
                _uri(
                  '/api/sessions/${Uri.encodeComponent(id)}/stream?after=$cursor',
                  node,
                ),
                abortTrigger: abort.future,
              )
              ..followRedirects = false
              ..headers.addAll({
                'Accept': 'text/event-stream',
                'Last-Event-ID': '$cursor',
                if (_cookie != null) 'Cookie': _cookie!,
              });
        final response = await _client.send(req);
        if (response.statusCode < 200 || response.statusCode >= 300) {
          await authenticate();
          throw HttpException('SSE HTTP ${response.statusCode}');
        }
        final parser = SseParser();
        await for (final chunk in response.stream.transform(utf8.decoder)) {
          parser.add(chunk);
          for (final frame in parser.takeFrames()) {
            if (frame.event == 'hello') {
              final hello = decodeSseData(frame);
              onHello?.call(hello);
              final high = (hello['last_seq'] as num?)?.toInt() ?? cursor;
              if (high > cursor) {
                for (final event in await catchUp(id, cursor, node: node)) {
                  if (event.seq > cursor) {
                    cursor = event.seq;
                    yield event;
                  }
                }
              }
            } else if (frame.event == 'tasks' || frame.event == 'error') {
              if (frame.event == 'tasks') onTasks?.call(decodeSseData(frame));
              if (frame.event == 'error') {
                final message =
                    decodeSseData(frame)['error']?.toString() ?? 'Stream error';
                onError?.call(message);
                throw HttpException(message);
              }
            } else if (frame.event == 'message') {
              final event = ConversationEvent.fromJson(decodeSseData(frame));
              if (event.seq > cursor) {
                cursor = event.seq;
                yield event;
              }
            }
          }
        }
        await authenticate();
      } catch (_) {
        if (!abort.isCompleted) {
          await Future.any([Future<void>.delayed(retry), abort.future]);
        }
      }
    }
  }
}

List<T> _list<T>(dynamic v, T Function(Json) parse) =>
    (v as List? ?? const []).map((e) => parse(Json.from(e as Map))).toList();
List<Json> _jsonList(dynamic v) =>
    (v as List? ?? const []).map((e) => Json.from(e as Map)).toList();
