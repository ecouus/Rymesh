import '../api/models.dart';

class TranscriptTurn {
  TranscriptTurn(this.user, List<ConversationEvent> events) {
    final lastAssistant = events.lastIndexWhere(
      (e) => e.kind == 'assistant' || e.kind == 'assistant_delta',
    );
    final finalReply = lastAssistant < 0 ? null : events[lastAssistant];
    for (var i = 0; i < events.length; i++) {
      final event = events[i];
      if (finalReply?.kind == 'assistant' &&
          finalReply!.payload['console'] != true &&
          event.taskId == finalReply.taskId &&
          (event.kind == 'usage' || event.kind == 'result')) {
        _collectUsage(event.payload['usage']);
        if (event.kind == 'usage') continue;
      }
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
  final replyUsage = <String, num>{};

  void _collectUsage(Object? usage) {
    if (usage is! Map) return;
    for (final key in const [
      'input_tokens',
      'output_tokens',
      'context_tokens',
      'tokens_per_second',
    ]) {
      final value = usage[key];
      if (value is num && value.isFinite && value >= 0) replyUsage[key] = value;
    }
    final cached =
        usage['cached_input_tokens'] ?? usage['cache_read_input_tokens'];
    if (cached is num && cached.isFinite && cached >= 0) {
      replyUsage['cached_input_tokens'] = cached;
    }
    // Anthropic reports uncached input separately from cache reads and writes.
    if (usage.containsKey('cache_read_input_tokens') ||
        usage.containsKey('cache_creation_input_tokens')) {
      final input = usage['input_tokens'];
      final written = usage['cache_creation_input_tokens'];
      if (input is num) {
        replyUsage['input_tokens'] =
            input +
            (cached is num ? cached : 0) +
            (written is num ? written : 0);
      }
    }
  }

  static bool _hasUsage(Object? usage) =>
      usage is Map &&
      const [
        'input_tokens',
        'output_tokens',
        'cached_input_tokens',
        'cache_read_input_tokens',
        'cache_creation_input_tokens',
        'context_tokens',
        'tokens_per_second',
      ].any((key) => usage[key] is num);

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
        case 'status':
          if (payload['status'] == 'completed') continue;
        case 'notice':
          if (payload['text'].toString().startsWith('任务结束：')) continue;
        case 'usage':
          if (!_hasUsage(payload['usage'])) continue;
        case 'result':
          if (![
                'duration_ms',
                'num_turns',
              ].any((key) => payload[key] is num && payload[key] != 0) &&
              payload['cost_usd'] == null &&
              !_hasUsage(payload['usage'])) {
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
