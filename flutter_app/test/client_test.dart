import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rymesh_app/api/client.dart';

const jsonHeaders = {'content-type': 'application/json; charset=utf-8'};

void main() {
  for (final (status, body, headers, message) in [
    (302, '<a href="/">Found</a>', {'content-type': 'text/html'}, 'HTTP 302'),
    (
      502,
      '<html>Bad Gateway</html>',
      {'content-type': 'text/html'},
      'HTTP 502',
    ),
    (204, '', <String, String>{}, 'Unexpected console response (HTTP 204)'),
    (
      200,
      '<html>Sign in</html>',
      {'content-type': 'text/html'},
      'Unexpected console response (HTTP 200)',
    ),
    (401, '{"error":"登录已过期"}', jsonHeaders, '登录已过期'),
    (403, '{"error":"CSRF rejected"}', jsonHeaders, 'CSRF rejected'),
    (403, '{', jsonHeaders, 'HTTP 403'),
  ]) {
    test('console response $status: $message', () async {
      final api = RymeshApi(
        'http://example.test',
        client: MockClient(
          (_) async => http.Response(body, status, headers: headers),
        ),
      );
      addTearDown(api.close);
      await expectLater(
        api.nodes(),
        throwsA(
          isA<HttpException>().having((e) => e.message, 'message', message),
        ),
      );
    });
  }

  test('an invalid ticket can redirect without signing in', () async {
    final api = RymeshApi(
      'http://example.test',
      client: MockClient(
        (request) async => request.url.path == '/api/session'
            ? http.Response(
                '{"authenticated":false}',
                200,
                headers: jsonHeaders,
              )
            : http.Response('', 302),
      ),
    );
    addTearDown(api.close);
    await expectLater(
      api.loginWithTicket('used'),
      throwsA(
        isA<HttpException>().having(
          (e) => e.message,
          'message',
          'Login expired',
        ),
      ),
    );
    expect(api.sessionCookie, isNull);
  });

  test('ticket login stores session cookie and writes send CSRF', () async {
    final seen = <http.Request>[];
    final client = MockClient((request) async {
      seen.add(request);
      if (request.url.path.endsWith('/api/login/ticket')) {
        return http.Response(
          '<a href="/">Found</a>',
          302,
          headers: {
            'content-type': 'text/html',
            'set-cookie':
                'rymesh_session=abc; Path=/; HttpOnly, other=x; Path=/',
          },
        );
      }
      if (request.url.path == '/api/session') {
        return http.Response(
          jsonEncode({'authenticated': true, 'csrf': 'csrf-value'}),
          200,
          headers: jsonHeaders,
        );
      }
      if (request.url.path.endsWith('/messages')) {
        return http.Response(
          jsonEncode({
            'task': {'id': 't', 'session_id': 's', 'status': 'running'},
          }),
          202,
          headers: jsonHeaders,
        );
      }
      return http.Response('{}', 200);
    });
    final api = RymeshApi('http://example.test', client: client);
    await api.loginWithTicket('once');
    expect(api.sessionCookie, 'rymesh_session=abc');
    await api.send('s', 'hello', profile: 'manual');
    expect(jsonDecode(seen.last.body)['profile'], 'manual');
    expect(seen.first.followRedirects, isFalse);
    expect(seen.last.headers['cookie'], 'rymesh_session=abc');
    expect(seen.last.headers['x-csrf-token'], 'csrf-value');
  });

  test('file and terminal helper routes work', () async {
    final seen = <http.Request>[];
    final client = MockClient((request) async {
      seen.add(request);
      if (request.url.path.endsWith('/stream')) {
        return http.Response(
          'event: exit\ndata: {}\n\n',
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        );
      }
      if (request.url.path.endsWith('/download')) {
        return http.Response('bytes', 200);
      }
      return http.Response(
        '{"id":"term","path":"/tmp/file","name":"file","size":5}',
        200,
        headers: jsonHeaders,
      );
    });
    final api = RymeshApi(
      'http://example.test',
      client: client,
      cookie: 'rymesh_session=x',
    )..csrf = 'csrf';
    addTearDown(api.close);
    await api.files('/tmp');
    await api.uploadFile('/tmp', 'file', Uint8List.fromList([1, 2]));
    expect(await api.downloadFile('/tmp/file'), [98, 121, 116, 101, 115]);
    await api.renameFile('/tmp/file', 'renamed');
    await api.deleteFile('/tmp/renamed');
    expect((await api.createTerminal('/tmp', 80, 24))['id'], 'term');
    expect((await api.terminalOutput('term').first)['event'], 'exit');
    await api.terminalInput('term', 'echo');
    await api.terminalResize('term', 100, 30);
    await api.endTerminal('term');
    expect(
      seen.map((request) => request.url.path),
      containsAll([
        '/api/files',
        '/api/files/upload',
        '/api/files/download',
        '/api/files/rename',
        '/api/files/delete',
        '/api/terminals',
        '/api/terminals/term/stream',
        '/api/terminals/term/input',
        '/api/terminals/term/resize',
        '/api/terminals/term',
      ]),
    );
  });

  test(
    'node discovery stays on hub and selected API uses relay path',
    () async {
      final paths = <String>[];
      final api = RymeshApi(
        'http://example.test',
        client: MockClient((request) async {
          paths.add(request.url.path);
          return http.Response(
            jsonEncode(
              request.url.path == '/api/nodes'
                  ? {
                      'nodes': [
                        {'id': 'n1', 'name': 'Node', 'online': true},
                      ],
                      'current': 'n1',
                    }
                  : {'agents': [], 'sessions': [], 'config': {}},
            ),
            200,
            headers: jsonHeaders,
          );
        }),
      );
      final nodes = await api.nodes();
      expect(nodes.nodes.single.online, isTrue);
      await api.bootstrap(node: 'n1');
      expect(paths, ['/api/nodes', '/n/n1/api/bootstrap']);
    },
  );

  test(
    'session list, create and event paging use console API shapes',
    () async {
      final paths = <String>[];
      final api = RymeshApi(
        'http://example.test',
        client: MockClient((request) async {
          paths.add(request.url.toString());
          if (request.url.path == '/api/sessions' && request.method == 'GET') {
            return http.Response(
              jsonEncode({
                'sessions': [
                  {'id': 's', 'agent': 'codex', 'cwd': '/repo'},
                ],
              }),
              200,
              headers: jsonHeaders,
            );
          }
          if (request.url.path == '/api/sessions' && request.method == 'POST') {
            return http.Response(
              jsonEncode({
                'session': {'id': 'new', 'agent': 'codex', 'cwd': '/repo'},
              }),
              201,
              headers: jsonHeaders,
            );
          }
          return http.Response(
            jsonEncode({
              'events': [
                {
                  'seq': 4,
                  'kind': 'assistant',
                  'payload': {'text': 'ok'},
                },
              ],
              'has_more': false,
            }),
            200,
            headers: jsonHeaders,
          );
        }),
      );
      expect(
        (await api.sessions(agent: 'codex', query: 'hello')).single.id,
        's',
      );
      expect((await api.createSession(agent: 'codex', cwd: '/repo')).id, 'new');
      expect((await api.events('s', after: 3)).single.seq, 4);
      expect(paths.first, contains('agent=codex'));
      expect(paths.last, contains('after=3'));
    },
  );

  test('catch up pages until has_more is false', () async {
    var calls = 0;
    final api = RymeshApi(
      'http://example.test',
      client: MockClient((request) async {
        calls++;
        final seq = calls;
        return http.Response(
          jsonEncode({
            'events': [
              {
                'seq': seq,
                'kind': 'assistant',
                'payload': {'text': 'x'},
              },
            ],
            'has_more': calls < 3,
          }),
          200,
          headers: jsonHeaders,
        );
      }),
    );
    final events = await api.catchUp('s', 0);
    expect(events.map((e) => e.seq), [1, 2, 3]);
    expect(calls, 3);
  });

  test(
    'SSE resume catches up, deduplicates, and requests after cursor',
    () async {
      final requests = <http.Request>[];
      var streamCalls = 0;
      final api = RymeshApi(
        'http://example.test',
        client: MockClient((request) async {
          requests.add(request);
          if (request.url.path.endsWith('/stream')) {
            streamCalls++;
            if (streamCalls == 1) {
              return http.Response(
                'event: hello\ndata: {"last_seq":3}\n\nevent: message\nid: 3\ndata: {"seq":3,"kind":"assistant","payload":{"text":"three"}}\n\nevent: tasks\ndata: {"tasks":[]}\n\nevent: error\ndata: {"error":"reconnect"}\n\n',
                200,
                headers: {'content-type': 'text/event-stream'},
              );
            }
            return http.Response(
              'event: hello\ndata: {"last_seq":3}\n\n',
              200,
              headers: {'content-type': 'text/event-stream'},
            );
          }
          if (request.url.path.endsWith('/events')) {
            return http.Response(
              jsonEncode({
                'events': [
                  {'seq': 1, 'kind': 'user', 'payload': {}},
                  {'seq': 2, 'kind': 'assistant', 'payload': {}},
                  {'seq': 3, 'kind': 'assistant', 'payload': {}},
                ],
                'has_more': false,
              }),
              200,
              headers: jsonHeaders,
            );
          }
          return http.Response(
            jsonEncode({'authenticated': true, 'csrf': 'x'}),
            200,
            headers: jsonHeaders,
          );
        }),
      );
      final iterator = api.watch('s', retry: Duration.zero).take(3).toList();
      final events = await iterator.timeout(const Duration(seconds: 2));
      expect(events.map((e) => e.seq), [1, 2, 3]);
      expect(
        requests
            .where((r) => r.url.path.endsWith('/stream'))
            .first
            .headers['last-event-id'],
        '0',
      );
      expect(
        requests
            .where((r) => r.url.path.endsWith('/events'))
            .first
            .url
            .queryParameters['after'],
        '0',
      );
    },
  );
}
