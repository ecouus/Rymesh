import 'package:material_ui/material_ui.dart';

import '../../api/client.dart';
import '../../api/models.dart';
import '../strings.dart';
import '../theme.dart';
import '../widgets/group_widgets.dart' show fmt;
import 'group_create_screen.dart' show nextMemberName;

/// Limits shown as steppers: key, label key, min, max.
const groupLimitFields = <(String, String, int, int)>[
  ('max_hops', 'grpLimitMaxHops', 1, 20),
  ('max_replies', 'grpLimitMaxReplies', 1, 20),
  ('max_continue', 'grpLimitMaxContinue', 0, 20),
  ('max_parallel', 'grpLimitMaxParallel', 1, 8),
  ('max_depth', 'grpLimitMaxDepth', 1, 3),
  ('max_rework', 'grpLimitMaxRework', 0, 20),
  ('block_retry', 'grpLimitBlockRetry', 0, 20),
];

class _MemberDraft {
  _MemberDraft(
    this.name,
    this.agent,
    this.model,
    this.effort, {
    this.isNew = false,
  }) : origModel = model,
       origEffort = effort;
  final String name, agent;
  final bool isNew;
  String model, effort;
  final String origModel, origEffort;
  bool get changed => model != origModel || effort != origEffort;
}

/// Settings of one group: per-member model and effort, lead, members, limits
/// and the execution permission profile. Saved with one PATCH; pops the
/// updated [Group].
class GroupSettingsScreen extends StatefulWidget {
  const GroupSettingsScreen({
    super.key,
    required this.api,
    required this.group,
    required this.node,
    this.data,
  });
  final RymeshApi api;
  final Group group;
  final String node;
  final Bootstrap? data;

  @override
  State<GroupSettingsScreen> createState() => _GroupSettingsScreenState();
}

class _GroupSettingsScreenState extends State<GroupSettingsScreen> {
  late final TextEditingController _title = TextEditingController(
    text: widget.group.title,
  );
  late final List<_MemberDraft> _members = [
    for (final m in widget.group.members)
      _MemberDraft(m.name, m.agent, m.model, m.effort),
  ];
  final _removed = <String>{};
  late String _host = widget.group.host;
  late final Map<String, int> _limits = {
    'max_hops': widget.group.settings.maxHops,
    'max_replies': widget.group.settings.maxReplies,
    'max_continue': widget.group.settings.maxContinue,
    'max_parallel': widget.group.settings.maxParallel,
    'max_depth': widget.group.settings.maxDepth,
    'max_rework': widget.group.settings.maxRework,
    'block_retry': widget.group.settings.blockRetry,
  };
  late String _profile = widget.group.settings.profile;
  Bootstrap? _data;
  final _models = <String, List<Json>>{};
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _data = widget.data;
    if (_data == null) {
      widget.api
          .bootstrap(node: widget.node)
          .then((b) {
            if (mounted) setState(() => _data = b);
          })
          .catchError((_) {});
    }
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  /// Host changes are refused by the server while work is being executed.
  bool get _hostLocked =>
      widget.group.phase == 'execute' || widget.group.phase == 'review';

  List<_MemberDraft> get _live =>
      _members.where((m) => !_removed.contains(m.name)).toList();

  /// The permission profiles the live members' agents know (one per id).
  List<Json> _profileOptions() {
    final seen = <String>{};
    final out = <Json>[];
    for (final m in _live) {
      for (final o in ((_data?.profiles[m.agent] as List?) ?? const [])) {
        if (o is! Map) continue;
        final id = o['id']?.toString() ?? '';
        if (id.isNotEmpty && seen.add(id)) out.add(Json.from(o));
      }
    }
    return out;
  }

