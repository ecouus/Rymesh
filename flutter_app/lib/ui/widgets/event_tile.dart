import 'dart:convert';

import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../strings.dart';
import '../theme.dart';
import 'motion.dart';

class EventTile extends StatelessWidget {
  const EventTile({
    super.key,
    required this.event,
    this.loadField,
    this.loadFull,
    this.expanded = false,
    this.pending = false,
    this.footer,
    this.onRegenerate,
    this.canRegenerate = true,
    this.onReadAloud,
    this.speaking = false,
    this.replyUsage = const {},
  });
  final Widget? footer;
  final VoidCallback? onRegenerate;
  final ValueChanged<String>? onReadAloud;
  final bool canRegenerate, speaking;
  final Map<String, num> replyUsage;
  final ConversationEvent event;
  final Future<Object?> Function(int, String)? loadField;

  /// Fetches the untruncated payload of a tool event stored as a preview.
  final Future<Map<String, dynamic>> Function(int)? loadFull;
  final bool expanded, pending;

  static const toolLabels = {
    'Bash': '终端',
    'shell': '终端',
    'Read': '读取',
    'Write': '写入',
    'Edit': '编辑',
    'Glob': '查找文件',
    'Grep': '搜索',
    'WebFetch': '抓取网页',
    'WebSearch': '搜索网页',
    'Task': '子任务',
    'TodoWrite': '待办',
    'file_change': '文件变更',
    'mcp_tool_call': 'MCP',
    'NotebookEdit': '编辑笔记本',
    'MultiEdit': '批量编辑',
    'AskUserQuestion': '提问',
    'web_search': '搜索网页',
    'permissions': '额外权限',
    'request_user_input': '提问',
    'ExitPlanMode': '计划',
  };

  static String toolLabel(BuildContext context, Object? name) =>
      S.chat(context, toolLabels[name] ?? name?.toString() ?? '工具');

