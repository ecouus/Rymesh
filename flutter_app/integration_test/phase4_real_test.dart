import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'draft_support.dart';

import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/main.dart';
import 'package:rymesh_app/ui/screens/files_screen.dart';
import 'package:rymesh_app/ui/screens/home_screen.dart';
import 'package:rymesh_app/ui/screens/terminal_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const url = String.fromEnvironment('RYMESH_TEST_URL');
  const ticket = String.fromEnvironment('RYMESH_TEST_TICKET');
  const cwd = String.fromEnvironment('RYMESH_TEST_CWD');
  testWidgets('phase 4 real terminal files and Claude cards', (tester) async {
    expect(url, 'http://127.0.0.1:18899');
    expect(const bool.fromEnvironment('RYMESH_EXTERNAL_CONSOLE'), isTrue);
    expect(ticket, isNotEmpty);
    expect(
      cwd.startsWith('/Users/pangtou/Project/rymesh/flutter_app/build/review'),
      isTrue,
    );
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const RymeshApp());
    await waitStep(
      tester,
      'home',
      () => find.byKey(const Key('device-switcher')).evaluate().isNotEmpty,
    );
    final home = find.byType(HomeScreen);
    expect(home, findsOneWidget);
    final state = tester.widget<HomeScreen>(home).state;
    final api = state.api!;
    expect(api.baseUrl.port, 18899);
    expect(state.node, 'local');
    // ignore: avoid_print
    print('RYMESH_HOME_READY');
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.byKey(const Key('device-switcher')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('home-terminal-button')));
    await waitStep(
      tester,
      'terminal',
      () => find.byType(TerminalScreen).evaluate().isNotEmpty,
    );
    final terminal = tester.state(find.byType(TerminalScreen)) as dynamic;
    await waitStep(tester, 'terminal-ready', () => terminal.isReady == true);
    await terminal.sendForTest('echo phase4-terminal\n');
    await waitStep(
      tester,
      'terminal-output',
      () =>
          (terminal.bufferText as String).split('phase4-terminal').length >= 3,
    );
    await tester.pump(const Duration(seconds: 2));
    await capture(tester, 'phase4-terminal');
    await tester.pageBack();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.byKey(const Key('device-switcher')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('home-files-button')));
    await waitStep(
      tester,
      'files',
      () => find.byType(FilesScreen).evaluate().isNotEmpty,
    );
    final files = tester.widget<FilesScreen>(find.byType(FilesScreen));
    final name = 'phase4-${DateTime.now().millisecondsSinceEpoch}.txt';
    final fixture = '$cwd/$name';
    await files.api.uploadFile(
      cwd,
      name,
      Uint8List.fromList(utf8.encode('phase4-proof')),
    );
    await files.api.renameFile(fixture, '$name-renamed');
    final renamed = '$cwd/$name-renamed';
    expect(utf8.decode(await files.api.downloadFile(renamed)), 'phase4-proof');
    await tester.pump(const Duration(milliseconds: 500));
    await (tester.state(find.byType(FilesScreen)) as dynamic).load(cwd);
    await tester.pump();
    await capture(tester, 'phase4-files');
    await files.api.deleteFile(renamed);
    await tester.pageBack();
    await tester.pump(const Duration(milliseconds: 500));
    await openDraft(tester, agent: 'claude', cwd: cwd);
    await send(tester, 'Use the Bash tool to run: touch claude-approve.txt');
    final claude = await awaitCreated(tester);
    await waitStep(
      tester,
      'approval',
      () => permissionCards().evaluate().isNotEmpty,
    );
    await tester.pump(const Duration(milliseconds: 500));
    for (final decision in ['allow', 'allow_always', 'deny', 'deny_stop']) {
      expect(
        find.byKey(ValueKey('permission-option-$decision')).hitTestable(),
        findsOneWidget,
      );
    }
    await capture(tester, 'phase4-approval-card');
    final allow = find.byKey(const ValueKey('permission-option-allow'));
    await tester.ensureVisible(allow.first);
    await tester.tap(allow.first);
    await waitIdle(tester, api, claude.id);
    await send(
      tester,
      'Use the AskUserQuestion tool to ask me to pick red or blue, then tell me my pick.',
    );
    await waitStep(
      tester,
      'question',
      () => find.byType(Radio<int>).evaluate().isNotEmpty,
    );
    await tester.tap(find.byType(Radio<int>).first);
    await tester.pump(const Duration(milliseconds: 500));
    final submit = find.byKey(const Key('submit-answer-button'));
    await tester.ensureVisible(submit);
    await capture(tester, 'phase4-question-radio');
    await tester.tap(submit);
    await waitIdle(tester, api, claude.id);
  });
}

Finder permissionCards() => find.byWidgetPredicate(
  (w) =>
      w.key is ValueKey<String> &&
      (w.key as ValueKey<String>).value.startsWith('permission-card-'),
);
Future<void> send(WidgetTester tester, String text) async {
  final field = find.byKey(const Key('composer-field'));
  await tester.ensureVisible(field);
  tester.widget<TextField>(field).controller!.text = text;
  final send = find.byKey(const Key('send-button'));
  await waitStep(
    tester,
    'send-ready',
    () =>
        send.evaluate().isNotEmpty &&
        tester.widget<IconButton>(send).onPressed != null,
  );
  await tester.ensureVisible(send);
  await tester.tap(send);
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> waitStep(
  WidgetTester tester,
  String step,
  bool Function() ready,
) async {
  for (var i = 0; i < 800; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (ready()) {
      return;
    }
  }
  await capture(tester, 'phase4-debug-$step');
  fail('Timed out at $step');
}

Future<void> capture(WidgetTester tester, String name) async {
  await tester.pump(const Duration(milliseconds: 400));
  // ignore: avoid_print
  print('RYMESH_SCREENSHOT $name.png');
  await tester.pump(const Duration(seconds: 3));
}

Future<void> waitIdle(WidgetTester tester, dynamic api, String id) async {
  for (var i = 0; i < 800; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (i % 15 == 0 &&
        (await api.sessionDetail(id)).activity.activeTask == null) {
      return;
    }
  }
  await capture(tester, 'phase4-debug-idle');
  fail('Timed out waiting for task');
}