  Future<List<Json>?> _modelList(String agent) async {
    final cached = _models[agent];
    if (cached != null) return cached;
    try {
      final list = await widget.api.models(agent, node: widget.node);
      _models[agent] = list;
      return list;
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(fmt(context, 'grpModelsFailed', error))),
        );
      }
      return null;
    }
  }

  Future<void> _pickModel(_MemberDraft m) async {
    final list = await _modelList(m.agent);
    if (list == null || !mounted) return;
    final ids = list
        .map((e) => (e['id'] ?? '').toString())
        .where((s) => s.isNotEmpty)
        .toList();
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text(S.of(c, 'grpModel')),
        children: [
          SimpleDialogOption(
            key: const Key('model-option-default'),
            onPressed: () => Navigator.pop(c, ''),
            child: Text(S.of(c, 'grpDefault')),
          ),
          for (final id in ids)
            SimpleDialogOption(
              key: Key('model-option-$id'),
              onPressed: () => Navigator.pop(c, id),
              child: Text(id),
            ),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    setState(() {
      m.model = choice;
      // An effort the new model does not offer is dropped.
      if (m.effort.isNotEmpty && !_effortsFor(m, list).contains(m.effort)) {
        m.effort = '';
      }
    });
  }

  List<String> _effortsFor(_MemberDraft m, List<Json> list) {
    Json? entry;
    if (m.model.isNotEmpty) {
      entry = list.where((e) => e['id'] == m.model).firstOrNull;
    } else {
      entry =
          list.where((e) => e['default'] == true).firstOrNull ??
          list.firstOrNull;
    }
    return ((entry?['efforts'] as List?) ?? const [])
        .map((e) => e.toString())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  Future<void> _pickEffort(_MemberDraft m) async {
    final list = await _modelList(m.agent);
    if (list == null || !mounted) return;
    var efforts = _effortsFor(m, list);
    if (efforts.isEmpty) {
      // The CLI reported no levels for this model: offer the union.
      efforts = {
        for (final e in list)
          for (final x in (e['efforts'] as List? ?? const [])) x.toString(),
      }.toList();
    }
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text(S.of(c, 'grpEffort')),
        children: [
          SimpleDialogOption(
            key: const Key('effort-option-default'),
            onPressed: () => Navigator.pop(c, ''),
            child: Text(S.of(c, 'grpDefault')),
          ),
          for (final e in efforts)
            SimpleDialogOption(
              key: Key('effort-option-$e'),
              onPressed: () => Navigator.pop(c, e),
              child: Text(e),
            ),
        ],
      ),
    );
    if (choice != null && mounted) setState(() => m.effort = choice);
  }

  Future<void> _pickProfile() async {
    final options = _profileOptions();
    if (options.isEmpty) return;
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text(S.of(c, 'grpProfile')),
        children: [
          for (final o in options)
            SimpleDialogOption(
              key: Key('profile-option-${o['id']}'),
              onPressed: () => Navigator.pop(c, o['id'].toString()),
              child: Builder(
                builder: (_) {
                  final raw = o['label']?.toString() ?? '';
                  return Text(raw.isNotEmpty ? S.tr(c, raw) : '${o['id']}');
                },
              ),
            ),
        ],
      ),
    );
    if (choice != null && mounted) setState(() => _profile = choice);
  }

  String _profileLabel() {
    if (_profile.isEmpty) return S.of(context, 'grpDefault');
    for (final o in _profileOptions()) {
      if (o['id'] == _profile) {
        final raw = o['label']?.toString() ?? '';
        return raw.isNotEmpty ? S.tr(context, raw) : _profile;
      }
    }
    return _profile;
  }

  void _addMember(String agent) {
    setState(() {
      final taken = _members.map((m) => m.name).toSet();
      _members.add(
        _MemberDraft(nextMemberName(agent, taken), agent, '', '', isNew: true),
      );
    });
  }

  void _removeMember(_MemberDraft m) {
    setState(() {
      if (m.isNew) {
        _members.remove(m);
      } else {
        _removed.add(m.name);
      }
    });
  }

  /// The PATCH body: only what differs from the group as it was opened.
  Json buildPatch() {
    final g = widget.group;
    final patch = <String, dynamic>{};
    final title = _title.text.trim();
    if (title.isNotEmpty && title != g.title) patch['title'] = title;
    if (_host != g.host && !_removed.contains(_host)) patch['host'] = _host;
    final ms = <String, dynamic>{
      for (final m in _members)
        if (!m.isNew && !_removed.contains(m.name) && m.changed)
          m.name: {'model': m.model, 'effort': m.effort},
    };
    if (ms.isNotEmpty) patch['member_settings'] = ms;
    final add = [
      for (final m in _members)
        if (m.isNew)
          {
            'name': m.name,
            'agent': m.agent,
            if (m.model.isNotEmpty) 'model': m.model,
            if (m.effort.isNotEmpty) 'effort': m.effort,
          },
    ];
    if (add.isNotEmpty) patch['add_members'] = add;
    if (_removed.isNotEmpty) patch['remove_members'] = _removed.toList();
    final cur = {
      'max_hops': g.settings.maxHops,
      'max_replies': g.settings.maxReplies,
      'max_continue': g.settings.maxContinue,
      'max_parallel': g.settings.maxParallel,
      'max_depth': g.settings.maxDepth,
      'max_rework': g.settings.maxRework,
      'block_retry': g.settings.blockRetry,
    };
    final settings = <String, dynamic>{
      for (final e in _limits.entries)
        if (e.value != cur[e.key]) e.key: e.value,
      if (_profile != g.settings.profile && _profile.isNotEmpty)
        'profile': _profile,
    };
    if (settings.isNotEmpty) patch['settings'] = settings;
    return patch;
  }

  Future<void> _save() async {
    final patch = buildPatch();
    if (patch.isEmpty) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final group = await widget.api.patchGroup(
        widget.group.id,
        patch,
        node: widget.node,
      );
      if (mounted) Navigator.pop(context, group);
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '$error';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final agents = (_data?.agents ?? const <Agent>[])
        .where((a) => a.available)
        .toList();
    return Scaffold(
      appBar: AppBar(
        title: Text(S.of(context, 'grpSettings')),
        actions: [
          TextButton(
            key: const Key('settings-save'),
            onPressed: _saving ? null : _save,
            child: Text(S.of(context, 'grpSave')),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            key: const Key('settings-title-field'),
            controller: _title,
            decoration: InputDecoration(labelText: S.of(context, 'grpTitle')),
          ),
          const SizedBox(height: 16),
          Text(
            S.of(context, 'grpMembers'),
            style: Theme.of(context).textTheme.titleSmall,
          ),
          if (_hostLocked)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                S.of(context, 'grpHostLocked'),
                style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
              ),
            ),
          const SizedBox(height: 8),
          for (final m in _live) _memberCard(context, m),
          Text(
            S.of(context, 'grpAddAgent'),
            style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final a in agents)
                ActionChip(
                  key: Key('add-agent-${a.name}'),
                  avatar: const Icon(Icons.add, size: 16),
                  label: Text(a.label),
                  onPressed: () => _addMember(a.name),
                ),
            ],
          ),
          const SizedBox(height: 20),
          Text(
            S.of(context, 'grpLimits'),
            style: Theme.of(context).textTheme.titleSmall,
          ),
          for (final f in groupLimitFields) _stepper(context, f),
          ListTile(
            key: const Key('settings-profile'),
            contentPadding: EdgeInsets.zero,
            title: Text(S.of(context, 'grpProfile')),
            subtitle: Text(_profileLabel()),
            trailing: const Icon(Icons.chevron_right),
            onTap: _pickProfile,
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!, style: TextStyle(color: colors.error)),
            ),
        ],
      ),
    );
  }

  Widget _memberCard(BuildContext context, _MemberDraft m) {
    final colors = Theme.of(context).colorScheme;
    final isHost = m.name == _host;
    return Card(
      key: Key('member-card-${m.name}'),
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Column(
          children: [
            Row(
              children: [
                RymeshTheme.agentGlyph(context, m.agent, size: 30),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '@${m.name}${m.isNew ? '  (${S.of(context, 'grpNewMember')})' : ''}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                if (m.isNew)
                  const SizedBox.shrink()
                else
                  TextButton(
                    key: Key('host-${m.name}'),
                    onPressed: isHost || _hostLocked
                        ? null
                        : () => setState(() => _host = m.name),
                    child: Text(
                      isHost
                          ? S.of(context, 'grpIsHost')
                          : S.of(context, 'grpSetHost'),
                    ),
                  ),
                IconButton(
                  key: Key('remove-${m.name}'),
                  tooltip: isHost ? S.of(context, 'grpCantRemoveHost') : null,
                  icon: const Icon(Icons.close),
                  onPressed: isHost || _live.length <= 1
                      ? null
                      : () => _removeMember(m),
                ),
              ],
            ),
            ListTile(
              key: Key('member-model-${m.name}'),
              dense: true,
              contentPadding: const EdgeInsets.only(right: 8),
              title: Text(S.of(context, 'grpModel')),
              trailing: Text(
                m.model.isEmpty ? S.of(context, 'grpDefault') : m.model,
              ),
              onTap: () => _pickModel(m),
            ),
            ListTile(
              key: Key('member-effort-${m.name}'),
              dense: true,
              contentPadding: const EdgeInsets.only(right: 8),
              title: Text(S.of(context, 'grpEffort')),
              trailing: Text(
                m.effort.isEmpty ? S.of(context, 'grpDefault') : m.effort,
              ),
              onTap: () => _pickEffort(m),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stepper(BuildContext context, (String, String, int, int) f) {
    final (key, label, lo, hi) = f;
    final v = _limits[key] ?? lo;
    return Row(
      children: [
        Expanded(child: Text(S.of(context, label))),
        IconButton(
          key: Key('limit-$key-dec'),
          icon: const Icon(Icons.remove_circle_outline),
          onPressed: v > lo ? () => setState(() => _limits[key] = v - 1) : null,
        ),
        SizedBox(
          width: 28,
          child: Text(
            '$v',
            key: Key('limit-$key-value'),
            textAlign: TextAlign.center,
          ),
        ),
        IconButton(
          key: Key('limit-$key-inc'),
          icon: const Icon(Icons.add_circle_outline),
          onPressed: v < hi ? () => setState(() => _limits[key] = v + 1) : null,
        ),
      ],
    );
  }
}