  static String toolSummary(Object? input) {
    if (input is Map && input['__clipped'] != true) {
      for (final key in [
        'command',
        'file_path',
        'pattern',
        'query',
        'url',
        'description',
      ]) {
        if (_pretty(input[key]).isNotEmpty) return input[key].toString();
      }
    }
    return _truncate(
      input is Map && input['__clipped'] == true
          ? _pretty(input['preview'])
          : _pretty(input),
      90,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = event.payload;
    final text = p['text']?.toString() ?? '';
    String tr(String key, [Object? arg]) => S.chat(context, key, arg);
    Widget meta(String value) => value.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              value,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurface
                    .withValues(alpha: .62),
              ),
            ),
          );
    Widget disclosure(String title, List<Widget> children, {String? summary}) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Material(
            color: Theme.of(context).colorScheme.surfaceContainer,
            borderRadius: BorderRadius.circular(12),
            clipBehavior: Clip.antiAlias,
            child: ExpansionTile(
              key: PageStorageKey(event.seq),
              initiallyExpanded: expanded,
              dense: true,
              visualDensity: const VisualDensity(vertical: -2),
              tilePadding: const EdgeInsets.symmetric(horizontal: 12),
              title: Text(
                title,
                style: const TextStyle(
                  fontSize: 13,
                  height: 18 / 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: summary == null || summary.isEmpty
                  ? null
                  : Text(
                      summary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
              childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: [
                KeyedSubtree(
                  key: const PageStorageKey('disclosure-body'),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: children,
                  ),
                ),
              ],
            ),
          ),
        );
    Widget fullOutput() {
      final fields = p['truncated_fields'];
      if (p['truncated'] != true ||
          fields is! List ||
          fields.isEmpty ||
          loadFull == null) {
        return const SizedBox.shrink();
      }
      final size = p['full_size'];
      final kb = size is num ? '${(size / 1024).ceil()} KB' : '';
      return Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          key: const Key('show-full-output'),
          onPressed: () => _showFullOutput(
            context,
            loadFull!(event.seq),
            fields.map((e) => e.toString()).toList(),
          ),
          icon: const Icon(Icons.unfold_more_rounded, size: 18),
          label: Text(tr('展开完整输出（%s）', kb)),
        ),
      );
    }

    Widget field(Object? value, {String? label}) =>
        _EventField(value: value, label: label, loadField: loadField);
    switch (event.kind) {
      case 'user':
        return Align(
          alignment: Alignment.centerRight,
          child: Container(
            margin: const EdgeInsets.only(bottom: 10, left: 48),
            padding: const EdgeInsets.fromLTRB(14, 9, 12, 7),
            decoration: BoxDecoration(
              color: RymeshTheme.userSolid(context),
              borderRadius: BorderRadius.circular(RymeshTheme.bubbleRadius),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: SelectableText(
                    text,
                    style: const TextStyle(
                      fontSize: 16,
                      height: 1.47,
                      color: Colors.white,
                    ),
                  ),
                ),
                const SizedBox(width: 5),
                const Padding(
                  padding: EdgeInsets.only(bottom: 2),
                  child: Icon(
                    Icons.done_all,
                    size: 14,
                    color: Color(0xccffffff),
                  ),
                ),
              ],
            ),
          ),
        );
      case 'assistant':
      case 'assistant_delta':
        final streaming = event.kind == 'assistant_delta';
        final answer = p['console'] == true ? tr(text) : text;
        final scheme = Theme.of(context).colorScheme;
        final actionStyle = IconButton.styleFrom(
          minimumSize: const Size(36, 34),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.compact,
          foregroundColor: scheme.onSurfaceVariant,
        );
        return Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              MarkdownBody(
                key: ValueKey(Theme.of(context).brightness),
                data: streaming ? '$text▍' : answer,
                selectable: true,
                styleSheet: MarkdownStyleSheet(
                  p: TextStyle(
                    fontSize: 16,
                    height: 1.56,
                    color: scheme.onSurface,
                  ),
                  pPadding: const EdgeInsets.only(bottom: 11),
                  blockSpacing: 8,
                  h1: TextStyle(
                    fontSize: 21,
                    height: 1.35,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                  h1Padding: const EdgeInsets.only(top: 10, bottom: 4),
                  h2: TextStyle(
                    fontSize: 18.5,
                    height: 1.38,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                  h2Padding: const EdgeInsets.only(top: 10, bottom: 4),
                  h3: TextStyle(
                    fontSize: 16.5,
                    height: 1.4,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                  h3Padding: const EdgeInsets.only(top: 8, bottom: 3),
                  strong: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                  code: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 14.5,
                    color: scheme.onSurfaceVariant,
                    backgroundColor: Colors.transparent,
                  ),
                  codeblockPadding: const EdgeInsets.all(12),
                  codeblockDecoration: BoxDecoration(
                    color: scheme.surfaceContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  listIndent: 18,
                  listBulletPadding: const EdgeInsets.only(right: 6),
                  listBullet: TextStyle(
                    fontSize: 16,
                    height: 1.56,
                    color: scheme.onSurface,
                  ),
                  tableHead: TextStyle(
                    fontSize: 14.5,
                    height: 1.42,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                  tableBody: TextStyle(
                    fontSize: 14.5,
                    height: 1.45,
                    color: scheme.onSurface,
                  ),
                  tableCellsPadding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  tableBorder: TableBorder(
                    top: BorderSide(
                      color: scheme.outlineVariant.withValues(alpha: 0.55),
                      width: 0.7,
                    ),
                    bottom: BorderSide(
                      color: scheme.outlineVariant.withValues(alpha: 0.55),
                      width: 0.7,
                    ),
                    horizontalInside: BorderSide(
                      color: scheme.outlineVariant.withValues(alpha: 0.45),
                      width: 0.7,
                    ),
                  ),
                  blockquotePadding: const EdgeInsets.fromLTRB(12, 2, 4, 2),
                  blockquoteDecoration: BoxDecoration(
                    border: Border(
                      left: BorderSide(
                        color: scheme.outlineVariant,
                        width: 3,
                      ),
                    ),
                  ),
                  horizontalRuleDecoration: BoxDecoration(
                    border: Border(
                      top: BorderSide(
                        color: scheme.outlineVariant.withValues(alpha: 0.55),
                        width: 0.7,
                      ),
                    ),
                  ),
                ),
              ),
              if (!streaming) ...[
                const SizedBox(height: 2),
                Row(
                  children: [
                    AnimatedCopyButton(
                      text: answer,
                      tooltip: tr('复制'),
                      size: 18,
                      style: actionStyle,
                    ),
                    if (onRegenerate != null)
                      IconButton(
                        key: const Key('regenerate-reply'),
                        tooltip: tr('重新回答'),
                        iconSize: 18,
                        style: actionStyle,
                        onPressed: canRegenerate ? onRegenerate : null,
                        icon: const Icon(Icons.refresh_rounded),
                      ),
                    if (onReadAloud != null && answer.trim().isNotEmpty)
                      IconButton(
                        key: const Key('read-aloud'),
                        tooltip: tr(speaking ? '停止朗读' : '朗读'),
                        iconSize: 18,
                        style: actionStyle,
                        onPressed: () => onReadAloud!(answer),
                        icon: Icon(
                          speaking
                              ? Icons.stop_rounded
                              : Icons.volume_up_outlined,
                        ),
                      ),
                    if (footer != null) Expanded(child: footer!),
                  ],
                ),
                if (replyUsage.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  _ReplyUsageLine(usage: replyUsage),
                ],
              ],
            ],
          ),
        );
      case 'thinking':
        return disclosure(tr('已思考'), [field(p['text'])]);
      case 'tool':
        final status = switch (p['status']) {
          'in_progress' || 'running' => S.of(context, 'running'),
          'failed' || 'error' => tr('失败'),
          'completed' => tr('完成'),
          _ => '',
        };
        final name = toolLabel(context, p['name']);
        return disclosure(status.isEmpty ? name : '$name · $status', [
          field(p['input'], label: tr('输入')),
          if (_pretty(p['output']).isNotEmpty)
            field(p['output'], label: tr('输出')),
          if (p['exit_code'] != null && p['exit_code'] != 0)
            meta('exit ${p['exit_code']}'),
          fullOutput(),
        ], summary: toolSummary(p['input']));
      case 'tool_result':
        return disclosure(tr('工具结果'), [
          field(p['output']),
          fullOutput(),
        ], summary: _summarize(context, p['output'], 70));
      case 'usage':
        final usage = p['usage'] as Map? ?? const {};
        return meta(
          [
            if (_nonzero(usage['input_tokens']))
              tr('输入 %d', usage['input_tokens']),
            if (_nonzero(usage['output_tokens']))
              tr('输出 %d', usage['output_tokens']),
            if (_nonzero(usage['cached_input_tokens']))
              tr('缓存 %d', usage['cached_input_tokens']),
          ].join(' · '),
        );
      case 'result':
        final duration = p['duration_ms'];
        final cost = p['cost_usd'];
        return meta(
          [
            if (duration is num && duration != 0)
              '${(duration / 1000).toStringAsFixed(1)}s',
            if (cost != null)
              '\$${(num.tryParse(cost.toString()) ?? 0).toStringAsFixed(4)}',
            if (_nonzero(p['num_turns'])) tr('%d 轮', p['num_turns']),
          ].join(' · '),
        );
      case 'status':
        if (p['status'] == 'completed') return const SizedBox.shrink();
        final reason = p['reason']?.toString() ?? '';
        return meta(
          [
            tr('任务结束'),
            S.status(context, p['status']?.toString() ?? ''),
            if (reason.isNotEmpty && reason != 'exited')
              tr(
                const {
                      'cancelled': '用户取消',
                      'signaled': 'Agent 进程异常退出',
                      'lost': '进程丢失',
                    }[reason] ??
                    reason,
              ),
          ].where((part) => part.isNotEmpty).join(' · '),
        );
      case 'notice':
        return meta(text.startsWith('任务结束：') ? '' : tr(text));
      case 'stderr':
        if (text.startsWith('✓ [headless] ')) return meta(text);
        return disclosure(tr('Agent 标准错误'), [field(text)]);
      case 'permission_denied':
        return meta(
          [
            tr('权限被拒绝：%s', p['tool_name'] ?? ''),
            if (p['message'] != null && p['message'] != '')
              tr(p['message'].toString()),
          ].join(' · '),
        );
      case 'error':
        return Card(
          color: Theme.of(context).colorScheme.errorContainer,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: SelectableText(
              tr(text.isEmpty ? '错误' : text),
              style: TextStyle(
                color: Theme.of(context).colorScheme.onErrorContainer,
              ),
            ),
          ),
        );
      case 'permission':
        final resolution = p['resolution'] as Map?;
        final rawInput = p['input'];
        final cmd = rawInput is Map
            ? (rawInput['command'] ?? rawInput['cmd'])
            : null;
        return disclosure(
          [
            tr('权限请求'),
            if (p['tool_name'] != null) toolLabel(context, p['tool_name']),
            tr(pending ? '等待审批' : '已处理'),
          ].join(' · '),
          [
            if (p['description'] != null &&
                p['description'].toString().isNotEmpty)
              field(S.tr(context, p['description'].toString())),
            if (cmd != null && cmd.toString().isNotEmpty)
              field(cmd.toString())
            else if (p['kind'] != 'question' && rawInput != null)
              field(rawInput),
            if (resolution?['decision'] != null)
              field(S.tr(context, resolution!['decision'].toString())),
          ],
        );
      case 'plan':
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr('计划')),
                MarkdownBody(data: text, selectable: true),
              ],
            ),
          ),
        );
      case 'raw':
      case 'permission_result':
        return const SizedBox.shrink();
      default:
        return meta(_truncate(_pretty(p), 200));
    }
  }
}

