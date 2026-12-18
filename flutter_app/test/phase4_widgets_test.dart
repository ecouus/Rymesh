import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/api/client.dart';
import 'package:rymesh_app/api/models.dart';
import 'package:rymesh_app/ui/screens/chat_screen.dart';
import 'package:rymesh_app/ui/screens/files_screen.dart';
import 'package:rymesh_app/ui/screens/terminal_screen.dart';
import 'package:rymesh_app/ui/strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  testWidgets(
    'S.tr translates server permission strings in en and preserves zh',
    (tester) async {
      late String enAllowMode;
      late String enAlwaysDetail;
      late String zhAllowMode;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: const [Locale('en'), Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (c) {
              enAllowMode = S.tr(c, '允许，并在本会话自动接受编辑');
              enAlwaysDetail = S.tr(c, 'Bash(touch *)（写入项目本地设置）');
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(enAllowMode, 'Allow, and Accept edits for this session');
      expect(
        enAlwaysDetail,
        'Bash(touch *) (written to project local settings)',
      );

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: const [Locale('en'), Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (c) {
              zhAllowMode = S.tr(c, '允许，并在本会话自动接受编辑');
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(zhAllowMode, '允许，并在本会话自动接受编辑');
    },
  );

  testWidgets(
    'ChatScreen approval card shows clean layout, English options, no raw map, and no duplicate row',
    (tester) async {
      final sse = StreamController<List<int>>();
      addTearDown(sse.close);
      final api = RymeshApi(
        'http://console.test',
        cookie: 'rymesh_session=ok',
        client: MockClient.streaming((req, _) async {
          final path = req.url.path;
          if (path.endsWith('/stream')) {
            sse.add(
              utf8.encode(
                'event: hello\ndata: {"session_id":"s1","last_seq":2}\n\n',
              ),
            );
            return http.StreamedResponse(sse.stream, 200);
          }
          if (path == '/api/sessions/s1') {
            final res = _json({
              'session': {
                'id': 's1',
                'agent': 'claude',
                'cwd': '/tmp',
                'title': '新会话 · Claude Code',
              },
              'tasks': [
                {'id': 't1', 'status': 'waiting_input'},
              ],
              'permissions': [
                {
                  'id': 'p1',
                  'kind': 'permission',
                  'status': 'pending',
                  'tool_name': 'Bash',
                  'description': 'Create empty file',
                  'input': {
                    'command': 'touch hello.txt',
                    'description': 'Create empty file',
                  },
                  'options': [
                    {'id': 'allow', 'label': '允许'},
                    {'id': 'allow_session', 'label': '本会话允许'},
                    {'id': 'allow_mode', 'label': '允许，并在本会话自动接受编辑'},
                    {'id': 'always', 'label': '始终允许'},
                    {'id': 'deny', 'label': '拒绝'},
                    {'id': 'deny_stop', 'label': '拒绝并停止'},
                  ],
                },
              ],
              'settings': <String, dynamic>{},
            });
            return http.StreamedResponse(
              Stream.value(res.bodyBytes),
              res.statusCode,
              headers: res.headers,
            );
          }
          if (path == '/api/sessions/s1/events') {
            final res = _json({
              'events': [
                {
                  'seq': 1,
                  'task_id': 't1',
                  'kind': 'user',
                  'payload': {'text': 'Run touch hello.txt'},
                },
                {
                  'seq': 2,
                  'task_id': 't1',
                  'kind': 'permission',
                  'payload': {
                    'permission_id': 'p1',
                    'tool_name': 'Bash',
                    'input': {'command': 'touch hello.txt'},
                  },
                },
              ],
            });
            return http.StreamedResponse(
              Stream.value(res.bodyBytes),
              res.statusCode,
              headers: res.headers,
            );
          }
          if (path == '/api/permissions') {
            final res = _json({'permissions': <Object>[]});
            return http.StreamedResponse(
              Stream.value(res.bodyBytes),
              res.statusCode,
              headers: res.headers,
            );
          }
          return http.StreamedResponse(Stream.value(utf8.encode('{}')), 200);
        }),
      );
      addTearDown(api.close);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: const [Locale('en'), Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: ChatScreen(
            api: api,
            session: Session.fromJson({
              'id': 's1',
              'agent': 'claude',
              'cwd': '/tmp',
              'title': '新会话 · Claude Code',
            }),
            node: 'local',
            profile: 'manual',
            agentLabel: 'Claude Code',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Approval needed: Terminal'), findsOneWidget);
      expect(find.text('touch hello.txt'), findsOneWidget);
      expect(find.text('Create empty file'), findsOneWidget);
      expect(find.textContaining('{command:'), findsNothing);
      expect(find.text('Allow'), findsOneWidget);
      expect(find.text('Allow for this session'), findsOneWidget);
      expect(
        find.text('Allow, and Accept edits for this session'),
        findsOneWidget,
      );
      expect(find.text('Deny'), findsOneWidget);
      expect(find.text('Deny and stop'), findsOneWidget);
      final denyStop = find.byKey(
        const ValueKey('permission-option-deny_stop'),
      );
      await tester.ensureVisible(denyStop);
      await tester.pumpAndSettle();
      expect(denyStop.hitTestable(), findsOneWidget);
      // No Chinese button labels mixed into English UI.
      expect(find.text('允许'), findsNothing);
      expect(find.text('拒绝'), findsNothing);
      // No duplicated "Permission request · Terminal · Waiting for approval" row.
      expect(find.textContaining('Permission request'), findsNothing);
    },
  );

  testWidgets('ChatScreen single-choice question uses radio buttons', (
    tester,
  ) async {
    final sse = StreamController<List<int>>();
    addTearDown(sse.close);
    final api = RymeshApi(
      'http://console.test',
      cookie: 'rymesh_session=ok',
      client: MockClient.streaming((req, _) async {
        final path = req.url.path;
        if (path.endsWith('/stream')) {
          sse.add(
            utf8.encode(
              'event: hello\ndata: {"session_id":"s2","last_seq":1}\n\n',
            ),
          );
          return http.StreamedResponse(sse.stream, 200);
        }
        if (path == '/api/sessions/s2') {
          final res = _json({
            'session': {
              'id': 's2',
              'agent': 'claude',
              'cwd': '/tmp',
              'title': 'Q',
            },
            'tasks': [
              {'id': 't2', 'status': 'waiting_input'},
            ],
            'permissions': [
              {
                'id': 'q1',
                'kind': 'question',
                'status': 'pending',
                'tool_name': 'AskUserQuestion',
                'questions': [
                  {
                    'id': 'Pick a color',
                    'header': 'Color',
                    'question': 'Pick a color',
                    'multi': false,
                    'other': true,
                    'options': [
                      {'label': 'Red', 'description': 'Warm'},
                      {'label': 'Blue', 'description': 'Cool'},
                    ],
                  },
                ],
              },
            ],
            'settings': <String, dynamic>{},
          });
          return http.StreamedResponse(
            Stream.value(res.bodyBytes),
            res.statusCode,
            headers: res.headers,
          );
        }
        if (path == '/api/sessions/s2/events') {
          final res = _json({'events': <Object>[]});
          return http.StreamedResponse(
            Stream.value(res.bodyBytes),
            res.statusCode,
            headers: res.headers,
          );
        }
        if (path == '/api/permissions') {
          final res = _json({'permissions': <Object>[]});
          return http.StreamedResponse(
            Stream.value(res.bodyBytes),
            res.statusCode,
            headers: res.headers,
          );
        }
        return http.StreamedResponse(Stream.value(utf8.encode('{}')), 200);
      }),
    );
    addTearDown(api.close);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: ChatScreen(
          api: api,
          session: Session.fromJson({
            'id': 's2',
            'agent': 'claude',
            'cwd': '/tmp',
            'title': 'Q',
          }),
          node: 'local',
          profile: 'manual',
          agentLabel: 'Claude Code',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('The agent has a question'), findsOneWidget);
    expect(find.text('Pick a color'), findsOneWidget);
    expect(find.byType(RadioListTile<int>), findsNWidgets(2));
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(find.textContaining('[{question:'), findsNothing);
  });

  testWidgets('FilesScreen navigates folders, renames, and deletes', (
    tester,
  ) async {
    var currentEntries = [
      {'name': 'sub', 'dir': true, 'size': 0, 'mtime': ''},
      {'name': 'note.txt', 'dir': false, 'size': 2048, 'mtime': ''},
    ];
    final api = RymeshApi(
      'http://console.test',
      cookie: 'rymesh_session=ok',
      client: MockClient((req) async {
        if (req.url.path == '/api/files') {
          final p = req.url.queryParameters['path'] ?? '/work';
          if (p == '/work/sub') {
            return _json({
              'path': '/work/sub',
              'parent': '/work',
              'entries': <Object>[],
              'truncated': false,
            });
          }
          return _json({
            'path': '/work',
            'parent': '/',
            'entries': currentEntries,
            'truncated': false,
          });
        }
        if (req.url.path == '/api/files/rename') {
          final body = jsonDecode(req.body) as Map;
          currentEntries = [
            {'name': 'sub', 'dir': true, 'size': 0, 'mtime': ''},
            {'name': body['name'], 'dir': false, 'size': 2048, 'mtime': ''},
          ];
          return _json({'path': '/work/${body['name']}'});
        }
        if (req.url.path == '/api/files/delete') {
          currentEntries = [
            {'name': 'sub', 'dir': true, 'size': 0, 'mtime': ''},
          ];
          return _json({'ok': true});
        }
        return _json({});
      }),
    );
    addTearDown(api.close);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: FilesScreen(api: api, node: 'local', initialPath: '/work'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('note.txt'), findsOneWidget);
    expect(find.text('2.0 KB'), findsOneWidget);

    // Tapping folder navigates into it.
    await tester.tap(find.text('sub'));
    await tester.pumpAndSettle();
    expect(find.text('Empty folder'), findsOneWidget);

    // Go back up.
    await tester.tap(find.text('Up'));
    await tester.pumpAndSettle();
    expect(find.text('note.txt'), findsOneWidget);

    // Rename note.txt -> renamed.txt.
    await tester.tap(find.byKey(const ValueKey('file-more-note.txt')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('rename-field')),
      'renamed.txt',
    );
    await tester.tap(find.byKey(const Key('confirm-rename-button')));
    await tester.pumpAndSettle();
    expect(find.text('renamed.txt'), findsOneWidget);

    // Delete renamed.txt.
    await tester.tap(find.byKey(const ValueKey('file-more-renamed.txt')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-delete-button')));
    await tester.pumpAndSettle();
    expect(find.text('renamed.txt'), findsNothing);
  });

  testWidgets('the chat toolbar opens the terminal on the selected node', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'terminal:mac:server': 'other-directory',
    });
    final create = Completer<http.Response>();
    final output = StreamController<List<int>>();
    final cwd = <String>[];
    final inputs = <String>[];
    final api = RymeshApi(
      'http://console.test',
      client: MockClient.streaming((request, body) async {
        final path = request.url.path;
        if (path == '/n/mac/api/terminals') {
          final json = jsonDecode(await body.bytesToString()) as Json;
          cwd.add(json['cwd'] as String);
          return _streamed(await create.future);
        }
        if (path == '/n/mac/api/terminals/new/input') {
          final json = jsonDecode(await body.bytesToString()) as Json;
          inputs.add(json['data'] as String);
        }
        if (path == '/n/mac/api/terminals/new/stream') {
          return http.StreamedResponse(output.stream, 200);
        }
        return _streamed(_json({}));
      }),
    );
    addTearDown(api.close);
    addTearDown(() => unawaited(output.close()));
    await tester.pumpWidget(
      MaterialApp(
        home: ChatScreen.draft(
          api: api,
          agent: 'codex',
          cwd: '~',
          node: 'mac',
          profile: 'read-only',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('chat-terminal-button')));
    await tester.pumpAndSettle();
    expect(find.byType(TerminalScreen), findsOneWidget);
    expect(cwd, ['']);

    await tester.tap(find.text('Esc'));
    await tester.pump();
    expect(inputs, isEmpty);
    create.complete(_json({'id': 'new', 'cwd': '/Users/dev'}));
    await tester.pumpAndSettle();
    expect(inputs, [String.fromCharCode(27)]);
    expect(find.text('/Users/dev'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'ending the terminal sends DELETE even while the output stream is opening',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final stream = Completer<http.StreamedResponse>();
      final firstClose = Completer<http.Response>();
      var closeRequests = 0;
      final api = RymeshApi(
        'http://console.test',
        client: MockClient.streaming((request, _) async {
          switch ((request.method, request.url.path)) {
            case ('POST', '/api/terminals'):
              return _streamed(_json({'id': 'term-1', 'cwd': '/work'}));
            case ('GET', '/api/terminals/term-1/stream'):
              return stream.future;
            case ('DELETE', '/api/terminals/term-1'):
              closeRequests++;
              return _streamed(
                closeRequests == 1
                    ? await firstClose.future
                    : _json({'ok': true}),
              );
            default:
              return _streamed(_json({}));
          }
        }),
      );
      addTearDown(api.close);
      addTearDown(() {
        if (!stream.isCompleted) stream.complete(_streamed(_json({}, 404)));
        if (!firstClose.isCompleted) firstClose.complete(_json({'ok': true}));
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => TerminalScreen(
                      api: api,
                      node: 'local',
                      cwd: '/work',
                      sessionId: 's1',
                    ),
                  ),
                ),
                child: const Text('Open terminal'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open terminal'));
      await tester.pumpAndSettle();
      final end = find.byKey(const Key('end-terminal-button'));
      await tester.tap(end);
      await tester.pump();
      expect(closeRequests, 1);
      expect(
        find.descendant(
          of: end,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );

      firstClose.complete(_json({'error': 'Connection unavailable'}, 503));
      await tester.pumpAndSettle();
      expect(find.textContaining('Connection unavailable'), findsOneWidget);
      expect(
        (await SharedPreferences.getInstance()).getString('terminal:local:s1'),
        'term-1',
      );

      await tester.tap(end);
      await tester.pumpAndSettle();
      expect(closeRequests, 2);
      expect(find.text('Open terminal'), findsOneWidget);
      expect(
        (await SharedPreferences.getInstance()).getString('terminal:local:s1'),
        isNull,
      );
      stream.complete(_streamed(_json({}, 404)));
      await tester.pump();
    },
  );

  testWidgets('TerminalScreen streams output once and supports key row', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    var streamRequests = 0;
    final inputs = <String>[];
    final controller = StreamController<List<int>>();
    addTearDown(controller.close);

    final api = RymeshApi(
      'http://console.test',
      cookie: 'rymesh_session=ok',
      client: MockClient.streaming((req, bodyStream) async {
        if (req.url.path == '/api/terminals' && req.method == 'POST') {
          final res = _json({'id': 'term-1', 'cwd': '/work'});
          return http.StreamedResponse(
            Stream.value(res.bodyBytes),
            200,
            headers: res.headers,
          );
        }
        if (req.url.path == '/api/terminals/term-1/stream') {
          streamRequests++;
          return http.StreamedResponse(controller.stream, 200);
        }
        if (req.url.path == '/api/terminals/term-1/input') {
          final body = jsonDecode(await bodyStream.bytesToString()) as Map;
          inputs.add(body['data'].toString());
          return _streamed(_json({'ok': true}));
        }
        return _streamed(_json({'ok': true}));
      }),
    );
    addTearDown(api.close);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: TerminalScreen(
          api: api,
          node: 'local',
          cwd: '/work',
          sessionId: 's1',
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final b64 = base64Encode(utf8.encode('hello world\r\n'));
    controller.add(utf8.encode('event: out\ndata: {"at":0,"d":"$b64"}\n\n'));
    controller.add(utf8.encode('event: out\ndata: {"at":13,"d":"$b64"}\n\n'));
    await tester.pump(const Duration(milliseconds: 50));

    // Must not reconnect the SSE stream on every output frame.
    expect(streamRequests, 1);

    tester.testTextInput.enterText('echo working');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pump();
    expect(inputs, ['echo working', String.fromCharCode(13)]);

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(inputs.last, String.fromCharCode(13));
    expect(inputs, hasLength(3));

    // Key row: Esc and Fn toggle.
    await tester.tap(find.text('Esc'));
    await tester.pump();
    expect(inputs, contains('\x1b'));

    await tester.tap(find.text('Fn'));
    await tester.pump();
    expect(find.text('F1'), findsOneWidget);
  });
}

http.StreamedResponse _streamed(http.Response response) =>
    http.StreamedResponse(
      Stream.value(response.bodyBytes),
      response.statusCode,
      headers: response.headers,
    );
