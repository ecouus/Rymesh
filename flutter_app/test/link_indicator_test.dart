import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/api/client.dart';
import 'package:rymesh_app/state/app_state.dart';
import 'package:rymesh_app/ui/screens/home_screen.dart';
import 'package:rymesh_app/ui/widgets/link_indicator.dart';
import 'package:shared_preferences/shared_preferences.dart';

http.Response _json(Object body, [int code = 200]) => http.Response(
  jsonEncode(body),
  code,
  headers: {'content-type': 'application/json'},
);

AppState _state(Completer<http.Response> bootstrap) {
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
              {'id': 'local', 'name': 'Local', 'online': false},
            ],
          });
        }
        if (path.endsWith('/api/bootstrap')) return bootstrap.future;
        return _json({'ok': true});
      }),
    );
  return state;
}

void main() {
  testWidgets('spinner while connecting, then green when bootstrap arrives', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final bootstrap = Completer<http.Response>();
    final state = _state(bootstrap);
    addTearDown(state.api!.close);
    addTearDown(state.dispose);
    await tester.pumpWidget(MaterialApp(home: HomeScreen(state: state)));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('link-connecting')), findsOneWidget);
    expect(find.byKey(const Key('link-offline')), findsNothing);
    expect(find.text('Node offline'), findsNothing);
    bootstrap.complete(
      _json({'agents': [], 'sessions': [], 'permissions': [], 'config': {}}),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const Key('link-online')), findsOneWidget);
    expect(find.byKey(const Key('link-connecting')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('turns red when connecting times out', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final bootstrap = Completer<http.Response>();
    final state = _state(bootstrap);
    addTearDown(state.api!.close);
    addTearDown(state.dispose);
    await tester.pumpWidget(MaterialApp(home: HomeScreen(state: state)));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('link-connecting')), findsOneWidget);
    await tester.pump(kNodeLinkTimeout + const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const Key('link-offline')), findsOneWidget);
    expect(find.byKey(const Key('link-connecting')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
