import 'package:rymesh_app/ui/widgets/event_tile.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/main.dart';
import 'package:rymesh_app/ui/screens/chat_screen.dart';

import 'draft_support.dart';

import 'package:rymesh_app/ui/screens/home_screen.dart';
import 'package:rymesh_app/ui/widgets/home_hero.dart';
import 'package:rymesh_app/ui/screens/files_screen.dart';
import 'package:rymesh_app/ui/screens/terminal_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dart:convert';
import 'dart:typed_data';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const ticket = String.fromEnvironment('RYMESH_TEST_TICKET');
  const testUrl = String.fromEnvironment('RYMESH_TEST_URL');
  const cwd = String.fromEnvironment('RYMESH_TEST_CWD');
  const startupOnly = bool.fromEnvironment('RYMESH_STARTUP_ONLY');
  testWidgets('ticket login, home, device switcher and one Codex turn', (
    tester,
  ) async {
    final effectiveTicket = ticket.isEmpty
        ? const String.fromEnvironment('RYMESH_TEST_TICKET')
        : ticket;
    expect(
      startupOnly || effectiveTicket.isNotEmpty,
      isTrue,
      reason: 'Pass a fresh isolated-console ticket',
    );
    expect(
      startupOnly ||
          cwd.startsWith(
            '/Users/pangtou/Project/rymesh/flutter_app/build/review',
          ),
      isTrue,
      reason: 'Use an isolated review working directory',
    );
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const RymeshApp());
    await tester.pumpAndSettle();
    if (startupOnly) {
      await waitFor(
        tester,
        () => find.byType(HomeScreen).evaluate().isNotEmpty,
      );
      expect(find.byType(HomeHero), findsOneWidget);
      await tester.pumpAndSettle();
      tester.binding.platformDispatcher.platformBrightnessTestValue =
          Brightness.dark;
      addTearDown(
        tester.binding.platformDispatcher.clearPlatformBrightnessTestValue,
      );
      await tester.pumpAndSettle();
      expect(
        Theme.of(tester.element(find.byType(HomeScreen))).brightness,
        Brightness.dark,
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(find.byType(HomeHero), findsNothing);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(find.byType(HomeHero), findsOneWidget);
      await binding.reportDataForReview('home');
      return;
    }
    if (testUrl.isEmpty) {
      await waitFor(
        tester,
        () => find.byKey(const Key('ticket-field')).evaluate().isNotEmpty,
      );
      await tester.enterText(
        find.byKey(const Key('ticket-field')),
        effectiveTicket,
      );
      await tester.tap(find.byType(FilledButton));
    }
    await waitFor(
      tester,
      () =>
          find.byType(HomeScreen).evaluate().isNotEmpty &&
          tester
              .widgetList<OutlinedButton>(find.byType(OutlinedButton))
              .any((button) => button.onPressed != null),
    );
    expect(find.byType(HomeHero), findsWidgets);
    await tester.pumpAndSettle();
    await binding.reportDataForReview('home');
    await tester.tap(find.byKey(const Key('device-switcher')));
    await waitFor(
      tester,
      () => find.byType(MenuItemButton).evaluate().isNotEmpty,
    );
    await tester.tap(find.byType(MenuItemButton).first);
    await waitFor(
      tester,
      () => tester
          .widgetList<OutlinedButton>(find.byType(OutlinedButton))
          .any((button) => button.onPressed != null),
    );
    final draft = await openDraft(tester, agent: 'codex', cwd: cwd);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.byType(HomeHero), findsNothing);
    final send = find.widgetWithIcon(IconButton, Icons.arrow_upward);
    await waitFor(
      tester,
      () => tester.widget<IconButton>(send).onPressed != null,
    );
    await binding.reportDataForReview('chat-empty');
    const prompt = 'Reply with exactly OK and nothing else';
    await tester.enterText(find.byType(TextField), prompt);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.tap(send);
    final created = await awaitCreated(tester);
    expect(created.cwd, cwd);
    await waitFor(
      tester,
      () => tester
          .widgetList<EventTile>(find.byType(EventTile))
          .any(
            (tile) =>
                tile.event.kind == 'assistant' &&
                tile.event.payload['text'] == 'OK',
          ),
      attempts: 1200,
    );
    await waitFor(
      tester,
      () =>
          find.text('Task ended · Completed').evaluate().isNotEmpty &&
          find.text('Running').evaluate().isEmpty &&
          find.byIcon(Icons.stop_rounded).evaluate().isEmpty,
    );
    expect(find.text('OK', findRichText: true), findsOneWidget);
    expect(find.byType(CircleAvatar), findsNothing);
    expect(find.text('usage'), findsNothing);
    expect(find.text('status'), findsNothing);
    final detail = await draft.api.sessionDetail(created.id);
    expect(detail.activity.activeTask, isNull);
    expect(detail.activity.tasks.single.status, 'completed');
    await binding.reportDataForReview('chat-turn');
    await tester.tap(find.byKey(const Key('composer-plus')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('open-terminal-button')));
    await waitFor(
      tester,
      () => find.byType(TerminalScreen).evaluate().isNotEmpty,
    );
    await tester.pump(const Duration(seconds: 1));
    final terminalScreen = tester.state(find.byType(TerminalScreen)) as dynamic;
    await terminalScreen.sendForTest('echo hello && ls\n');
    await terminalScreen.sendForTest('\x03\x1b[A\x1b[B');
    await tester.pump(const Duration(seconds: 2));
    await binding.reportDataForReview('terminal');
    final sessionApi = tester
        .widget<TerminalScreen>(find.byType(TerminalScreen))
        .api;
    final listing = await sessionApi.files(cwd);
    expect(listing['path'], cwd);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('composer-plus')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('open-files-button')));
    await waitFor(tester, () => find.byType(FilesScreen).evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    await binding.reportDataForReview('files');
    expect(find.byType(FilesScreen), findsOneWidget);
    final files = tester.widget<FilesScreen>(find.byType(FilesScreen));
    final fixture = '$cwd/rymesh-phase4-emulator.txt';
    final upload = await files.api.uploadFile(
      cwd,
      'rymesh-phase4-emulator.txt',
      Uint8List.fromList(utf8.encode('emulator-proof')),
      node: files.node,
    );
    expect(upload['path'], fixture);
    await files.api.renameFile(
      fixture,
      'rymesh-phase4-renamed.txt',
      node: files.node,
    );
    final renamedFixture = '$cwd/rymesh-phase4-renamed.txt';
    expect(
      utf8.decode(
        await files.api.downloadFile(renamedFixture, node: files.node),
      ),
      'emulator-proof',
    );
    await files.api.deleteFile(renamedFixture, node: files.node);
    await binding.reportDataForReview('chat-completed');
    // History: another Codex conversation opens from the chat header.
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('chat-history-button')));
    await tester.pumpAndSettle();
    final older = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key as ValueKey<String>).value.startsWith('history-') &&
          (w.key as ValueKey<String>).value != 'history-search-field' &&
          (w.key as ValueKey<String>).value != 'history-${created.id}',
    );
    expect(older, findsWidgets);
    final oldId = (tester.widget(older.first).key as ValueKey<String>).value
        .substring('history-'.length);
    await binding.reportDataForReview('history');
    await tester.tap(older.first);
    await waitFor(
      tester,
      () =>
          find.byType(ChatScreen).evaluate().length == 1 &&
          currentSession(tester).id == oldId,
    );
  });
}

extension on IntegrationTestWidgetsFlutterBinding {
  Future<void> reportDataForReview(String screen) async {
    // Optional pause for adb screencap from the host, with the app still visible.
    if (const bool.fromEnvironment('RYMESH_REVIEW_SCREENSHOTS')) {
      // ignore: avoid_print
      print('RYMESH_REVIEW_$screen');
      await Future<void>.delayed(const Duration(seconds: 4));
    }
  }
}

Future<void> waitFor(
  WidgetTester tester,
  bool Function() ready, {
  int attempts = 200,
}) async {
  for (var attempt = 0; attempt < attempts; attempt++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (ready()) return;
  }
  fail('Timed out waiting for console UI');
}
