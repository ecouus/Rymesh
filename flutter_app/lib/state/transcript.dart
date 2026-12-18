import '../api/models.dart';

class TranscriptTurn {
  TranscriptTurn(this.user, List<ConversationEvent> events) {
    final lastAssistant = events.lastIndexWhere(
      (e) => e.kind == 'assistant' || e.kind == 'assistant_delta',
    );
    for (var i = 0; i < events.length; i++) {
      final event = events[i];
      if (lastAssistant >= 0 && i >= lastAssistant) {
        answer.add(event);
      } else if (const {'permission', 'error', 'plan'}.contains(event.kind)) {
        attention.add(event);
      } else {
        steps.add(event);
      }
    }
  }

  final ConversationEvent? user;
  final attention = <ConversationEvent>[];
  final steps = <ConversationEvent>[];
  final answer = <ConversationEvent>[];

  static List<TranscriptTurn> fromEvents(Iterable<ConversationEvent> events) {
    final visible = <ConversationEvent>[];
    final tools = <(String, Object), int>{};
    final deltas = <String, int>{};
    final permissions = <Object, int>{};
    final resolutions = <Object, Json>{};
    for (final event in events) {
      final payload = event.payload;
      switch (event.kind) {
        case 'raw':
          continue;
        case 'assistant_delta':
          final idx = deltas[event.taskId];
          if (idx != null) {
            visible[idx] = event;
          } else {
            deltas[event.taskId] = visible.length;
            visible.add(event);
          }
          continue;
        case 'assistant':
          final idx = deltas.remove(event.taskId);
          if (idx != null) {
            visible[idx] = event;
            continue;
          }
        case 'notice':
          if (payload['text'].toString().startsWith('任务结束：')) continue;
        case 'usage':
          final usage = payload['usage'];
          if (usage is! Map ||
              ![
                'input_tokens',
                'output_tokens',
                'cached_input_tokens',
              ].any((key) => usage[key] is num && usage[key] != 0)) {
            continue;
          }
        case 'result':
          if (![
                'duration_ms',
                'num_turns',
              ].any((key) => payload[key] is num && payload[key] != 0) &&
              payload['cost_usd'] == null) {
            continue;
          }
        case 'tool':
        case 'tool_result':
          final Object? id = payload['id'];
          if (id == null || id == '') break;
          final key = (event.taskId, id);
          final index = tools[key];
          if (index != null) {
            final old = visible[index];
            visible[index] = ConversationEvent(old.seq, old.taskId, old.kind, {
              ...old.payload,
              if (event.kind == 'tool') ...payload,
              if (event.kind == 'tool_result') ...{
                'output': payload['output'],
                'status': payload['is_error'] == true ? 'failed' : 'completed',
              },
            }, old.ts);
            continue;
          }
          if (event.kind == 'tool') tools[key] = visible.length;
        case 'permission':
          final Object? id = payload['permission_id'];
          if (id == null || id == '') break;
          if (permissions.containsKey(id)) continue;
          permissions[id] = visible.length;
        case 'permission_result':
          final Object? id = payload['permission_id'];
          if (id != null) resolutions[id] = payload;
          continue;
      }
      visible.add(event);
    }
    for (final entry in resolutions.entries) {
      final index = permissions[entry.key];
      if (index == null) continue;
      final old = visible[index];
      visible[index] = ConversationEvent(old.seq, old.taskId, old.kind, {
        ...old.payload,
        'resolution': entry.value,
      }, old.ts);
    }
    final turns = <TranscriptTurn>[];
    ConversationEvent? user;
    var body = <ConversationEvent>[];
    for (final event in visible) {
      if (event.kind == 'user') {
        if (user != null || body.isNotEmpty) {
          turns.add(TranscriptTurn(user, body));
        }
        user = event;
        body = [];
      } else {
        body.add(event);
      }
    }
    if (user != null || body.isNotEmpty) turns.add(TranscriptTurn(user, body));
    return turns;
  }
}
