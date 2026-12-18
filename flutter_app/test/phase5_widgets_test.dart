import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/api/client.dart';
import 'package:rymesh_app/api/models.dart';
import 'package:rymesh_app/state/app_state.dart';
import 'package:rymesh_app/ui/screens/settings_screen.dart';
import 'package:rymesh_app/ui/strings.dart';
import 'package:rymesh_app/ui/theme.dart';

void main() => settingsWidgetTests();

void settingsWidgetTests({
  Future<void> Function(WidgetTester, String)? capture,
}) {
  testWidgets('selects ssh-agent and saves its identity fields', (
    tester,
  ) async {
    Json? saved;
    await _screen(tester, (request) {
      if (request.method == 'PATCH' &&
          request.url.path == '/api/devices/test-device') {
        saved = jsonDecode(request.body) as Json;
        return _json({'device': _device});
      }
      return _fixture(request);
    });
    await _category(tester, 'devices');
    await _tap(tester, find.byType(PopupMenuButton<String>));
    await _tap(tester, find.text('Edit'));
    await _tap(tester, find.byType(DropdownButtonFormField<String>));
    await _tap(tester, find.text('ssh-agent').last);
    expect(saved, isNull);
    await capture?.call(tester, 'phase5-ssh-agent');
    await _tap(tester, find.text('Save'));
    expect(saved, containsPair('use_agent', true));
    expect(saved, containsPair('key_id', ''));
    expect(saved, containsPair('key_path', ''));
  });
  testWidgets('pins host, installs key once, and shows upgrade progress', (
    tester,
  ) async {
    var probes = 0;
    final requests = <String>[];
    await _screen(tester, (req) {
      final path = req.url.path;
      requests.add(path);
      switch (path) {
        case '/api/devices/test-device/test':
          return _json(switch (probes++) {
            0 => {
              'stage': 'hostkey',
              'hostkey': {
                'key': 'mock-host-key',
                'fingerprint': 'SHA256:fixture',
                'mismatch': true,
              },
            },
            1 => {'stage': 'auth', 'public': 'ssh-ed25519 fixture public-key'},
            _ => {
              'stage': 'ready',
              'platform': 'darwin/arm64',
              'installed': '1.0.0',
              'node': {'online': true},
            },
          });
        case '/api/devices/test-device/trust':
          expect(jsonDecode(req.body), {'key': 'mock-host-key'});
          return _json({'device': _device});
        case '/api/devices/test-device/install-key':
          expect(jsonDecode(req.body), {'password': 'fixture-password'});
          return _json({'ok': true});
        case '/api/devices/test-device/deploy':
          return http.Response(
            'event: progress\ndata: {"text":"Uploading fixture"}\n\nevent: done\ndata: {}\n\n',
            200,
          );
        default:
          return _fixture(req);
      }
    });
    await _category(tester, 'devices');
    await _tap(tester, find.byType(PopupMenuButton<String>));
    await _tap(tester, find.text('Deploy / upgrade node'));
    expect(find.text('Pin this host fingerprint?'), findsOneWidget);
    expect(find.textContaining('SHA256:fixture'), findsOneWidget);
    expect(find.textContaining('known_hosts'), findsOneWidget);
    expect(requests, isNot(contains('/api/devices/test-device/trust')));
    await capture?.call(tester, 'phase5-fingerprint');
    await _tap(tester, find.text('Trust and continue'));
    expect(find.textContaining('authorized_keys'), findsWidgets);
    expect(find.text('Copy public key'), findsOneWidget);
    await capture?.call(tester, 'phase5-manual-key');
    await _tap(tester, find.text('Install using server password'));
    expect(
      tester.widget<TextField>(find.byType(TextField)).obscureText,
      isTrue,
    );
    await capture?.call(tester, 'phase5-one-time-password');
    await tester.enterText(find.byType(TextField), 'fixture-password');
    await _tap(tester, find.text('Save'));
    expect(find.text('Upgrade / redeploy node'), findsOneWidget);
    expect(find.textContaining('can be paired'), findsOneWidget);
    expect(requests, isNot(contains('/api/devices/test-device/deploy')));
    await capture?.call(tester, 'phase5-upgrade-confirmation');
    await _tap(tester, find.text('Continue'));
    expect(
      find.textContaining('Uploading fixture\nDeployment complete'),
      findsOneWidget,
    );
    await capture?.call(tester, 'phase5-deploy-progress');
    await _tap(tester, find.text('Close'));
    expect(probes, 3);
  });

  testWidgets('imports a protected private key and confirms agent update', (
    tester,
  ) async {
    var imported = false;
    var updated = false;
    await _screen(tester, (req) {
      switch (req.url.path) {
        case '/api/keys':
          return _json({
            'agent': true,
            'keys': [if (imported) _protectedKey],
            'detected': [
              if (!imported)
                {
                  'name': 'Protected fixture',
                  'path': '/mock/.ssh/key',
                  'encrypted': true,
                },
            ],
          });
        case '/api/keys/import':
          expect(jsonDecode(req.body), {
            'path': '/mock/.ssh/key',
            'passphrase': 'fixture-passphrase',
          });
          imported = true;
          return _json({'key': _protectedKey});
        case '/api/agents/updates':
          return _json({
            'updates': [
              {
                'name': 'claude',
                'installed': '1',
                'latest': '2',
                'available': true,
                'command': 'fixture update',
              },
            ],
          });
        case '/api/agents/claude/update':
          updated = true;
          return _json({'version': '2', 'output': 'Updated fixture'});
        default:
          return _fixture(req);
      }
    });
    await _category(tester, 'keys');
    await _tap(tester, find.widgetWithText(OutlinedButton, 'SSH keys'));
    await _tap(tester, find.byTooltip('Import key'));
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('SSH key passphrase'),
      ),
      findsOneWidget,
    );
    expect(
      tester.widget<TextField>(find.byType(TextField)).obscureText,
      isTrue,
    );
    await capture?.call(tester, 'phase5-protected-key');
    await tester.enterText(find.byType(TextField), 'fixture-passphrase');
    await _tap(tester, find.text('Save'));
    expect(imported, isTrue);
    await _tap(tester, find.text('Protected fixture'));
    expect(find.textContaining('SHA256:fixture-key'), findsWidgets);
    expect(find.text('Copy public key'), findsOneWidget);
    await capture?.call(tester, 'phase5-key-detail');
    await _tap(tester, find.text('Close'));
    await tester.pageBack();
    await tester.pumpAndSettle();
    if (find.byKey(const Key('settings-category-agents')).evaluate().isEmpty) {
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
    await _category(tester, 'agents');
    final agent = find.text('Claude Code');
    await tester.scrollUntilVisible(
      agent,
      250,
      maxScrolls: 20,
      scrollable: find.byType(Scrollable).first,
    );
    await _tap(tester, agent);
    final check = find.text('Check for updates');
    await tester.scrollUntilVisible(
      check,
      150,
      maxScrolls: 20,
      scrollable: find.byType(Scrollable).first,
    );
    await _tap(tester, check);
    expect(find.textContaining('Current version · 1'), findsOneWidget);
    expect(updated, isFalse);
    await capture?.call(tester, 'phase5-agent-update-confirmation');
    await _tap(tester, find.text('Install update'));
    expect(updated, isTrue);
    expect(find.textContaining('Updated fixture'), findsOneWidget);
    await capture?.call(tester, 'phase5-agent-update-result');
  });

  testWidgets('translates formatted migration and server messages in English', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) => Column(
            children: [
              Text(S.tr(ctx, 'Fixture：使用 ssh-agent，导入后需要为它另选密钥')),
              Text(S.tr(ctx, '读取私钥失败：file missing')),
              Text(S.tr(ctx, '已导入 2 台设备、1 把密钥')),
            ],
          ),
        ),
      ),
    );
    expect(find.textContaining('Fixture: uses ssh-agent'), findsOneWidget);
    expect(find.textContaining('file missing'), findsOneWidget);
    expect(find.text('Imported 2 device(s) and 1 key(s)'), findsOneWidget);
  });
}

