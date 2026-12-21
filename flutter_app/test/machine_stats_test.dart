import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/api/client.dart';
import 'package:rymesh_app/api/models.dart';
import 'package:rymesh_app/ui/screens/chat_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

const _stats = {
  'time': 1,
  'os': 'linux',
  'hostname': 'gpu-box',
  'supported': true,
  'cpu': {
    'name': 'AMD EPYC',
    'percent': 34.2,
    'cores': [10.0, 90.0],
  },
  'mem': {'used': 8589934592, 'total': 17179869184, 'percent': 61.0},
  'disks': [
    {'path': '/', 'used': 1073741824, 'total': 10737418240, 'percent': 10.0},
  ],
  'gpus': [
    {
      'name': 'RTX 4090',
      'percent': 92.0,
      'vram_used': 1073741824,
      'vram_total': 4294967296,
    },
  ],
  'uptime': 90000,
};

Future<RymeshApi> _pump(
  WidgetTester tester,
  http.Response Function() stats, {
  List<String>? statsCalls,
}) async {
  final api = RymeshApi(
    'http://fixture.invalid',
    client: MockClient((request) async {
      switch (request.url.path) {
        case '/api/stats':
          statsCalls?.add(request.url.path);
          return stats();
        case '/api/sessions/chat':
          return _json({
            'session': {'id': 'chat', 'agent': 'codex', 'title': 'Chat'},
          });
        case '/api/sessions/chat/events':
          return _json({'events': []});
        case '/api/sessions/chat/stream':
          return http.Response('', 404);
        default:
          return _json({'permissions': []});
      }
    }),
  );
  addTearDown(api.close);
  await tester.binding.setSurfaceSize(const Size(360, 700));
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
  return api;
}

Future<void> _leave(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 3));
}

void main() {
  testWidgets('the stats button opens and closes the card; default is unpinned', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final calls = <String>[];
    await _pump(tester, () => _json(_stats), statsCalls: calls);
    expect(find.byKey(const Key('stats-card')), findsNothing);
    expect(find.byKey(const Key('stats-strip')), findsNothing);
    expect(calls, isEmpty, reason: 'no polling while nothing is visible');

    await tester.tap(find.byKey(const Key('chat-stats-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('stats-card')), findsOneWidget);
    expect(find.text('gpu-box'), findsOneWidget);
    expect(find.text('61%'), findsNothing); // memory is shown as used / total
    expect(find.text('8.0 GB / 16.0 GB'), findsOneWidget);
    expect(find.text('92%'), findsOneWidget);
    expect(find.text('RTX 4090'), findsOneWidget);
    expect(calls, isNotEmpty);
    // The one-time hint about pinning shows on the first open only.
    expect(find.byKey(const Key('stats-pin-hint')), findsOneWidget);
    final switchWidget = tester.widget<Switch>(
      find.byKey(const Key('stats-pin-toggle')),
    );
    expect(switchWidget.value, isFalse);

    // Tapping outside closes it, and polling stops.
    await tester.tapAt(const Offset(180, 600));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('stats-card')), findsNothing);
    final after = calls.length;
    await tester.pump(const Duration(seconds: 6));
    expect(calls.length, after);

    // Open again with the button, close with the button; no hint any more.
    await tester.tap(find.byKey(const Key('chat-stats-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('stats-card')), findsOneWidget);
    expect(find.byKey(const Key('stats-pin-hint')), findsNothing);
    await tester.tap(find.byKey(const Key('chat-stats-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('stats-card')), findsNothing);
    await _leave(tester);
  });

  testWidgets('pinning shows the one-line strip and is remembered', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await _pump(tester, () => _json(_stats));
    await tester.tap(find.byKey(const Key('chat-stats-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('stats-pin-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('stats-strip')), findsOneWidget);
    expect(
      (await SharedPreferences.getInstance()).getBool('stats:pinned'),
      isTrue,
    );
    // Close the card: the strip stays and keeps polling.
    await tester.tapAt(const Offset(180, 600));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('stats-card')), findsNothing);
    expect(find.text('CPU 34% · Memory 61% · GPU 92%'), findsOneWidget);
    // Tapping the strip expands the card.
    await tester.tap(find.byKey(const Key('stats-strip')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('stats-card')), findsOneWidget);
    await _leave(tester);

    // A new chat screen starts pinned.
    await _pump(tester, () => _json(_stats));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('stats-strip')), findsOneWidget);
    expect(find.byKey(const Key('stats-card')), findsNothing);
    await _leave(tester);
  });

  testWidgets('an unsupported system and an old device say so', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await _pump(
      tester,
      () => _json({
        'time': 1,
        'os': 'windows',
        'supported': false,
        'error': 'unsupported',
      }),
    );
    await tester.tap(find.byKey(const Key('chat-stats-button')));
    await tester.pumpAndSettle();
    expect(find.textContaining('not supported'), findsOneWidget);
    await _leave(tester);

    SharedPreferences.setMockInitialValues({});
    await _pump(tester, () => http.Response('404 page not found', 404));
    await tester.tap(find.byKey(const Key('chat-stats-button')));
    await tester.pumpAndSettle();
    expect(find.textContaining('too old'), findsOneWidget);
    await _leave(tester);
  });
}
