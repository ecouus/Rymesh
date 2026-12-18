import 'package:flutter_test/flutter_test.dart';

import 'draft_support.dart';

import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/main.dart';
import 'package:rymesh_app/ui/screens/home_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'phase4_real_test.dart' as p4;

/// Phase 10: visual proof of every main screen in light and dark, on the
/// isolated console. The host script takes the screenshots on each marker.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const url = String.fromEnvironment('RYMESH_TEST_URL');
  const cwd = String.fromEnvironment('RYMESH_TEST_CWD');
  testWidgets('phase 10 home, draft, chat and history', (tester) async {
    expect(url, 'http://127.0.0.1:18899');
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const RymeshApp());
    await p4.waitStep(
      tester,
      'home',
      () => find.byKey(const Key('device-switcher')).evaluate().isNotEmpty,
    );
    final state = tester.widget<HomeScreen>(find.byType(HomeScreen)).state;
    final api = state.api!;

    Future<void> settle() async {
      for (var i = 0; i < 15; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> snap(String name) async {
      await settle();
      // ignore: avoid_print
      print('RYMESH_SCREENSHOT $name.png');
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> both(String screen) async {
      await state.setThemeMode(ThemeMode.light);
      await snap('phase10-$screen-light');
      await state.setThemeMode(ThemeMode.dark);
      await snap('phase10-$screen-dark');
    }

    await tester.pump(const Duration(seconds: 2));
    await both('home');

    await state.setThemeMode(ThemeMode.light);
    await openDraft(tester, agent: 'claude', cwd: cwd);
    await snap('phase10-draft');
    final total = (await api.bootstrap(node: state.node)).sessions.length;
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(
      (await api.bootstrap(node: state.node)).sessions.length,
      total,
      reason: 'leaving a draft must not create a session',
    );
    await openDraft(tester, agent: 'claude', cwd: cwd);
    await p4.send(
      tester,
      'Use the Bash tool to run: touch phase10-approve.txt',
    );
    final claude = await awaitCreated(tester);
    await p4.waitStep(
      tester,
      'approval',
      () => p4.permissionCards().evaluate().isNotEmpty,
    );
    await tester.pump(const Duration(milliseconds: 500));
    final allow = find.byKey(const ValueKey('permission-option-allow'));
    await tester.ensureVisible(allow.first);
    await tester.tap(allow.first);
    await p4.waitIdle(tester, api, claude.id);
    await snap('phase10-chat');
    await tester.tap(find.byKey(const Key('chat-history-button')));
    await tester.pumpAndSettle();
    await snap('phase10-history');
    await state.setThemeMode(ThemeMode.system);
  }, skip: url.isEmpty);
}
