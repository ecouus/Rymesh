import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/api/client.dart';
import 'package:rymesh_app/api/models.dart';
import 'package:rymesh_app/ui/screens/chat_screen.dart';
import 'package:rymesh_app/ui/screens/group_create_screen.dart';
import 'package:rymesh_app/ui/screens/group_screen.dart';
import 'package:rymesh_app/ui/theme.dart';

Json groupJson({
  String phase = 'discuss',
  bool merged = false,
  String claudeState = 'running',
  bool needsYou = false,
  int unread = 0,
  int round = 0,
  List<String> pending = const [],
  int progressDone = 0,
  int progressTotal = 0,
  int memberCount = 2,
}) => {
  'id': 'g1',
  'title': 'Auth work',
  'cwd': '/work/app',
  'phase': phase,
  'host': 'claude',
  'settings': {'max_hops': 3, 'max_replies': 10, 'profile': 'read-only'},
  'members': [
    {
      'name': 'claude',
      'agent': 'claude',
      'session_id': 's-claude',
      'role': 'host',
      'settings': {'model': 'opus', 'effort': 'high'},
      'state': claudeState,
    },
    {
      'name': 'codex',
      'agent': 'codex',
      'session_id': 's-codex',
      'role': 'member',
      'settings': <String, dynamic>{},
      'state': 'idle',
    },
    for (var i = 2; i < memberCount; i++)
      {
        'name': 'extra$i',
        'agent': 'codex',
        'session_id': 's-extra$i',
        'role': 'member',
        'settings': <String, dynamic>{},
        'state': 'idle',
      },
  ],
  'round': round,
  'pending_branches': pending,
  'progress': {'done': progressDone, 'total': progressTotal},
  'approved_plan_seq': 0,
  'last_seq': 9,
  'needs_you': needsYou,
  'merged': merged,
  'unread': unread,
  'created_at': '2026-12-21T00:00:00Z',
  'updated_at': '2026-12-21T00:00:00Z',
};

Json ev(
  int seq,
  String kind, {
  String sender = 'claude',
  String target = '',
  int hop = 0,
  String body = '',
  Json meta = const {},
  int round = 0,
}) => {
  'seq': seq,
  'group_id': 'g1',
  'kind': kind,
  'root': 1,
  'sender': sender,
  'target': target,
  'hop': hop,
  'depth': 0,
  'task_id': '',
  'body': body,
  'meta': meta,
  'ts': '2026-12-21T00:00:00Z',
  'round': round,
};

class Fake {
  Fake(
    this.events, {
    String phase = 'discuss',
    bool merged = false,
    String claudeState = 'running',
    bool needsYou = false,
    int round = 0,
    List<String> pending = const [],
    int progressDone = 0,
    int progressTotal = 0,
    int memberCount = 2,
  }) : group = groupJson(
         phase: phase,
         merged: merged,
         claudeState: claudeState,
         needsYou: needsYou,
         round: round,
         pending: pending,
         progressDone: progressDone,
         progressTotal: progressTotal,
         memberCount: memberCount,
       );
  final List<Json> events;
  Json group;
  final posts = <String, Json>{};
  final paths = <String>[];

  RymeshApi api() => RymeshApi(
    'http://fixture.invalid',
    client: MockClient((request) async {
      final path = request.url.path;
      paths.add('${request.method} $path');
      http.Response ok(Object body, [int code = 200]) => http.Response(
        jsonEncode(body),
        code,
        headers: {'content-type': 'application/json'},
      );
      if (path.endsWith('/stream')) return http.Response('', 404);
      if (path == '/api/groups/g1/events') {
        return ok({'events': events, 'has_more': false});
      }
      if (path == '/api/groups/g1' && request.method == 'GET') {
        return ok({'group': group});
      }
      if (request.method == 'POST') {
        posts[path] = request.body.isEmpty
            ? {}
            : jsonDecode(request.body) as Json;
        if (path.endsWith('/messages')) {
          return ok({
            'event': ev(99, 'msg', sender: 'user', body: 'hi there'),
          }, 202);
        }
        return ok({});
      }
      return ok({});
    }),
  );
}

