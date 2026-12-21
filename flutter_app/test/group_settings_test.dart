import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/api/client.dart';
import 'package:rymesh_app/api/models.dart';
import 'package:rymesh_app/state/app_state.dart';
import 'package:rymesh_app/ui/screens/group_screen.dart';
import 'package:rymesh_app/ui/screens/group_settings_screen.dart';
import 'package:rymesh_app/ui/screens/home_screen.dart';
import 'package:rymesh_app/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'group_test.dart' show groupJson, ev;

http.Response _ok(Object body, [int code = 200]) => http.Response(
  jsonEncode(body),
  code,
  headers: {'content-type': 'application/json'},
);

final _bootstrap = Bootstrap.fromJson({
  'agents': [
    {'name': 'claude', 'label': 'Claude', 'available': true},
    {'name': 'codex', 'label': 'Codex', 'available': true},
  ],
  'sessions': [],
  'config': {},
  'profiles': {
    'claude': [
      {'id': 'manual', 'label': 'Manual'},
      {'id': 'acceptEdits', 'label': 'Accept edits'},
    ],
  },
});

void main() {
  testWidgets('settings: model, effort, host and limits', (tester) async {
    tester.view.physicalSize = const Size(900, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Json? patch;
    var patches = 0;
    final api = RymeshApi(
      'http://fixture.invalid',
      client: MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/agents/codex/models') {
          return _ok({
            'models': [
              {
                'id': 'gpt-x',
                'default': true,
                'efforts': ['low', 'high'],
              },
            ],
          });
        }
        if (request.method == 'PATCH') {
          patches++;
          patch = jsonDecode(request.body) as Json;
          return _ok({'group': groupJson()});
        }
        return _ok({});
      }),
    );
    addTearDown(api.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: RymeshTheme.light,
        home: GroupSettingsScreen(
          api: api,
          group: Group.fromJson(groupJson(claudeState: 'idle')),
          node: 'local',
          data: _bootstrap,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('member-model-codex')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('model-option-gpt-x')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('member-effort-codex')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('effort-option-high')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('host-codex')));
    await tester.pump();
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.byKey(const Key('limit-max_hops-inc')));
      await tester.pump();
    }
    await tester.tap(find.byKey(const Key('limit-max_parallel-dec')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('settings-profile')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('profile-option-acceptEdits')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-save')));
    await tester.pumpAndSettle();
    expect(patches, 1);
    expect(patch, {
      'host': 'codex',
      'member_settings': {
        'codex': {'model': 'gpt-x', 'effort': 'high'},
      },
      'settings': {'max_hops': 5, 'max_parallel': 2, 'profile': 'acceptEdits'},
    });
  });

  testWidgets('settings: add and remove members, host locked in execute', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Json? patch;
    final api = RymeshApi(
      'http://fixture.invalid',
      client: MockClient((request) async {
        if (request.method == 'PATCH') {
          patch = jsonDecode(request.body) as Json;
        }
        return _ok({'group': groupJson()});
      }),
    );
    addTearDown(api.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: RymeshTheme.light,
        home: GroupSettingsScreen(
          api: api,
          group: Group.fromJson(groupJson(phase: 'execute')),
          node: 'local',
          data: _bootstrap,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextButton>(find.byKey(const Key('host-codex'))).onPressed,
      isNull,
    );
    await tester.tap(find.byKey(const Key('add-agent-codex')));
    await tester.pump();
    expect(find.byKey(const Key('member-card-codex2')), findsOneWidget);
    await tester.tap(find.byKey(const Key('remove-codex')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('settings-save')));
    await tester.pumpAndSettle();
    expect(patch, {
      'add_members': [
        {'name': 'codex2', 'agent': 'codex'},
      ],
      'remove_members': ['codex'],
    });
  });

  testWidgets('timeline pages older events in when scrolled to the top', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final urls = <String>[];
    final older = Completer<void>();
    Json msg(int seq) =>
        ev(seq, 'msg', sender: 'claude', body: 'message number $seq');
    final api = RymeshApi(
      'http://fixture.invalid',
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/stream')) return http.Response('', 404);
        if (path == '/api/groups/g1/events') {
          urls.add(request.url.query);
          if (request.url.queryParameters['before'] == '41') {
            await older.future;
            return _ok({
              'events': [for (var i = 11; i < 41; i++) msg(i)],
              'has_more': false,
            });
          }
          return _ok({
            'events': [for (var i = 41; i <= 140; i++) msg(i)],
            'has_more': true,
          });
        }
        if (path == '/api/groups/g1') return _ok({'group': groupJson()});
        return _ok({});
      }),
    );
    addTearDown(api.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: RymeshTheme.light,
        home: GroupScreen(
          api: api,
          group: Group.fromJson(groupJson()),
          node: 'local',
          retry: const Duration(milliseconds: 50),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(urls.first, 'limit=100');
    expect(find.text('message number 140'), findsOneWidget);
    expect(find.text('message number 30'), findsNothing);
    // Scroll up; near the top the older page is requested (held back here).
    for (var i = 0; i < 40 && urls.length < 2; i++) {
      await tester.drag(
        find.byKey(const Key('group-timeline')),
        const Offset(0, 500),
      );
      await tester.pump();
    }
    expect(urls.any((u) => u.contains('before=41')), isTrue);
    final topOf43 = tester.getTopLeft(find.text('message number 43')).dy;
    older.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    // The older page sits above the center sliver: item 43 did not move.
    expect(
      tester.getTopLeft(find.text('message number 43')).dy,
      closeTo(topOf43, 1),
    );
    expect(find.text('message number 40', skipOffstage: false), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets('home polls groups every 6s and stops when disposed', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    var groupCalls = 0;
    var title = 'Auth work';
    final state = AppState()
      ..api = RymeshApi(
        'http://example.test',
        client: MockClient((request) async {
          final path = request.url.path;
          if (path == '/api/nodes') {
            return _ok({
              'hub_only': false,
              'current': 'local',
              'nodes': [
                {'id': 'local', 'name': 'Local', 'online': true},
              ],
            });
          }
          if (path.endsWith('/api/bootstrap')) {
            return _ok({
              'agents': [
                {'name': 'claude', 'label': 'Claude', 'available': true},
              ],
              'sessions': [],
              'permissions': [],
              'config': {},
              'groups': [groupJson()],
            });
          }
          if (path == '/api/groups') {
            groupCalls++;
            return _ok({
              'groups': [
                {...groupJson(), 'title': title},
              ],
            });
          }
          return _ok({'ok': true});
        }),
      );
    addTearDown(state.api!.close);
    addTearDown(state.dispose);
    await tester.pumpWidget(MaterialApp(home: HomeScreen(state: state)));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.text('Auth work'), findsOneWidget);
    expect(groupCalls, 0);
    title = 'Renamed';
    await tester.pump(kGroupRefresh);
    await tester.pump(const Duration(milliseconds: 100));
    expect(groupCalls, 1);
    expect(find.text('Renamed'), findsOneWidget);
    await tester.pump(kGroupRefresh);
    await tester.pump(const Duration(milliseconds: 100));
    expect(groupCalls, 2);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 100));
    final before = groupCalls;
    await tester.pump(kGroupRefresh * 3);
    expect(groupCalls, before);
  });
}