class _ReplyUsageLine extends StatelessWidget {
  const _ReplyUsageLine({required this.usage});

  final Map<String, num> usage;

  String _compact(num value) {
    final (scale, suffix) = value >= 1000000
        ? (1000000, 'M')
        : value >= 1000
        ? (1000, 'K')
        : (1, '');
    if (scale == 1) return value.round().toString();
    return (value / scale)
            .toStringAsFixed(1)
            .replaceFirst(RegExp(r'\.0$'), '') +
        suffix;
  }

  @override
  Widget build(BuildContext context) {
    final contextTokens = usage['context_tokens'];
    final input = usage['input_tokens'];
    final output = usage['output_tokens'];
    final cached = usage['cached_input_tokens'];
    final speed = usage['tokens_per_second'];
    final values = [
      if (speed != null && speed > 0) '≈${speed.toStringAsFixed(1)} tok/s',
      if (contextTokens != null)
        S.chat(context, '上下文 %s', _compact(contextTokens))
      else if (input != null)
        S.chat(context, '输入 %s', _compact(input)),
      if (cached != null) S.chat(context, '已缓存 %s', _compact(cached)),
      if (output != null && output > 0)
        S.chat(context, '输出 %s', _compact(output)),
    ];
    if (values.isEmpty) return const SizedBox.shrink();
    return DefaultTextStyle(
      style: TextStyle(
        fontSize: 12,
        height: 1.25,
        color: Theme.of(context).colorScheme.onSurfaceVariant
            .withValues(alpha: 0.76),
      ),
      child: SingleChildScrollView(
        key: const Key('reply-usage'),
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (var i = 0; i < values.length; i++) ...[
              if (i != 0) const SizedBox(width: 10),
              Text(values[i]),
            ],
          ],
        ),
      ),
    );
  }
}

