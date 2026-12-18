import 'package:flutter_test/flutter_test.dart';
import 'package:rymesh_app/api/models.dart';

void main() {
  test('node selection preserves listed devices and handles missing or empty lists', () {
    const offline = Node('offline', 'Offline', false, {});
    const online = Node('online', 'Online', true, {});
    expect(const NodeList([], true, 'local').resolve('local'), isNull);
    expect(
      const NodeList([offline, online], true, 'local').resolve('local'),
      'online',
    );
    expect(
      const NodeList([offline, online], true, 'local').resolve('offline'),
      'offline',
    );
    expect(
      const NodeList([offline], true, 'local').resolve('removed'),
      'offline',
    );
    expect(
      const NodeList([online], false, 'local').resolve('removed'),
      'local',
    );
  });

  test('default profile uses the first safe mode for the session agent', () {
    final boot = Bootstrap.fromJson({
      'profiles': {
        'codex': [
          {'id': 'danger', 'dangerous': true},
          {'id': 'safe'},
          {'id': 'other'},
        ],
      },
    });
    expect(boot.defaultProfile('codex'), 'safe');
    expect(boot.defaultProfile('claude'), 'manual');
    expect(boot.defaultProfile('hermes'), 'default');
  });

  test('parses Go-shaped model fixtures', () {
    final agent = Agent.fromJson({
      'name': 'claude',
      'label': 'Claude Code',
      'available': true,
    });
    final device = Device.fromJson({
      'id': 'local',
      'name': 'This device',
      'online': true,
    });
    final session = Session.fromJson({
      'id': 's1',
      'agent': 'claude',
      'cwd': '/work',
      'title': 'Fix',
      'updated_at': '2026-12-17T00:00:00Z',
      'source': 'native',
      'read_only': '',
    });
    final task = Task.fromJson({
      'id': 't1',
      'session_id': 's1',
      'status': 'running',
      'queue_ahead': 0,
      'started_at': '2026-12-17T00:00:00Z',
    });
    final event = ConversationEvent.fromJson({
      'seq': 9,
      'task_id': 't1',
      'kind': 'assistant',
      'payload': {'text': 'hello', 'extra': true},
      'ts': '2026-12-17T00:00:00Z',
    });
    final boot = Bootstrap.fromJson({
      'agents': [agent.raw],
      'sessions': [session.raw],
      'csrf': 'x',
      'config': {'default_cwd': '/work'},
    });
    expect(agent.name, 'claude');
    expect(device.id, 'local');
    expect(session.cwd, '/work');
    expect(task.status, 'running');
    expect(event.payload['extra'], true);
    expect(boot.agents.single.name, 'claude');
  });
}
