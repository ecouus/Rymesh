import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/api/models.dart';
import 'package:rymesh_app/ui/screens/chat_screen.dart';
import 'package:rymesh_app/ui/screens/home_screen.dart';

/// The live conversation of the open chat screen (empty id while it is still a draft).
Session currentSession(WidgetTester tester) =>
    (tester.state(find.byType(ChatScreen)) as dynamic).session as Session;

Future<void> waitUntil(
  WidgetTester tester,
  bool Function() ready, {
  int attempts = 600,
  String what = 'condition',
}) async {
  for (var i = 0; i < attempts; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (ready()) return;
  }
  fail('Timed out waiting for $what');
}

/// Taps the agent row on home, sets the working directory through the draft
/// chip, and proves through the console API that nothing was created.
Future<ChatScreen> openDraft(
  WidgetTester tester, {
  required String agent,
  required String cwd,
}) async {
  final row = find.byKey(ValueKey('agent-row-$agent'));
  await waitUntil(
    tester,
    () => row.evaluate().isNotEmpty,
    what: 'agent row $agent',
  );
  final state = tester.widget<HomeScreen>(find.byType(HomeScreen)).state;
  final api = state.api!;
  final node = state.node;
  final before = (await api.bootstrap(node: node)).sessions.length;
  await tester.tap(row);
  await waitUntil(
    tester,
    () => find.byType(ChatScreen).evaluate().isNotEmpty,
    what: 'draft chat',
  );
  await tester.pumpAndSettle();
  final chat = tester.widget<ChatScreen>(find.byType(ChatScreen));
  expect(chat.session.id, isEmpty);
  expect(chat.session.agent, agent);
  expect(find.byKey(const Key('draft-cwd-chip')), findsOneWidget);
  await tester.tap(find.byKey(const Key('draft-cwd-chip')));
  await tester.pumpAndSettle();
  await tester.enterText(find.byKey(const Key('draft-cwd-field')), cwd);
  await tester.tap(find.byKey(const Key('draft-cwd-save')));
  await tester.pumpAndSettle();
  await tester.pump(const Duration(seconds: 1));
  final after = (await api.bootstrap(node: node)).sessions.length;
  expect(after, before, reason: 'opening a draft must not create a session');
  return chat;
}

/// Waits until the first send created the session, and prints its id.
Future<Session> awaitCreated(WidgetTester tester) async {
  await waitUntil(
    tester,
    () => currentSession(tester).id.isNotEmpty,
    what: 'session creation',
  );
  final session = currentSession(tester);
  // ignore: avoid_print
  print('RYMESH_CONVERSATION_ID ${session.agent} ${session.id}');
  return session;
}
