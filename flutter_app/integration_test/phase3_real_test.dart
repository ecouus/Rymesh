import 'package:flutter_test/flutter_test.dart';

import 'draft_support.dart';

import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/main.dart';
import 'package:rymesh_app/ui/screens/chat_screen.dart';
import 'package:rymesh_app/ui/screens/home_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const scenario = String.fromEnvironment(
    'RYMESH_SCENARIO',
    defaultValue: 'codex',
  );
  const cwd = String.fromEnvironment('RYMESH_TEST_CWD');

  testWidgets('phase 3 real agent proof ($scenario)', (tester) async {
    expect(
      cwd.startsWith('/Users/pangtou/Project/rymesh/flutter_app/build/review'),
      isTrue,
      reason: 'Pass RYMESH_TEST_CWD under flutter_app/build/review*',
    );
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const RymeshApp());
    await waitFor(
      tester,
      () =>
          find.byType(HomeScreen).evaluate().isNotEmpty &&
          tester
              .widgetList<OutlinedButton>(find.byType(OutlinedButton))
              .any((button) => button.onPressed != null),
      attempts: 300,
    );
    await tester.pumpAndSettle();

    if (scenario == 'codex') {
      final chat = await createChat(tester, agent: 'codex', cwd: cwd);
      // 1. Mode picker
      await tester.tap(find.byKey(const Key('composer-plus')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('profile-chip')));
      await waitFor(
        tester,
        () => find.byType(SimpleDialogOption).evaluate().length >= 3,
      );
      final readOnlyOption = find.descendant(
        of: find.byType(SimpleDialog),
        matching: find.text('read-only'),
      );
      expect(readOnlyOption, findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(SimpleDialog),
          matching: find.text('workspace-write'),
        ),
        findsOneWidget,
      );
      await screenshot(tester, 'phase3-mode-picker.png');
      await tester.tap(readOnlyOption);
      await tester.pumpAndSettle();

      // 2. Model picker
      await tester.tap(find.byKey(const Key('composer-plus')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('model-chip')));
      await waitFor(
        tester,
        () => find.byType(SimpleDialogOption).evaluate().length >= 2,
        attempts: 300,
      );
      await screenshot(tester, 'phase3-model-picker.png');
      final defaultModel = find.widgetWithText(
        SimpleDialogOption,
        'Default model',
      );
      await tester.ensureVisible(defaultModel);
      await tester.tap(defaultModel);
      await tester.pumpAndSettle();

      // 3. Slash commands
      await tester.tap(find.byKey(const Key('composer-plus')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('slash-chip')));
      await waitFor(
        tester,
        () => find.byType(SimpleDialogOption).evaluate().isNotEmpty,
        attempts: 300,
      );
      await screenshot(tester, 'phase3-slash-commands.png');
      Navigator.of(tester.element(find.byType(SimpleDialog))).pop();
      await tester.pumpAndSettle();

      // 4. Codex approval — approve
      // ignore: avoid_print
      print('STEP codex: sending approve prompt');
      await sendPrompt(
        tester,
        'Run this exact shell command: rm -f /tmp/rymesh-codex-approve.txt && printf hi > /tmp/rymesh-codex-approve.txt',
      );
      await waitForPermissionCard(tester, attempts: 600);
      await tester.pumpAndSettle();
      await screenshot(tester, 'phase3-codex-approve.png');
      await tapAllowOption(tester);
      // ignore: avoid_print
      print('STEP codex: waiting for idle after approve');
      await waitForIdle(tester, chat, attempts: 900);
      await tester.pumpAndSettle();
      await screenshot(tester, 'phase3-codex-approved.png');

      // 5. Codex approval — deny with reason
      // ignore: avoid_print
      print('STEP codex: sending deny prompt');
      await sendPrompt(
        tester,
        'Run this exact shell command: rm -f /tmp/rymesh-codex-deny.txt && printf hi > /tmp/rymesh-codex-deny.txt',
      );
      await waitForPermissionCard(tester, attempts: 600);
      await tester.pumpAndSettle();
      await tapDenyOption(tester);
      await waitFor(
        tester,
        () => find.byKey(const Key('deny-reason-field')).evaluate().isNotEmpty,
      );
      await tester.ensureVisible(find.byKey(const Key('deny-reason-field')));
      tester
              .widget<TextField>(find.byKey(const Key('deny-reason-field')))
              .controller!
              .text =
          'Do not create deny-me.txt';
      await tester.pumpAndSettle();
      await screenshot(tester, 'phase3-codex-deny.png');
      await tester.ensureVisible(find.byKey(const Key('confirm-deny-button')));
      await tester.tap(find.byKey(const Key('confirm-deny-button')));
      // ignore: avoid_print
      print('STEP codex: waiting for idle after deny');
      await waitForIdle(tester, chat, attempts: 900);
      await tester.pumpAndSettle();
    } else if (scenario == 'claude') {
      final chat = await createChat(tester, agent: 'claude', cwd: cwd);
      // 1. Claude approval — approve
      // ignore: avoid_print
      print('STEP claude: sending approve prompt');
      await sendPrompt(
        tester,
        'Use the Bash tool to run: touch claude-approve.txt',
      );
      await waitForPermissionCard(tester, attempts: 900);
      await tester.pumpAndSettle();
      await screenshot(tester, 'phase4-approval-card.png');
      await tapAllowOption(tester);
      // ignore: avoid_print
      print('STEP claude: waiting for idle after approve');
      await waitForIdle(tester, chat, attempts: 900);
      await tester.pumpAndSettle();

      // 2. Claude question — answer
      // ignore: avoid_print
      print('STEP claude: sending question prompt');
      await sendPrompt(
        tester,
        'Use the AskUserQuestion tool to ask me to pick red or blue, then tell me my pick.',
      );
      await waitFor(
        tester,
        () => find.byType(Radio<int>).evaluate().isNotEmpty,
        attempts: 900,
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byType(Radio<int>).first);
      await tester.tap(find.byType(Radio<int>).first);
      await tester.pumpAndSettle();
      await screenshot(tester, 'phase4-question-radio.png');
      await tester.ensureVisible(find.byKey(const Key('submit-answer-button')));
      await tester.tap(find.byKey(const Key('submit-answer-button')));
      // ignore: avoid_print
      print('STEP claude: waiting for idle after question');
      await waitForIdle(tester, chat, attempts: 900);
      await tester.pumpAndSettle();
      await screenshot(tester, 'phase3-claude-question-answered.png');
    } else if (scenario == 'claude_question') {
      final chat = await createChat(tester, agent: 'claude', cwd: cwd);
      // ignore: avoid_print
      print('STEP claude_question: sending question prompt');
      await sendPrompt(
        tester,
        'Use the AskUserQuestion tool to ask me to pick red or blue, then tell me my pick.',
      );
      await waitFor(
        tester,
        () => find.byType(Radio<int>).evaluate().isNotEmpty,
        attempts: 900,
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byType(Radio<int>).first);
      await tester.tap(find.byType(Radio<int>).first);
      await tester.pumpAndSettle();
      await screenshot(tester, 'phase3-claude-question.png');
      await tester.ensureVisible(find.byKey(const Key('submit-answer-button')));
      await tester.tap(find.byKey(const Key('submit-answer-button')));
      // ignore: avoid_print
      print('STEP claude_question: waiting for idle after answer');
      await waitForIdle(tester, chat, attempts: 900);
      await tester.pumpAndSettle();
      await screenshot(tester, 'phase3-claude-question-answered.png');
    } else if (scenario == 'claude_deny') {
      final chat = await createChat(tester, agent: 'claude', cwd: cwd);
      // ignore: avoid_print
      print('STEP claude_deny: sending deny prompt');
      await sendPrompt(
        tester,
        'Use the Bash tool to run: touch claude-deny.txt',
      );
      await waitForPermissionCard(tester, attempts: 900);
      await tester.pumpAndSettle();
      await tapDenyOption(tester);
      await waitFor(
        tester,
        () => find.byKey(const Key('deny-reason-field')).evaluate().isNotEmpty,
      );
      await tester.ensureVisible(find.byKey(const Key('deny-reason-field')));
      tester
              .widget<TextField>(find.byKey(const Key('deny-reason-field')))
              .controller!
              .text =
          'Do not create claude-deny.txt';
      await tester.pumpAndSettle();
      await screenshot(tester, 'phase3-claude-deny.png');
      await tester.ensureVisible(find.byKey(const Key('confirm-deny-button')));
      await tester.tap(find.byKey(const Key('confirm-deny-button')));
      // ignore: avoid_print
      print('STEP claude_deny: waiting for idle after deny');
      await waitForIdle(tester, chat, attempts: 900);
      await tester.pumpAndSettle();
      await screenshot(tester, 'phase3-claude-denied.png');
    } else if (scenario == 'notification') {
      final chat = await createChat(tester, agent: 'claude', cwd: cwd);
      await sendPrompt(
        tester,
        'Use the Bash tool to run: touch notif-approve.txt',
      );
      final targetSessionId = currentSession(tester).id;
      // Return to HomeScreen while approval is pending.
      Navigator.of(tester.element(find.byType(ChatScreen))).pop();
      await waitFor(
        tester,
        () => find.byType(HomeScreen).evaluate().isNotEmpty,
      );
      // Wait for header pending-approvals badge to reflect the real pending approval.
      await waitFor(tester, () {
        final finder = find.byKey(const Key('pending-approvals'));
        if (finder.evaluate().isEmpty) return false;
        return tester.widget<IconButton>(finder).onPressed != null;
      }, attempts: 900);
      await tester.pumpAndSettle();
      await screenshot(tester, 'phase3-header-approvals.png');
      // Give ApprovalService time to poll and post the Android notification.
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      // Ask the host runner to expand the shade, capture phase3-notification.png, and tap it.
      // ignore: avoid_print
      print('RYMESH_TAP_NOTIFICATION $targetSessionId');
      await waitFor(tester, () {
        if (find.byType(ChatScreen).evaluate().isEmpty) return false;
        final opened = tester.widget<ChatScreen>(find.byType(ChatScreen));
        return opened.session.id == targetSessionId &&
            permissionCardFinder().evaluate().isNotEmpty;
      }, attempts: 600);
      await tester.pumpAndSettle();
      await screenshot(tester, 'phase3-notification-opened.png');
      // Cleanly deny the pending approval so no task is left running.
      await tapDenyOption(tester);
      await waitFor(
        tester,
        () =>
            find.byKey(const Key('confirm-deny-button')).evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(const Key('confirm-deny-button')));
      await waitForIdle(tester, chat, attempts: 600);
    } else {
      fail('Unknown RYMESH_SCENARIO: $scenario');
    }
  });
}