/// Shows the untruncated tool output in a scrollable, selectable dialog. The
/// text is split into lines inside a ListView so a 700 KB output is built
/// lazily instead of as one giant Text widget.
Future<void> _showFullOutput(
  BuildContext context,
  Future<Map<String, dynamic>> future,
  List<String> fields,
) {
  future.ignore(); // the dialog reports the failure; never leave it unhandled
  return showDialog<void>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(S.chat(dialog, '完整输出')),
      content: SizedBox(
        width: double.maxFinite,
        height: MediaQuery.of(dialog).size.height * .6,
        child: FutureBuilder<Map<String, dynamic>>(
          future: future,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Text(S.chat(context, '完整输出已不可用（原始记录被删除或无法定位）'));
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final lines = <String>[];
            for (final f in fields) {
              final text = _pretty(snapshot.data![f]);
              if (fields.length > 1) lines.add('[$f]');
              lines.addAll(text.split('\n'));
            }
            return SelectionArea(
              child: ListView.builder(
                itemCount: lines.length,
                itemBuilder: (_, i) => Text(
                  lines[i],
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialog).pop(),
          child: Text(S.chat(dialog, '关闭')),
        ),
      ],
    ),
  );
}

bool _nonzero(Object? value) => value is num && value != 0;

String _pretty(Object? value) {
  if (value == null) return '';
  if (value is String) {
    final trimmed = value.trim();
    if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) return value;
    try {
      value = jsonDecode(trimmed);
    } on FormatException {
      return value.toString();
    }
  }
  return const JsonEncoder.withIndent('  ').convert(value);
}