const _protectedKey = {
  'id': 'key-one',
  'name': 'Protected fixture',
  'type': 'ssh-ed25519',
  'fingerprint': 'SHA256:fixture-key',
  'public': 'ssh-ed25519 fixture public-key',
  'used_by': ['Fixture'],
};

const _device = {
  'id': 'test-device',
  'transport': 'ssh',
  'name': 'Fixture',
  'ssh_host': 'fixture.invalid',
};

http.Response _fixture(http.Request request) => switch (request.url.path) {
  '/api/settings' => _json({
    'agents': [
      {'name': 'claude', 'label': 'Claude Code'},
    ],
  }),
  '/api/devices' => _json({
    'devices': [_device],
  }),
  '/api/keys' => _json({'keys': [], 'agent': true}),
  '/api/ssh/hosts' => _json({'hosts': []}),
  _ => throw StateError(
    'Unexpected request ${request.method} ${request.url.path}',
  ),
};

http.Response _json(Object value) => http.Response(
  jsonEncode(value),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Future<void> _screen(
  WidgetTester tester,
  http.Response Function(http.Request) respond,
) async {
  final api = RymeshApi(
    'http://fixture.invalid',
    client: MockClient((request) async => respond(request)),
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
}

Future<void> _category(WidgetTester tester, String id) =>
    _tap(tester, find.byKey(Key('settings-category-$id')));

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}
