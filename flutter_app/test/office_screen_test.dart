import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/api/models.dart';
import 'package:rymesh_app/ui/screens/office_screen.dart';
import 'package:rymesh_app/ui/theme.dart';

void main() {
  testWidgets('an office desk and its actor open the matching session', (
    tester,
  ) async {
    final opened = <String>[];
    await _showOffice(
      tester,
      sessions: [for (final agent in _agents.take(4)) _session(agent)],
      tasks: [for (final agent in _agents.take(4)) _task(agent, 'running')],
      onOpenSession: (session) => opened.add(session.agent),
    );

    await tester.tap(find.byKey(const ValueKey('office-desk-agy')));
    await tester.tap(find.byKey(const ValueKey('office-actor-codex')));
    final desk = tester.getCenter(
      find.byKey(const ValueKey('office-desk-agy')),
    );
    await tester.tapAt(Offset(180, desk.dy)); // The central aisle is empty.

    expect(opened, ['agy', 'codex']);
  });

  testWidgets(
    'approval requests, input questions, and agents without desks are reachable',
    (tester) async {
      final opened = <String>[];
      await _showOffice(
        tester,
        sessions: [_session('codex'), _session('pi')],
        tasks: [_task('codex', 'waiting_input'), _task('pi', 'waiting_input')],
        permissions: [
          _request('shell', 'codex', 'permission'),
          _request('edit', 'codex', 'permission'),
          _request('question', 'pi', 'question'),
        ],
        onOpenApproval: (request) => opened.add(request['id'] as String),
      );

      expect(find.text('Approvals 2'), findsOneWidget);
      expect(find.text('Waiting 1'), findsOneWidget);
      expect(find.byKey(const ValueKey('office-actor-pi')), findsNothing);

      await tester.tap(find.byKey(const Key('office-approvals')));
      await tester.pumpAndSettle();
      expect(find.text('shell'), findsOneWidget);
      expect(find.text('question'), findsNothing);
      await tester.tap(find.text('edit'));
      await tester.pumpAndSettle();
      expect(opened, ['edit']);

      await tester.tap(find.byKey(const ValueKey('office-desk-codex')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('shell'));
      await tester.pumpAndSettle();
      expect(opened, ['edit', 'shell']);

      await tester.tap(find.byKey(const Key('office-other-agents')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('pi'));
      await tester.pumpAndSettle();
      expect(opened, ['edit', 'shell', 'question']);
    },
  );
}

const _agents = ['codex', 'claude', 'agy', 'hermes', 'pi'];

Future<void> _showOffice(
  WidgetTester tester, {
  List<Json> sessions = const [],
  List<Json> tasks = const [],
  List<Json> permissions = const [],
  void Function(Session)? onOpenSession,
  void Function(Json)? onOpenApproval,
}) async {
  await tester.binding.setSurfaceSize(const Size(360, 700));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final data = Bootstrap.fromJson({
    'agents': [
      for (final name in _agents) {'name': name, 'available': true},
    ],
    'sessions': sessions,
    'tasks': tasks,
    'permissions': permissions,
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: RymeshTheme.light,
      home: Scaffold(
        body: OfficeScreen(
          active: false,
          nodeId: 'local',
          nodeOnline: true,
          loading: false,
          bootstrap: data,
          topInset: 82,
          bottomInset: 82,
          onOpenAgent: (_) {},
          onOpenSession: onOpenSession ?? (_) {},
          onOpenApproval: onOpenApproval ?? (_) {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Json _session(String agent) => {
  'id': agent,
  'agent': agent,
  'title': 'agent session',
};
Json _task(String agent, String status) => {
  'id': 'task-agent',
  'session_id': agent,
  'status': status,
};
Json _request(String id, String agent, String kind) => {
  'id': id,
  'session_id': agent,
  'status': 'pending',
  'kind': kind,
  'tool_name': id,
};