String _truncate(String text, int limit) {
  final line = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  return line.length > limit ? '${line.substring(0, limit - 1)}…' : line;
}

String _summarize(BuildContext context, Object? value, int limit) {
  if (value is List) {
    final first = value.isEmpty ? '' : _summarize(context, value.first, limit);
    return _truncate(S.chat(context, '[%d 项] ', value.length) + first, limit);
  }
  if (value is Map) {
    if (value['__clipped'] == true) {
      return _truncate(_pretty(value['preview']), limit);
    }
    final parts = value.entries
        .where((e) => e.value is String || e.value is num || e.value is bool)
        .take(3)
        .map((e) => '${e.key}=${_truncate(e.value.toString(), 40)}')
        .toList();
    return _truncate(
      parts.isEmpty
          ? '{${S.chat(context, '%d 个字段', value.length)}}'
          : '{ ${parts.join(', ')} }',
      limit,
    );
  }
  return _truncate(value?.toString() ?? '', limit);
}

class _EventField extends StatefulWidget {
  const _EventField({required this.value, this.label, this.loadField});
  final Object? value;
  final String? label;
  final Future<Object?> Function(int, String)? loadField;

  @override
  State<_EventField> createState() => _EventFieldState();
}

class _EventFieldState extends State<_EventField> {
  Future<Object?>? full;

  void load() {
    final value = widget.value;
    full =
        value is Map &&
            value['__clipped'] == true &&
            value['seq'] is int &&
            value['field'] is String
        ? widget.loadField?.call(value['seq'] as int, value['field'] as String)
        : null;
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void didUpdateWidget(_EventField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) load();
  }

  @override
  Widget build(BuildContext context) {
    final value = widget.value;
    final preview = value is Map && value['__clipped'] == true
        ? '${value['preview']}\n…'
        : _pretty(value);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.label case final label?)
          Text(label, style: Theme.of(context).textTheme.labelSmall),
        FutureBuilder<Object?>(
          future: full,
          builder: (context, snapshot) => SelectableText(
            snapshot.hasError
                ? preview + S.chat(context, '（完整内容加载失败：%s）', snapshot.error)
                : snapshot.hasData
                ? _pretty(snapshot.data)
                : preview,
          ),
        ),
      ],
    );
  }
}
