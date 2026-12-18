import 'package:integration_test/integration_test.dart';

import '../test/phase5_widgets_test.dart';
import 'phase4_real_test.dart' as phase4;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  settingsWidgetTests(capture: phase4.capture);
}
