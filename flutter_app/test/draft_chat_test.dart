import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/api/client.dart';
import 'package:rymesh_app/ui/screens/chat_screen.dart';
import 'package:rymesh_app/ui/theme.dart';

void main() {
  testWidgets('a draft creates no session until the first message is sent', (
    tester,
  ) async {
    final requests = <String>[];
    final api = RymeshApi(
      'http://fixture.invalid',
      client: MockClient((request) async {
        requests.add('${request.method} ${request.url.path}');
        if (request.method == 'POST' && request.url.path == '/api/sessions') {
          expect(jsonDecode(request.body), containsPair('cwd', '/work/new'));
          return http.Response(
            jsonEncode({
              'session': {'id': 'made', 'agent': 'codex', 'cwd': '/work/new'},
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.url.path.endsWith('/stream')) {
          return http.Response('', 404);
        }
        return http.Response(
          jsonEncode({
            'session': {'id': 'made'},
            'events': [],
            'permissions': [],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(api.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: RymeshTheme.light,
        home: ChatScreen.draft(
          api: api,
          agent: 'codex',
          cwd: '/work/default',
          node: 'local',
          profile: 'read-only',
          agentLabel: 'Codex',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(requests.where((r) => r.startsWith('POST ')), isEmpty);
    expect(find.byKey(const Key('draft-cwd-chip')), findsOneWidget);
    expect(find.text('default'), findsOneWidget);

    await tester.tap(find.byKey(const Key('draft-cwd-chip')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('draft-cwd-field')),
      '/work/new',
    );
    await tester.tap(find.byKey(const Key('draft-cwd-save')));
    await tester.pumpAndSettle();
    expect(find.text('new'), findsOneWidget);
    expect(requests.where((r) => r.startsWith('POST ')), isEmpty);

    await tester.enterText(find.byKey(const Key('composer-field')), 'hello');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('send-button')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(requests.where((r) => r == 'POST /api/sessions'), hasLength(1));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });
}
