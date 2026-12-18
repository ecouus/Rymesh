import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/api/client.dart';
import 'package:rymesh_app/api/models.dart';
import 'package:rymesh_app/ui/screens/chat_screen.dart';

void main() {
  testWidgets('reply actions resend the original prompt and read the reply', (
    tester,
  ) async {
    final speechCalls = <MethodCall>[];
    final spoken = Completer<void>();
    final messenger = tester.binding.defaultBinaryMessenger;
    const speech = MethodChannel('dev.rymesh.app/speech');
    messenger.setMockMethodCallHandler(speech, (call) async {
      speechCalls.add(call);
      if (call.method == 'speak') await spoken.future;
      if (call.method == 'stop') spoken.complete();
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(speech, null));

    final messages = <Json>[];
    final sendResponse = Completer<http.Response>();
    final api = RymeshApi(
      'http://fixture.invalid',
      client: MockClient((request) async {
        switch (request.url.path) {
          case '/api/sessions/chat':
            return _json({
              'session': {
                'id': 'chat',
                'agent': 'codex',
                'title': 'Session title',
              },
            });
          case '/api/sessions/chat/events':
            return _json({
              'events': [
                {
                  'seq': 1,
                  'task_id': 'old',
                  'kind': 'user',
                  'ts':
                      '${DateTime.now().toIso8601String().split('T').first}T13:14:00',
                  'payload': {'text': 'Original question'},
                },
                {
                  'seq': 2,
                  'task_id': 'old',
                  'kind': 'thinking',
                  'payload': {'text': 'Thinking'},
                },
                {
                  'seq': 3,
                  'task_id': 'old',
                  'kind': 'assistant',
                  'ts':
                      '${DateTime.now().toIso8601String().split('T').first}T13:15:00',
                  'payload': {'text': 'A **formatted** reply.'},
                },
                {
                  'seq': 4,
                  'task_id': 'old',
                  'kind': 'usage',
                  'payload': {
                    'usage': {
                      'context_tokens': 3400,
                      'input_tokens': 3500,
                      'cached_input_tokens': 3100,
                      'tokens_per_second': 50.9,
                    },
                  },
                },
                {
                  'seq': 5,
                  'task_id': 'old',
                  'kind': 'status',
                  'payload': {'status': 'completed'},
                },
              ],
            });
          case '/api/sessions/chat/messages':
            messages.add(jsonDecode(request.body) as Json);
            return sendResponse.future;
          case '/api/sessions/chat/stream':
            return http.Response('', 404);
          default:
            return _json({'permissions': []});
        }
      }),
    );
    addTearDown(api.close);
    await tester.binding.setSurfaceSize(const Size(320, 670));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: ChatScreen(
          api: api,
          session: Session.fromJson({'id': 'chat', 'agent': 'codex'}),
          node: 'local',
          profile: 'read-only',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Session title'), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const Key('chat-agent-detail-button'))).dx,
      lessThan(60),
    );
    for (final key in ['chat-terminal-button', 'chat-files-button']) {
      final button = tester.widget<IconButton>(find.byKey(ValueKey(key)));
      expect(button.style!.backgroundColor!.resolve({}), Colors.transparent);
    }
    final files = tester.getCenter(find.byKey(const Key('chat-files-button')));
    final history = tester.getCenter(
      find.byKey(const Key('chat-history-button')),
    );
    expect(history.dx - files.dx, lessThan(48));
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('13:14'), findsNothing);
    expect(find.text('13:15'), findsNothing);
    expect(find.textContaining('Task ended'), findsNothing);
    expect(find.text('≈50.9 tok/s'), findsOneWidget);
    expect(find.text('Context 3.4K'), findsOneWidget);
    expect(find.text('Cached 3.1K'), findsOneWidget);
    expect(find.text('Input 3.5K'), findsNothing);
    final replyBottom = tester.getBottomLeft(find.byType(MarkdownBody)).dy;
    final regenerateTop = tester
        .getTopLeft(find.byIcon(Icons.refresh_rounded))
        .dy;
    expect(regenerateTop - replyBottom, inInclusiveRange(0, 10));

    final read = find.byKey(const Key('read-aloud'));
    await tester.tap(read);
    await tester.pump();
    expect(speechCalls.single.method, 'speak');
    expect(speechCalls.single.arguments['text'], 'A formatted reply.');
    expect(tester.widget<IconButton>(read).tooltip, 'Stop reading');
    await tester.tap(read);
    await tester.pumpAndSettle();
    expect(speechCalls.last.method, 'stop');
    expect(tester.widget<IconButton>(read).tooltip, 'Read aloud');

    final composer = find.byKey(const Key('composer-field'));
    await tester.enterText(composer, 'Keep this draft');
    final regenerate = find.byKey(const Key('regenerate-reply'));
    await tester.tap(regenerate);
    await tester.pump();
    expect(messages.single['text'], 'Original question');
    expect(tester.widget<IconButton>(regenerate).onPressed, isNull);
    expect(find.text('Keep this draft'), findsOneWidget);
    sendResponse.complete(
      _json({
        'task': {'id': 'new', 'status': 'running'},
      }),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(regenerate).onPressed, isNull);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });
}

http.Response _json(Json body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);
