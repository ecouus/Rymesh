import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/main.dart';
import 'package:rymesh_app/ui/screens/settings_screen.dart';
import 'package:rymesh_app/ui/widgets/home_hero.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'phase4_real_test.dart' show capture, waitStep;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Android replacement opens home and isolated console settings', (
    tester,
  ) async {
    expect(
      const String.fromEnvironment('RYMESH_TEST_URL'),
      'http://127.0.0.1:18899',
    );
    expect(const bool.fromEnvironment('RYMESH_EXTERNAL_CONSOLE'), isTrue);
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const RymeshApp());
    final settings = find.byKey(const Key('home-settings-button'));
    await waitStep(tester, 'phase6-home', () => settings.evaluate().isNotEmpty);
    expect(find.byType(HomeHero), findsOneWidget);
    await capture(tester, 'phase6-home');
    await tester.tap(settings);
    await waitStep(
      tester,
      'phase6-settings',
      () => find.byType(SettingsScreen).evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();
    await capture(tester, 'phase6-settings');
  });
}