Future<void> pumpGroup(
  WidgetTester tester,
  Fake fake, {
  Size size = const Size(900, 1800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final api = fake.api();
  addTearDown(api.close);
  await tester.pumpWidget(
    MaterialApp(
      theme: RymeshTheme.light,
      home: GroupScreen(
        api: api,
        group: Group.fromJson(fake.group),
        node: 'local',
        retry: const Duration(milliseconds: 50),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 100));
}

Future<void> dispose(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(milliseconds: 200));
}

void main() {
  main2();
  group('models', () {
    test('Group parses members, settings and flags', () {
      final g = Group.fromJson(groupJson(needsYou: true, unread: 3));
      expect(g.phase, 'discuss');
      expect(g.host, 'claude');
      expect(g.settings.maxHops, 3);
      expect(g.settings.maxContinue, 5, reason: 'missing keys use defaults');
      expect(g.members.map((m) => m.name), ['claude', 'codex']);
      expect(g.members.first.isHost, isTrue);
      expect(g.members.first.model, 'opus');
      expect(g.members.first.busy, isTrue);
      expect(g.needsYou, isTrue);
      expect(g.unread, 3);
      expect(g.member('codex')?.sessionId, 's-codex');
    });

    test('GroupEvent tolerates unknown kinds, fields and null meta', () {
      final e = GroupEvent.fromJson({
        'seq': 5,
        'kind': 'future_kind',
        'meta': null,
        'extra': 1,
      });
      expect(e.kind, 'future_kind');
      expect(e.meta, isEmpty);
      expect(e.hidden, isFalse);
      expect(
        GroupEvent.fromJson(ev(2, 'msg', meta: {'quiet': true})).hidden,
        isTrue,
      );
      expect(
        GroupEvent.fromJson(ev(3, 'msg', sender: 'user')).fromUser,
        isTrue,
      );
    });

    test('Bootstrap carries groups and keeps them in snapshots', () {
      final b = Bootstrap.fromJson({
        'agents': [],
        'sessions': [],
        'groups': [groupJson()],
      });
      expect(b.groups.single.id, 'g1');
      expect((b.toSnapshotJson()['groups'] as List), hasLength(1));
      expect(Bootstrap.fromJson({'agents': []}).groups, isEmpty);
    });

    test('member names are auto-numbered per agent', () {
      expect(nextMemberName('codex', []), 'codex');
      expect(nextMemberName('codex', ['codex']), 'codex2');
      expect(nextMemberName('codex', ['codex', 'codex2']), 'codex3');
    });
  });

  testWidgets('timeline hides quiet replies and shows deliver pills', (
    tester,
  ) async {
    final fake = Fake([
      ev(1, 'msg', sender: 'user', body: 'design the login'),
      ev(2, 'deliver', sender: 'claude', target: 'codex', hop: 2),
      ev(3, 'msg', sender: 'codex', body: 'visible reply'),
      ev(4, 'msg', sender: 'codex', body: 'quiet', meta: {'quiet': true}),
      ev(5, 'future', body: 'newer console note'),
    ]);
    await pumpGroup(tester, fake);
    expect(find.text('claude → codex · 2/3'), findsOneWidget);
    expect(find.byKey(const Key('deliver-2')), findsOneWidget);
    expect(find.byKey(const Key('msg-2')), findsNothing);
    expect(find.text('visible reply'), findsOneWidget);
    expect(find.byKey(const Key('msg-4')), findsNothing);
    expect(find.text('newer console note'), findsOneWidget);
    expect(find.byKey(const Key('group-phase-bar')), findsNothing);
    expect(find.byKey(const Key('group-member-strip')), findsNothing);
    await dispose(tester);
  });

  testWidgets('plan card: approve sends the plan seq', (tester) async {
    final fake = Fake([
      ev(1, 'msg', sender: 'user', body: 'go'),
      ev(2, 'plan', body: '1. do it', meta: {'title': 'Login'}),
    ], phase: 'awaiting_approval');
    await pumpGroup(tester, fake);
    expect(find.byKey(const Key('plan-card-2')), findsOneWidget);
    expect(find.byKey(const Key('plan-edit')), findsOneWidget);
    expect(find.byKey(const Key('plan-reject')), findsOneWidget);
    await tester.tap(find.byKey(const Key('plan-approve')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(fake.posts['/api/groups/g1/approve'], {
      'plan_seq': 2,
      'mode': 'execute',
    });
    await dispose(tester);
  });

  testWidgets('plan card: adopt ends the round without executing', (
    tester,
  ) async {
    final fake = Fake([
      ev(2, 'plan', body: 'conclusion', meta: {'title': 'T'}),
    ], phase: 'awaiting_approval');
    await pumpGroup(tester, fake);
    await tester.tap(find.byKey(const Key('plan-adopt')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(fake.posts['/api/groups/g1/approve'], {
      'plan_seq': 2,
      'mode': 'adopt',
    });
    await dispose(tester);
  });

  testWidgets('plan card badge: adopted vs approved', (tester) async {
    final adopted = Fake([
      ev(2, 'plan', body: 'p'),
      ev(
        3,
        'approve',
        sender: 'user',
        meta: {'approved': true, 'plan_seq': 2, 'mode': 'adopt'},
      ),
    ], phase: 'idle');
    await pumpGroup(tester, adopted);
    expect(find.text('Adopted'), findsNWidgets(2)); // badge and pill
    expect(find.text('Approved'), findsNothing);
    await dispose(tester);
    final executed = Fake([
      ev(2, 'plan', body: 'p'),
      ev(
        3,
        'approve',
        sender: 'user',
        meta: {'approved': true, 'plan_seq': 2, 'mode': 'execute'},
      ),
    ], phase: 'execute');
    await pumpGroup(tester, executed);
    expect(find.text('Approved'), findsNWidgets(2));
    expect(find.text('Adopted'), findsNothing);
    await dispose(tester);
  });

  testWidgets('plan card: edit then approve and send back with a note', (
    tester,
  ) async {
    final fake = Fake([
      ev(2, 'plan', body: 'old plan'),
    ], phase: 'awaiting_approval');
    await pumpGroup(tester, fake);
    await tester.tap(find.byKey(const Key('plan-edit')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('plan-edit-field')),
      'new plan',
    );
    await tester.tap(find.byKey(const Key('plan-edit-submit')));
    await tester.pumpAndSettle();
    expect(fake.posts['/api/groups/g1/approve'], {
      'plan_seq': 2,
      'mode': 'execute',
      'edited_text': 'new plan',
    });
    await tester.tap(find.byKey(const Key('plan-edit')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('plan-edit-field')), 'v3');
    await tester.tap(find.byKey(const Key('plan-edit-adopt')));
    await tester.pumpAndSettle();
    expect(fake.posts['/api/groups/g1/approve'], {
      'plan_seq': 2,
      'mode': 'adopt',
      'edited_text': 'v3',
    });
    await tester.tap(find.byKey(const Key('plan-reject')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('plan-reject-field')),
      'too big',
    );
    await tester.tap(find.byKey(const Key('plan-reject-submit')));
    await tester.pumpAndSettle();
    expect(fake.posts['/api/groups/g1/approve'], {
      'reject': true,
      'note': 'too big',
    });
    await dispose(tester);
  });

  testWidgets('plan buttons disappear once the phase moved on', (tester) async {
    final fake = Fake([ev(2, 'plan', body: 'p')], phase: 'execute');
    await pumpGroup(tester, fake);
    expect(find.byKey(const Key('plan-card-2')), findsOneWidget);
    expect(find.byKey(const Key('plan-approve')), findsNothing);
    await dispose(tester);
  });

  testWidgets('Continue chip only when the limit allows it', (tester) async {
    final fake = Fake(needsYou: true, [
      ev(
        3,
        'system',
        sender: 'system',
        body: 'hop limit',
        meta: {'code': 'limit', 'can_continue': true, 'needs_you': true},
      ),
    ]);
    await pumpGroup(tester, fake);
    await tester.tap(find.byKey(const Key('group-continue')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(fake.posts.containsKey('/api/groups/g1/continue'), isTrue);
    await dispose(tester);

    final blocked = Fake(needsYou: true, [
      ev(
        3,
        'system',
        sender: 'system',
        body: 'hop limit',
        meta: {'code': 'limit', 'can_continue': false},
      ),
    ]);
    await pumpGroup(tester, blocked);
    expect(find.byKey(const Key('system-card-3')), findsOneWidget);
    expect(find.byKey(const Key('group-continue')), findsNothing);
    await dispose(tester);
  });

  testWidgets('assign, report and review render as cards', (tester) async {
    final fake = Fake([
      ev(
        4,
        'assign',
        sender: 'claude',
        target: 'codex',
        body: 'write api',
        meta: {
          'name': 'api',
          'worktree_path': '/work/app/.rymesh/worktrees/g1/api',
          'branch': 'rymesh/g1/api',
        },
      ),
      ev(
        5,
        'report',
        sender: 'codex',
        body: 'done',
        meta: {'diff_stat': ' a.go | 2 +-'},
      ),
      ev(
        6,
        'review',
        body: 'ok',
        meta: {'verdict': 'rework', 'to': 'codex', 'note': 'add tests'},
      ),
    ], phase: 'review');
    await pumpGroup(tester, fake);
    expect(find.byKey(const Key('assign-card-4')), findsOneWidget);
    expect(find.text('Branch rymesh/g1/api'), findsOneWidget);
    expect(find.text(' a.go | 2 +-'), findsOneWidget);
    expect(find.text('add tests'), findsOneWidget);
    await dispose(tester);
  });

  testWidgets('composer sends and @chips insert mentions', (tester) async {
    final fake = Fake([ev(1, 'msg', sender: 'user', body: 'hello')]);
    await pumpGroup(tester, fake);
    await tester.tap(find.byKey(const Key('mention-codex')));
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(
      find.byKey(const Key('group-composer-field')),
    );
    expect(field.controller!.text, '@codex ');
    await tester.enterText(
      find.byKey(const Key('group-composer-field')),
      '@codex hi there',
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('group-send-button')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(fake.posts['/api/groups/g1/messages']!['text'], '@codex hi there');
    expect(fake.posts['/api/groups/g1/messages']!['request_id'], isNotEmpty);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const Key('msg-99')), findsOneWidget);
    expect(find.byKey(const Key('group-ask-plan')), findsNothing);
    await dispose(tester);
  });

  testWidgets('stop, resume and merge actions', (tester) async {
    final fake = Fake([ev(1, 'msg', sender: 'user', body: 'x')]);
    await pumpGroup(tester, fake);
    await tester.tap(find.byKey(const Key('group-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('group-stop')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(fake.posts.containsKey('/api/groups/g1/stop'), isTrue);
    await dispose(tester);

    final paused = Fake([
      ev(1, 'msg', sender: 'user', body: 'x'),
    ], phase: 'paused');
    await pumpGroup(tester, paused);
    expect(find.text('Paused'), findsOneWidget);
    await tester.tap(find.byKey(const Key('group-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('group-resume')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(paused.posts.containsKey('/api/groups/g1/resume'), isTrue);
    await dispose(tester);

    final done = Fake(
      [ev(1, 'msg', sender: 'user', body: 'x')],
      phase: 'idle',
      pending: ['rymesh/g1/r1-api'],
    );
    await pumpGroup(tester, done);
    await tester.tap(find.byKey(const Key('group-merge')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('group-merge-confirm')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(done.posts.containsKey('/api/groups/g1/merge'), isTrue);
    await dispose(tester);
  });

  testWidgets('rymesh blocks are hidden from message bubbles', (tester) async {
    const assign = '```rymesh-assign\nname: a\n```';
    final fake = Fake([
      ev(1, 'msg', sender: 'claude', body: 'Dispatching now.\n\n$assign'),
      ev(2, 'msg', sender: 'claude', body: assign),
      ev(3, 'msg', sender: 'claude', body: 'Try:\n```sh\nls -la\n```'),
    ]);
    await pumpGroup(tester, fake);
    expect(find.text('Dispatching now.'), findsOneWidget);
    expect(find.textContaining('rymesh-assign'), findsNothing);
    expect(find.textContaining('name: a'), findsNothing);
    expect(find.byKey(const Key('msg-2')), findsNothing);
    expect(find.textContaining('ls -la'), findsOneWidget);
    await dispose(tester);
  });

  test('stripRymeshBlocks keeps prose and other fences', () {
    expect(stripRymeshBlocks('a\n```rymesh-plan\nx\n```\nb'), 'a\nb');
    expect(stripRymeshBlocks('```rymesh-review\nx\n```'), '');
    expect(stripRymeshBlocks('```sh\nx\n```'), '```sh\nx\n```');
  });

  testWidgets('merge chip hides when no branch is pending', (tester) async {
    final fake = Fake([ev(1, 'msg', sender: 'user', body: 'x')], phase: 'idle');
    await pumpGroup(tester, fake);
    expect(find.byKey(const Key('group-merge')), findsNothing);
    await dispose(tester);
  });

  testWidgets('action row: merge first, then continue, then @chips', (
    tester,
  ) async {
    final fake = Fake(
      [
        ev(
          3,
          'system',
          sender: 'system',
          body: 'limit',
          meta: {'code': 'limit', 'can_continue': true, 'needs_you': true},
        ),
      ],
      phase: 'discuss',
      needsYou: true,
      pending: ['b1', 'b2'],
    );
    await pumpGroup(tester, fake);
    final row = find.byKey(const Key('group-action-row'));
    expect(tester.widget<ListView>(row).scrollDirection, Axis.horizontal);
    double x(String k) => tester.getTopLeft(find.byKey(Key(k))).dx;
    expect(x('group-merge'), lessThan(x('group-continue')));
    expect(x('group-continue'), lessThan(x('mention-claude')));
    expect(x('mention-claude'), lessThan(x('mention-codex')));
    expect(find.byKey(const Key('group-ask-plan')), findsNothing);
    expect(find.text('Ask lead for a plan'), findsNothing);
    await dispose(tester);
  });

  testWidgets('status line texts and colors', (tester) async {
    Future<void> check(
      Fake fake,
      String text, {
      Color? color,
      bool orange = false,
    }) async {
      await pumpGroup(tester, fake);
      expect(find.text(text), findsOneWidget, reason: text);
      final t = tester.widget<Text>(find.text(text));
      if (orange) expect(t.style!.color, RymeshTheme.warning);
      if (color != null) expect(t.style!.color, color);
      await dispose(tester);
    }

    Future<void> grey(Fake fake, String text) async {
      await pumpGroup(tester, fake);
      final t = tester.widget<Text>(find.text(text));
      expect(t.style!.color, isNot(RymeshTheme.warning));
      expect(t.style!.color, isNot(RymeshTheme.success));
      await dispose(tester);
    }

    await grey(Fake([], phase: 'idle'), 'Idle');
    await check(
      Fake([], phase: 'discuss', round: 3),
      'Round 3 · Discussing',
      color: RymeshTheme.success,
    );
    await check(
      Fake([], phase: 'awaiting_approval', claudeState: 'idle'),
      'Awaiting your approval',
      orange: true,
    );
    await check(
      Fake([], phase: 'execute', progressDone: 1, progressTotal: 3),
      'Executing 1/3',
      color: RymeshTheme.success,
    );
    await check(
      Fake([], phase: 'review'),
      'Reviewing',
      color: RymeshTheme.success,
    );
    await check(
      Fake([], phase: 'paused', claudeState: 'idle'),
      'Paused',
      orange: true,
    );
    await check(
      Fake([], phase: 'idle', pending: ['a', 'b']),
      'Idle · 2 branches to merge',
    );
  });

  testWidgets('status sheet lists phase, round and members', (tester) async {
    final fake = Fake([], phase: 'discuss', round: 2);
    await pumpGroup(tester, fake);
    await tester.tap(find.byKey(const Key('group-status')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('group-status-sheet')), findsOneWidget);
    expect(find.byKey(const Key('status-round')), findsOneWidget);
    expect(find.byKey(const Key('status-member-claude')), findsOneWidget);
    expect(find.byKey(const Key('status-member-codex')), findsOneWidget);
    await dispose(tester);
  });

  testWidgets('avatar stack caps at four, marks workers, opens settings', (
    tester,
  ) async {
    final fake = Fake([], phase: 'discuss', memberCount: 6);
    await pumpGroup(tester, fake);
    expect(find.byKey(const Key('stack-more')), findsOneWidget);
    expect(find.text('+2'), findsOneWidget);
    expect(find.byKey(const Key('stack-working-claude')), findsOneWidget);
    expect(find.byKey(const Key('stack-working-codex')), findsNothing);
    await tester.tap(find.byKey(const Key('group-avatar-stack')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('group-settings')), findsNothing);
    expect(find.text('Group settings'), findsWidgets);
    await dispose(tester);
  });

  testWidgets(
    'two members fit next to the title and use their own mention icons',
    (tester) async {
      await pumpGroup(tester, Fake([]), size: const Size(360, 800));
      final stack = find.byKey(const Key('group-avatar-stack'));
      expect(
        find.descendant(of: stack, matching: find.byType(Image)),
        findsNWidgets(2),
      );
      expect(find.byKey(const Key('stack-more')), findsNothing);
      expect(
        tester.getTopLeft(find.text('Auth work')).dx -
            tester.getTopRight(stack).dx,
        8,
      );

      for (final agent in ['claude', 'codex']) {
        final icon = find.descendant(
          of: find.byKey(Key('mention-$agent')),
          matching: find.byType(Image),
        );
        expect(
          (tester.widget<Image>(icon).image as AssetImage).assetName,
          'assets/agents/$agent.png',
        );
      }
      await dispose(tester);
    },
  );

  testWidgets('group and single chat align on a narrow screen', (tester) async {
    final fake = Fake([
      ev(1, 'msg', sender: 'user', body: 'hi'),
    ], memberCount: 6);
    await pumpGroup(tester, fake, size: const Size(360, 800));
    final groupField = tester.getRect(
      find.byKey(const Key('group-composer-field')),
    );
    final groupStatusButton = tester.getRect(
      find.byKey(const Key('group-stats-button')),
    );
    final mentionBar = tester.getRect(
      find.byKey(const Key('group-action-row')),
    );
    expect(mentionBar.bottom, lessThan(groupField.top));
    expect(find.text('+4'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await dispose(tester);

    final api = fake.api();
    addTearDown(api.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: RymeshTheme.light,
        home: ChatScreen.draft(
          api: api,
          agent: 'codex',
          cwd: '/work/app',
          node: 'local',
          profile: 'read-only',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(const Key('composer-field'))), groupField);
    expect(
      tester.getRect(find.byKey(const Key('chat-stats-button'))),
      groupStatusButton,
    );
    expect(find.byKey(const Key('group-action-row')), findsNothing);
    await dispose(tester);
  });

  for (final isGroup in [false, true]) {
    testWidgets(
      'keyboard keeps the latest message visible in ${isGroup ? 'group' : 'single'} chat',
      (tester) async {
        const size = Size(390, 800);
        const latest = 'Message 30';
        if (isGroup) {
          await pumpGroup(
            tester,
            Fake([
              for (var i = 1; i <= 30; i++)
                ev(i, 'msg', sender: 'user', body: 'Message $i'),
            ]),
            size: size,
          );
        } else {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          const session = Session(
            'chat',
            'codex',
            '/work/app',
            '',
            '',
            '',
            '',
            {},
          );
          final api = RymeshApi(
            'http://fixture.invalid',
            client: MockClient((request) async {
              final path = request.url.path;
              if (path.endsWith('/stream')) return http.Response('', 404);
              final body = switch (path) {
                '/api/sessions/chat' => {
                  'session': {
                    'id': 'chat',
                    'agent': 'codex',
                    'cwd': '/work/app',
                  },
                },
                '/api/sessions/chat/events' => {
                  'events': [
                    for (var i = 1; i <= 30; i++)
                      {
                        'seq': i,
                        'kind': 'user',
                        'task_id': 'task-$i',
                        'payload': {'text': 'Message $i'},
                      },
                  ],
                },
                _ => {'permissions': []},
              };
              return http.Response(
                jsonEncode(body),
                200,
                headers: {'content-type': 'application/json'},
              );
            }),
          );
          addTearDown(api.close);
          await tester.pumpWidget(
            MaterialApp(
              theme: RymeshTheme.light,
              home: ChatScreen(
                api: api,
                session: session,
                node: 'local',
                profile: 'read-only',
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        final timeline = find.byType(CustomScrollView);
        final scroll = tester.widget<CustomScrollView>(timeline).controller!;
        final field = find.byKey(
          Key(isGroup ? 'group-composer-field' : 'composer-field'),
        );
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await tester.pumpAndSettle();
        final initialBottom = tester.getBottomLeft(find.text(latest)).dy;
        // A newly opened transcript may still have an estimated bottom offset.
        scroll.jumpTo(scroll.position.maxScrollExtent - 160);
        await tester.pumpAndSettle();
        await tester.tap(field);
        await tester.pumpAndSettle();

        for (final inset in [120.0, 300.0]) {
          tester.view.viewInsets = FakeViewPadding(bottom: inset);
          await tester.pumpAndSettle();
          expect(scroll.position.extentAfter, closeTo(0, 1));
          final messageBottom = tester.getBottomLeft(find.text(latest)).dy;
          expect(messageBottom, lessThan(initialBottom - inset));
          expect(messageBottom, lessThan(tester.getTopLeft(field).dy));
        }

        tester.view.viewInsets = const FakeViewPadding();
        await tester.pumpAndSettle();
        await tester.drag(timeline, const Offset(0, 400));
        await tester.pumpAndSettle();
        final historyOffset = scroll.offset;
        await tester.tap(field);
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.pumpAndSettle();
        expect(scroll.offset, closeTo(historyOffset, 1));
        await dispose(tester);
        await tester.pump(const Duration(seconds: 2));
      },
    );
  }

  testWidgets('round_started renders as a divider', (tester) async {
    final fake = Fake(
      [
        ev(
          1,
          'system',
          sender: 'system',
          body: 'Add signup',
          meta: {'code': 'round_started', 'round': 2, 'title': 'Add signup'},
          round: 2,
        ),
      ],
      phase: 'discuss',
      round: 2,
    );
    await pumpGroup(tester, fake);
    expect(find.byKey(const Key('round-divider-1')), findsOneWidget);
    expect(find.text('Round 2 · Add signup'), findsOneWidget);
    expect(find.byKey(const Key('system-card-1')), findsNothing);
    await dispose(tester);
  });

  test('old done phase reads as idle; round fields parse', () {
    final g = Group.fromJson({...groupJson(phase: 'done'), 'round': 4});
    expect(g.phase, 'idle');
    expect(g.round, 4);
    expect(g.pendingBranches, isEmpty);
    expect(
      Group.fromJson(groupJson(pending: ['x'], progressTotal: 2))
          .progress
          .total,
      2,
    );
    expect(GroupEvent.fromJson(ev(1, 'msg', round: 3)).round, 3);
  });

  testWidgets('deliver pill shows hop only for chat', (tester) async {
    final fake = Fake([
      ev(
        1,
        'deliver',
        sender: 'system',
        target: 'codex',
        hop: 3,
        meta: {'purpose': 'plan'},
      ),
      ev(
        2,
        'deliver',
        sender: 'claude',
        target: 'codex',
        hop: 1,
        meta: {'purpose': 'chat'},
      ),
    ]);
    await pumpGroup(tester, fake);
    expect(find.text('system → codex · plan'), findsOneWidget);
    expect(find.text('claude → codex · 1/3'), findsOneWidget);
    await dispose(tester);
  });

  testWidgets('stop hides while awaiting approval and nothing runs', (
    tester,
  ) async {
    final idle = Fake(
      [ev(1, 'msg', sender: 'user', body: 'x')],
      phase: 'awaiting_approval',
      claudeState: 'idle',
    );
    await pumpGroup(tester, idle);
    await tester.tap(find.byKey(const Key('group-menu')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('group-stop')), findsNothing);
    await dispose(tester);
    final busy = Fake(
      [ev(1, 'msg', sender: 'user', body: 'x')],
      phase: 'awaiting_approval',
      claudeState: 'approval',
    );
    await pumpGroup(tester, busy);
    await tester.tap(find.byKey(const Key('group-menu')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('group-stop')), findsOneWidget);
    await dispose(tester);
  });

  testWidgets('create flow names duplicate agents; first one leads', (
    tester,
  ) async {
    Json? created;
    final api = RymeshApi(
      'http://fixture.invalid',
      client: MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/api/groups') {
          created = jsonDecode(request.body) as Json;
          return http.Response(
            jsonEncode({'group': groupJson()}),
            201,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          '{}',
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(api.close);
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final data = Bootstrap.fromJson({
      'agents': [
        {'name': 'claude', 'label': 'Claude', 'available': true},
        {'name': 'codex', 'label': 'Codex', 'available': true},
      ],
      'sessions': [],
      'config': {'default_cwd': '/work/app'},
    });
    Group? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: RymeshTheme.light,
        home: Builder(
          builder: (c) => TextButton(
            onPressed: () async => result = await Navigator.push<Group>(
              c,
              MaterialPageRoute(
                builder: (_) => GroupCreateScreen(
                  api: api,
                  node: 'local',
                  nodeName: 'local',
                  data: data,
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-agent-claude')));
    await tester.tap(find.byKey(const Key('add-agent-codex')));
    await tester.tap(find.byKey(const Key('add-agent-codex')));
    await tester.pump();
    expect(find.byKey(const Key('draft-member-codex2')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('group-create-submit')));
    await tester.tap(find.byKey(const Key('group-create-submit')));
    await tester.pumpAndSettle();
    expect(created!['cwd'], '/work/app');
    expect(created!['title'], 'app');
    final members = (created!['members'] as List).cast<Json>();
    expect(members.map((m) => m['name']), ['claude', 'codex', 'codex2']);
    expect(members.firstWhere((m) => m['role'] == 'host')['name'], 'claude');
    expect(find.byKey(const Key('host-codex')), findsNothing);
    expect(result?.id, 'g1');
  });
}

void main2() {
  testWidgets('plan card drops the repeated title and steps label', (
    tester,
  ) async {
    final fake = Fake([
      ev(
        2,
        'plan',
        body: '标题：Login flow\n步骤：\n1. build form\n2. wire api',
        meta: {'title': 'Login flow'},
      ),
    ], phase: 'awaiting_approval');
    await pumpGroup(tester, fake);
    expect(find.text('Plan · Login flow'), findsOneWidget);
    expect(find.textContaining('标题'), findsNothing);
    expect(find.textContaining('步骤'), findsNothing);
    expect(find.textContaining('build form'), findsOneWidget);
    await dispose(tester);
  });

  test('cleanPlanBody only strips leading title and bare steps label', () {
    expect(cleanPlanBody('Title: X\nSteps:\n1. a'), '1. a');
    expect(cleanPlanBody('标题: X\n\n步骤：\n- a'), '- a');
    expect(cleanPlanBody('标题：X\n1. a\n步骤：'), '1. a\n步骤：');
    expect(cleanPlanBody('1. a\n标题：X'), '1. a\n标题：X');
  });

  testWidgets('dismissed plan: labeled, adopt only, then adopted', (
    tester,
  ) async {
    final dismissed = Fake([
      ev(2, 'plan', body: 'p'),
      ev(
        3,
        'approve',
        sender: 'user',
        meta: {'approved': false, 'plan_seq': 2, 'mode': 'dismissed'},
      ),
    ], phase: 'discuss');
    await pumpGroup(tester, dismissed);
    expect(find.text('Set aside'), findsNWidgets(2)); // badge and pill
    expect(find.byKey(const Key('plan-adopt')), findsOneWidget);
    expect(find.byKey(const Key('plan-approve')), findsNothing);
    expect(find.byKey(const Key('plan-edit')), findsNothing);
    await tester.tap(find.byKey(const Key('plan-adopt')));
    await tester.pump();
    expect(dismissed.posts['/api/groups/g1/approve'], {
      'plan_seq': 2,
      'mode': 'adopt',
    });
    await dispose(tester);
    final adopted = Fake([
      ev(2, 'plan', body: 'p'),
      ev(
        3,
        'approve',
        sender: 'user',
        meta: {'approved': false, 'plan_seq': 2, 'mode': 'dismissed'},
      ),
      ev(
        4,
        'approve',
        sender: 'user',
        meta: {'approved': true, 'plan_seq': 2, 'mode': 'adopt'},
      ),
    ], phase: 'idle');
    await pumpGroup(tester, adopted);
    expect(find.text('Set aside'), findsOneWidget); // the old pill only
    expect(find.text('Adopted'), findsNWidgets(2));
    expect(find.byKey(const Key('plan-adopt')), findsNothing);
    await dispose(tester);
    final busy = Fake([
      ev(2, 'plan', body: 'p'),
      ev(
        3,
        'approve',
        sender: 'user',
        meta: {'approved': false, 'plan_seq': 2, 'mode': 'dismissed'},
      ),
    ], phase: 'execute');
    await pumpGroup(tester, busy);
    expect(find.byKey(const Key('plan-adopt')), findsNothing);
    await dispose(tester);
  });

  testWidgets('first open lands at the bottom with a tall plan card', (
    tester,
  ) async {
    final steps = List.generate(
      40,
      (i) => '${i + 1}. step number $i',
    ).join('\n');
    final fake = Fake([
      for (var i = 1; i <= 12; i++)
        ev(i, 'msg', sender: i.isEven ? 'claude' : 'user', body: 'chatter $i'),
      ev(20, 'plan', body: '标题：T\n步骤：\n$steps', meta: {'title': 'T'}),
    ], phase: 'awaiting_approval');
    await pumpGroup(tester, fake);
    final view = tester.view.physicalSize;
    for (final k in [
      'plan-adopt',
      'plan-approve',
      'plan-edit',
      'plan-reject',
    ]) {
      final r = tester.getRect(find.byKey(Key(k)));
      expect(r.bottom <= view.height && r.top >= 0, isTrue, reason: k);
    }
    await dispose(tester);
  });
}