Future<ChatScreen> createChat(
  WidgetTester tester, {
  required String agent,
  required String cwd,
}) async {
  final chat = await openDraft(tester, agent: agent, cwd: cwd);
  final send = find.widgetWithIcon(IconButton, Icons.arrow_upward);
  await waitFor(
    tester,
    () => tester.widget<IconButton>(send).onPressed != null,
  );
  return chat;
}

Future<void> sendPrompt(WidgetTester tester, String prompt) async {
  final composer = find.byKey(const Key('composer-field'));
  await tester.ensureVisible(composer);
  tester.widget<TextField>(composer).controller!.text = prompt;
  await tester.pumpAndSettle();
  final send = find.byKey(const Key('send-button'));
  await tester.ensureVisible(send);
  await tester.tap(send);
  await tester.pump(const Duration(milliseconds: 300));
  await awaitCreated(tester);
}

Finder permissionCardFinder() => find.byWidgetPredicate(
  (w) =>
      w.key is ValueKey<String> &&
      (w.key as ValueKey<String>).value.startsWith('permission-card-'),
);

Future<void> waitForPermissionCard(
  WidgetTester tester, {
  int attempts = 900,
}) async {
  await waitFor(
    tester,
    () => permissionCardFinder().evaluate().isNotEmpty,
    attempts: attempts,
  );
}

