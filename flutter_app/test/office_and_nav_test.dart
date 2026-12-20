import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/api/client.dart';
import 'package:rymesh_app/state/app_state.dart';
import 'package:rymesh_app/ui/screens/home_screen.dart';
import 'package:rymesh_app/ui/theme.dart';
import 'package:rymesh_app/ui/widgets/home_hero.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'bottom nav switches Chat, Office, Settings and places agents above centered hero',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final state = AppState()
        ..api = RymeshApi(
          'http://example.test',
          client: MockClient((request) async {
            final path = request.url.path;
            if (path == '/api/nodes') {
              return _json({
                'hub_only': false,
                'current': 'local',
                'nodes': [
                  {'id': 'local', 'name': 'Local', 'online': true},
                ],
              });
            }
            if (path == '/api/bootstrap') {
              return _json({
                'csrf': 'tok',
                'config': {'default_cwd': '/work'},
                'agents': [
                  {'name': 'codex', 'label': 'Codex', 'available': true},
                  {'name': 'claude', 'label': 'Claude Code', 'available': true},
                ],
                'sessions': [
                  {
                    'id': 's1',
                    'agent': 'codex',
                    'cwd': '/work',
                    'title': 'Fix build',
                    'updated_at': '2026-12-18T06:00:00Z',
                  },
                ],
                'tasks': [
                  {'id': 't1', 'session_id': 's1', 'status': 'running'},
                ],
                'permissions': [],
              });
            }
            if (path == '/api/permissions') {
              return _json({'permissions': []});
            }
            if (path == '/api/settings') {
              return _json({'agents': []});
            }
            if (path == '/api/devices') {
              return _json({'devices': []});
            }
            if (path == '/api/ssh/keys') {
              return _json({'keys': [], 'detected': []});
            }
            if (path == '/api/ssh/hosts') {
              return _json({'hosts': []});
            }
            return _json({'ok': true});
          }),
        );
      addTearDown(state.api!.close);
      addTearDown(state.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: RymeshTheme.light,
          home: HomeScreen(state: state),
        ),
      );
      await tester.pumpAndSettle();

      // Bottom navigation tabs exist.
      expect(find.byKey(const Key('nav-chat')), findsOneWidget);
      expect(find.byKey(const Key('nav-office')), findsOneWidget);
      expect(find.byKey(const Key('home-settings-button')), findsOneWidget);

      // Agent rows sit at the top, above the centered Rymesh hero.
      final agentRect = tester.getRect(
        find.byKey(const ValueKey('agent-row-codex')),
      );
      final heroRect = tester.getRect(find.byType(HomeHero));
      expect(agentRect.top, lessThan(heroRect.center.dy));

      // Switch to Office tab and verify pixel office renders and ticks cleanly.
      await tester.tap(find.byKey(const Key('nav-office')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(const Key('office-canvas')), findsOneWidget);

      // Switch to Settings tab (embedded mode).
      await tester.tap(find.byKey(const Key('home-settings-button')));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );
}

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);
