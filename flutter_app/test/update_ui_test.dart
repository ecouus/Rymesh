import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/api/client.dart';
import 'package:rymesh_app/state/app_state.dart';
import 'package:rymesh_app/state/update.dart';
import 'package:rymesh_app/ui/screens/settings_screen.dart';
import 'package:rymesh_app/ui/theme.dart';

http.Response _json(Object v) => http.Response(
  jsonEncode(v),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  test('release versions compare numerically', () {
    expect(compareVersions('1.0.10', '1.0.9'), 1);
    expect(compareVersions('1.0.1', '1.0.1'), 0);
    expect(compareVersions('1.0.1', '1.1.0'), -1);
    expect(upgradeAvailable('1.0.2', '1.0.1'), isTrue);
    expect(upgradeAvailable('1.0.1', '1.0.1'), isFalse);
    expect(upgradeAvailable(null, '1.0.1'), isFalse);
  });

  testWidgets('devices show their version and an upgrade badge', (
    tester,
  ) async {
    final api = RymeshApi(
      'http://fixture.invalid',
      client: MockClient((req) async {
        switch (req.url.path) {
          case '/api/settings':
            return _json({'agents': [], 'version': '1.0.1'});
          case '/api/devices':
            return _json({
              'devices': [
                {
                  'id': 'old',
                  'transport': 'ssh',
                  'name': 'Old box',
                  'ssh_host': 'a.invalid',
                },
                {
                  'id': 'new',
                  'transport': 'ssh',
                  'name': 'New box',
                  'ssh_host': 'b.invalid',
                },
              ],
            });
          case '/api/keys':
            return _json({'keys': [], 'agent': true});
          case '/api/ssh/hosts':
            return _json({'hosts': []});
          case '/api/nodes':
            return _json({
              'nodes': [
                {
                  'id': 'old',
                  'name': 'Old box',
                  'online': true,
                  'version': '1.0.1',
                },
                {
                  'id': 'new',
                  'name': 'New box',
                  'online': true,
                  'version': '1.0.2',
                },
              ],
            });
          case '/api/update/latest':
            return _json({'current': '1.0.1', 'latest': '1.0.2'});
        }
        throw StateError('Unexpected ${req.url.path}');
      }),
    );
    final state = AppState()..api = api;
    addTearDown(api.close);
    addTearDown(state.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: RymeshTheme.light,
        home: SettingsScreen(state: state),
      ),
    );
    await tester.pumpAndSettle();
    final tile = find.byKey(const Key('settings-category-devices'));
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.text('v1.0.1'), findsOneWidget);
    expect(find.text('v1.0.2'), findsOneWidget);
    expect(find.byKey(const Key('device-upgrade-badge-old')), findsOneWidget);
    expect(find.byKey(const Key('device-upgrade-badge-new')), findsNothing);
    expect(find.textContaining('1.0.2'), findsWidgets);
  });
}
