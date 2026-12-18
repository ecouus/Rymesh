import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/api/client.dart';
import 'package:rymesh_app/state/app_state.dart';
import 'package:rymesh_app/ui/screens/home_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('hub-only empty menu works and refreshes while open', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final refreshed = Completer<http.Response>();
    final requests = <String>[];
    var discovery = 0;
    final state = AppState()
      ..api = RymeshApi(
        'http://example.test',
        client: MockClient((request) async {
          final path = request.url.path;
          requests.add(path);
          if (path == '/api/nodes') {
            switch (++discovery) {
              case 1:
                return json({
                  'hub_only': true,
                  'current': 'local',
                  'nodes': [],
                });
              case 2:
                return refreshed.future;
              default:
                return json({
                  'hub_only': true,
                  'nodes': [
                    {'id': 'remote', 'name': 'Server', 'online': false},
                  ],
                });
            }
          }
          if (path == '/n/remote/api/bootstrap') {
            return json({'error': 'Unavailable'}, 502);
          }
          if (path == '/api/permissions') {
            return json({
              'permissions': [
                {
                  'id': 'pending-1',
                  'session_id': 'session-1',
                  'status': 'pending',
                  'kind': 'permission',
                  'session_title': 'Needs approval',
                },
              ],
            });
          }
          return json({'ok': true});
        }),
      );
    addTearDown(state.api!.close);
    addTearDown(state.dispose);
    await tester.pumpWidget(MaterialApp(home: HomeScreen(state: state)));
    await tester.pumpAndSettle();
    expect(requests, ['/api/nodes']);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pending-approvals')), findsNothing);
    await tester.tap(find.byKey(const Key('device-switcher')));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(MenuItemButton, 'No devices'), findsOneWidget);
    refreshed.complete(
      json({
        'hub_only': true,
        'nodes': [
          {'id': 'remote', 'name': 'Server', 'online': false},
        ],
      }),
    );
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(MenuItemButton, 'Server · Offline'),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(MenuItemButton, 'Server · Offline'));
    await tester.pumpAndSettle();
    expect(find.text('Connection failed'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Retry'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(requests, contains('/api/nodes/remote/use'));
  });
}

http.Response json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);
