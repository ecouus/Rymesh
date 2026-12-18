import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/state/app_state.dart';
import 'package:rymesh_app/ui/screens/files_screen.dart';
import 'package:rymesh_app/ui/screens/terminal_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'phase4_real_test.dart' show capture;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const cwd = String.fromEnvironment('RYMESH_TEST_CWD');
  testWidgets('phase 4 terminal and files on isolated console', (tester) async {
    expect(
      cwd.startsWith('/Users/pangtou/Project/rymesh/flutter_app/build/review'),
      isTrue,
    );
    SharedPreferences.setMockInitialValues({});
    final state = AppState();
    await state.connect(
      const String.fromEnvironment('RYMESH_TEST_URL'),
      const String.fromEnvironment('RYMESH_TEST_TICKET'),
    );
    final api = state.api!;
    const node = 'local';
    final model = await api.createSession(agent: 'codex', cwd: cwd, node: node);
    // ignore: avoid_print
    print('RYMESH_CONVERSATION_ID ${model.id}');
    await tester.pumpWidget(
      MaterialApp(
        home: TerminalScreen(
          api: api,
          node: node,
          cwd: cwd,
          sessionId: model.id,
        ),
      ),
    );
    await waitFor(
      tester,
      () => find.byType(TerminalScreen).evaluate().isNotEmpty,
    );
    final terminal = tester.state(find.byType(TerminalScreen)) as dynamic;
    await terminal.sendForTest('echo hello && ls\n');
    await tester.pump(const Duration(seconds: 2));
    await capture(tester, 'phase4-terminal');
    await terminal.sendForTest('\x03\x1b[A\x1b[B');
    await tester.pumpWidget(
      MaterialApp(
        home: FilesScreen(api: api, node: node, initialPath: cwd),
      ),
    );
    await waitFor(tester, () => find.byType(FilesScreen).evaluate().isNotEmpty);
    final files = tester.widget<FilesScreen>(find.byType(FilesScreen));
    final fixture = '$cwd/rymesh-phase4-emulator.txt';
    await files.api.uploadFile(
      cwd,
      'rymesh-phase4-emulator.txt',
      Uint8List.fromList(utf8.encode('emulator-proof')),
      node: files.node,
    );
    await tester.pumpAndSettle();
    await capture(tester, 'phase4-files');
    await files.api.renameFile(
      fixture,
      'rymesh-phase4-renamed.txt',
      node: files.node,
    );
    final renamed = '$cwd/rymesh-phase4-renamed.txt';
    expect(
      utf8.decode(await files.api.downloadFile(renamed, node: files.node)),
      'emulator-proof',
    );
    await files.api.deleteFile(renamed, node: files.node);
  });
}

Future<void> waitFor(WidgetTester tester, bool Function() ready) async {
  for (var attempt = 0; attempt < 300; attempt++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (ready()) return;
  }
  fail('Timed out waiting for phase 4 UI');
}
