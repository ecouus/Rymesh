import 'dart:io';

import 'package:integration_test/integration_test_driver_extended.dart';

Future<void> main() async {
  await integrationDriver(
    onScreenshot: (name, bytes, [args]) async {
      final directory = Directory('build/review');
      await directory.create(recursive: true);
      final filename = switch (name) {
        'phase4-terminal' => 'phase4-terminal.png',
        'phase4-files' => 'phase4-files.png',
        'phase4-approval-card' => 'phase4-approval-card.png',
        'phase4-question-radio' => 'phase4-question-radio.png',
        _ => '$name.png',
      };
      await File('${directory.path}/$filename').writeAsBytes(bytes);
      return true;
    },
  );
}
