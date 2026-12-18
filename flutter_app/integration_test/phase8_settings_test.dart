import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/main.dart';
import 'package:rymesh_app/ui/screens/home_screen.dart';
import 'package:rymesh_app/ui/screens/settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'phase4_real_test.dart' as p4;

/// Phase 8: the settings root and every category page on the isolated console.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const url = String.fromEnvironment('RYMESH_TEST_URL');
  testWidgets('settings categories open their own pages', (tester) async {
    expect(url, 'http://127.0.0.1:18899');
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const RymeshApp());
    await p4.waitStep(
      tester,
      'home',
      () => find.byKey(const Key('home-settings-button')).evaluate().isNotEmpty,
    );
    final state = tester.widget<HomeScreen>(find.byType(HomeScreen)).state;
    Future<void> snap(String name) async {
      for (var i = 0; i < 15; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
      }
      // ignore: avoid_print
      print('RYMESH_SCREENSHOT $name.png');
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await state.setThemeMode(ThemeMode.light);
    await tester.tap(find.byKey(const Key('home-settings-button')));
    await p4.waitStep(
      tester,
      'settings',
      () => find
          .byKey(const Key('settings-category-devices'))
          .evaluate()
          .isNotEmpty,
    );
    await snap('phase8-settings-root-light');
    await state.setThemeMode(ThemeMode.dark);
    await snap('phase8-settings-root-dark');
    await state.setThemeMode(ThemeMode.light);
    await tester.pump(const Duration(seconds: 1));
    for (final id in [
      'devices',
      'keys',
      'migration',
      'interface',
      'agents',
      'general',
      'about',
    ]) {
      await tester.tap(find.byKey(Key('settings-category-$id')));
      await tester.pumpAndSettle();
      await snap('phase8-settings-$id');
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsOneWidget);
    }
    await state.setThemeMode(ThemeMode.system);
  }, skip: url.isEmpty);
}