Future<void> tapAllowOption(WidgetTester tester) async {
  final allow = find.byKey(const ValueKey('permission-option-allow'));
  if (allow.evaluate().isNotEmpty) {
    await tester.ensureVisible(allow.first);
    await tester.tap(allow.first);
    return;
  }
  final anyAllow = find.byWidgetPredicate(
    (w) =>
        w.key is ValueKey<String> &&
        (w.key as ValueKey<String>).value.startsWith('permission-option-') &&
        !(w.key as ValueKey<String>).value.contains('deny'),
  );
  expect(anyAllow, findsWidgets);
  await tester.ensureVisible(anyAllow.first);
  await tester.tap(anyAllow.first);
}

Future<void> tapDenyOption(WidgetTester tester) async {
  final deny = find.byKey(const ValueKey('permission-option-deny'));
  if (deny.evaluate().isNotEmpty) {
    await tester.ensureVisible(deny.first);
    await tester.tap(deny.first);
    return;
  }
  final anyDeny = find.byWidgetPredicate(
    (w) =>
        w.key is ValueKey<String> &&
        (w.key as ValueKey<String>).value.contains('deny'),
  );
  expect(anyDeny, findsWidgets);
  await tester.ensureVisible(anyDeny.first);
  await tester.tap(anyDeny.first);
}

Future<void> waitForIdle(
  WidgetTester tester,
  ChatScreen chat, {
  int attempts = 900,
}) async {
  for (var attempt = 0; attempt < attempts; attempt++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (attempt % 15 == 0) {
      final detail = await chat.api.sessionDetail(
        currentSession(tester).id,
        node: chat.node,
      );
      if (detail.activity.activeTask == null) return;
    }
  }
  fail('Timed out waiting for task to finish');
}

Future<void> screenshot(WidgetTester tester, String name) async {
  // ignore: avoid_print
  print('RYMESH_SCREENSHOT $name');
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 100));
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
  fail('Timed out waiting for condition');
}
