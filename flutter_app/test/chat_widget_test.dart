import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/api/models.dart';
import 'package:rymesh_app/state/transcript.dart';
import 'package:rymesh_app/ui/widgets/event_tile.dart';

ConversationEvent ev(int seq, String kind, [Json payload = const {}]) =>
    ConversationEvent(seq, 'task', kind, payload, '');

void main() {
  test(
    'task snapshots prefer active work over the queue and clear terminal tasks',
    () {
      final detail = SessionDetail.fromJson({
        'session': {'id': 'chat'},
        'tasks': [
          {'id': 'q', 'status': 'pending', 'queue_ahead': 2},
          {'id': 'r', 'status': 'running'},
        ],
      });
      expect(detail.activity.activeTask?.id, 'r');
      final waiting = SessionActivity.fromJson({
        'tasks': [
          {'status': 'waiting_input'},
        ],
        'permissions': [
          {'id': 'p', 'status': 'pending'},
        ],
        'session_status': 'waiting_input',
      });
      expect(waiting.status, 'waiting_input');
      expect(waiting.pendingPermissions.single['id'], 'p');
      for (final status in [
        'completed',
        'failed',
        'cancelled',
        'interrupted',
      ]) {
        expect(
          SessionActivity.fromJson({
            'tasks': [
              {'status': status},
            ],
          }).status,
          'idle',
        );
      }
      final idle = SessionActivity.fromJson({
        'tasks': null,
        'permissions': null,
        'session_status': 'idle',
      });
      expect(idle.activeTask, isNull);
      expect(idle.status, 'idle');
    },
  );

  test(
    'turn folding preserves final answer, attention and trailing metadata',
    () {
      final turn = TranscriptTurn.fromEvents([
        ev(1, 'user'),
        ev(2, 'thinking'),
        ev(3, 'assistant'),
        ev(4, 'tool', {
          'id': 'read',
          'input': {'file_path': 'x'},
        }),
        ev(5, 'tool', {'id': 'read', 'status': 'running'}),
        ev(6, 'tool_result', {'id': 'read', 'output': 'contents'}),
        ev(7, 'error'),
        ev(8, 'assistant'),
        ev(9, 'raw'),
        ev(10, 'usage'),
        ev(11, 'usage', {
          'usage': {'input_tokens': 10},
        }),
        ev(12, 'notice', {'text': '任务结束：完成'}),
        ev(13, 'status', {'status': 'failed'}),
        ev(14, 'permission_result', {'permission_id': 'p'}),
        ev(15, 'status', {'status': 'completed'}),
      ]).single;
      expect(turn.user?.seq, 1);
      expect(turn.attention.map((e) => e.seq), [7]);
      expect(turn.steps.map((e) => e.seq), [2, 3, 4]);
      expect(turn.steps.last.payload['output'], 'contents');
      expect(turn.steps.last.payload['status'], 'completed');
      expect(turn.answer.map((e) => e.seq), [8, 13]);
      expect(turn.replyUsage, {'input_tokens': 10});
    },
  );

  testWidgets('tool disclosure fetches clipped output when opened', (
    tester,
  ) async {
    var fetches = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EventTile(
            event: ev(1, 'tool', {
              'name': 'shell',
              'input': {'command': 'pwd'},
              'output': {
                '__clipped': true,
                'seq': 2,
                'field': 'output',
                'preview': 'preview',
              },
            }),
            loadField: (seq, field) async {
              expect(seq, 2);
              expect(field, 'output');
              fetches++;
              return 'full body';
            },
          ),
        ),
      ),
    );
    expect(fetches, 0);
    expect(find.text('pwd'), findsOneWidget);
    await tester.tap(find.text("pwd"));
    await tester.pumpAndSettle();
    expect(fetches, 1);
    expect(find.text('full body'), findsOneWidget);
  });

  testWidgets('truncated tool output offers the full text, or an error', (
    tester,
  ) async {
    Future<void> open(Future<Map<String, dynamic>> Function(int) load) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EventTile(
              event: ev(7, 'tool_result', {
                'id': 'toolu_1',
                'output': 'head preview',
                'truncated': true,
                'truncated_fields': ['output'],
                'full_size': 300000,
              }),
              expanded: true,
              loadFull: load,
            ),
          ),
        ),
      );
      expect(find.text('head preview'), findsWidgets);
      expect(find.textContaining('293 KB'), findsOneWidget);
      await tester.tap(find.byKey(const Key('show-full-output')));
      await tester.pumpAndSettle();
    }

    await open((seq) async {
      expect(seq, 7);
      return {'output': 'line1\nline2 full'};
    });
    expect(find.text('line2 full'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    await open((_) async => throw Exception('HTTP 404'));
    expect(find.textContaining('no longer available'), findsOneWidget);
  });

  testWidgets('ClaudeBridge startup check is shown as status, not stderr', (
    tester,
  ) async {
    const line = '✓ [headless] 路由器代理 · VMISS Inc. [hosting] · 38.207.166.117';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EventTile(event: ev(10, 'stderr', {'text': line})),
        ),
      ),
    );
    expect(find.text(line), findsOneWidget);
    expect(find.text('Agent stderr'), findsNothing);
  });

  testWidgets(
    'renders message, usage, result and terminal status without raw labels',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                EventTile(event: ev(1, 'user', {'text': '**literal**'})),
                EventTile(event: ev(2, 'assistant', {'text': '**OK**'})),
                EventTile(
                  event: ev(3, 'usage', {
                    'usage': {'input_tokens': 10, 'output_tokens': 2},
                  }),
                ),
                EventTile(
                  event: ev(4, 'result', {'duration_ms': 1250, 'num_turns': 2}),
                ),
                EventTile(
                  event: ev(5, 'status', {
                    'status': 'interrupted',
                    'reason': 'lost',
                  }),
                ),
                EventTile(event: ev(6, 'raw', {'text': 'hidden'})),
              ],
            ),
          ),
        ),
      );
      expect(find.text('**literal**'), findsOneWidget);
      expect(find.text('OK', findRichText: true), findsOneWidget);
      expect(find.text('in 10 · out 2'), findsOneWidget);
      expect(find.text('1.3s · 2 turns'), findsOneWidget);
      expect(find.textContaining('Task ended · Interrupted'), findsOneWidget);
      expect(find.text('hidden'), findsNothing);
    },
  );
}
