import 'package:material_ui/material_ui.dart';

import '../../api/client.dart';
import '../../api/models.dart';
import '../strings.dart';
import '../theme.dart';
import 'chat_screen.dart';

/// Names a new member of [agent]: `codex`, then `codex2`, `codex3`...
String nextMemberName(String agent, Iterable<String> taken) {
  final base = agent.toLowerCase().replaceAll(RegExp(r'[^a-z0-9-]'), '-');
  if (!taken.contains(base)) return base;
  for (var n = 2;; n++) {
    if (!taken.contains('$base$n')) return '$base$n';
  }
}

class _Draft {
  _Draft(this.name, this.agent);
  final String name, agent;
}

/// Create-group flow: server (current device), directory, members, lead.
class GroupCreateScreen extends StatefulWidget {
  const GroupCreateScreen({
    super.key,
    required this.api,
    required this.node,
    required this.nodeName,
    required this.data,
  });
  final RymeshApi api;
  final String node, nodeName;
  final Bootstrap data;

  @override
  State<GroupCreateScreen> createState() => _GroupCreateScreenState();
}

class _GroupCreateScreenState extends State<GroupCreateScreen> {
  final _title = TextEditingController();
  final _members = <_Draft>[];
  late String _cwd = (widget.data.config['default_cwd']?.toString().trim() ?? '')
          .isNotEmpty
      ? widget.data.config['default_cwd'].toString().trim()
      : '~';
  String _host = '';
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  void _add(String agent) {
    setState(() {
      final name = nextMemberName(agent, _members.map((m) => m.name));
      _members.add(_Draft(name, agent));
      if (_host.isEmpty) _host = name;
    });
  }

  void _remove(_Draft m) {
    setState(() {
      _members.remove(m);
      if (_host == m.name) _host = _members.firstOrNull?.name ?? '';
    });
  }

  Future<void> _pickDir() async {
    final value = await pickDirectory(
      context,
      api: widget.api,
      node: widget.node,
      initialPath: _cwd,
    );
    if (value != null && value.isNotEmpty && mounted) {
      setState(() => _cwd = value);
    }
  }

  String get _folderName {
    final parts = _cwd.split('/').where((p) => p.isNotEmpty);
    return parts.isEmpty ? _cwd : parts.last;
  }

  Future<void> _create() async {
    if (_members.isEmpty) {
      setState(() => _error = S.of(context, 'grpNeedMembers'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final group = await widget.api.createGroup(
        title: _title.text.trim().isEmpty ? _folderName : _title.text.trim(),
        cwd: _cwd,
        members: [
          for (final m in _members)
            {
              'name': m.name,
              'agent': m.agent,
              'role': m.name == _host ? 'host' : 'member',
            },
        ],
        node: widget.node,
      );
      if (mounted) Navigator.pop(context, group);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '$error';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final agents = widget.data.agents.where((a) => a.available).toList();
    return Scaffold(
      appBar: AppBar(title: Text(S.of(context, 'grpNew'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.dns_outlined),
            title: Text(S.of(context, 'grpServer')),
            subtitle: Text(
              widget.node == 'local' ? S.of(context, 'thisConsole') : widget.nodeName,
            ),
          ),
          TextField(
            key: const Key('group-title-field'),
            controller: _title,
            decoration: InputDecoration(
              labelText: S.of(context, 'grpTitle'),
              hintText: S.of(context, 'grpTitleHint'),
            ),
          ),
          const SizedBox(height: 12),
          ListTile(
            key: const Key('group-dir-tile'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.folder_outlined),
            title: Text(S.of(context, 'grpDir')),
            subtitle: Text(_cwd, maxLines: 2, overflow: TextOverflow.ellipsis),
            trailing: const Icon(Icons.chevron_right),
            onTap: _pickDir,
          ),
          const Divider(),
          Text(
            S.of(context, 'grpMembers'),
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 8),
          for (final m in _members)
            ListTile(
              key: Key('draft-member-${m.name}'),
              contentPadding: EdgeInsets.zero,
              leading: SizedBox(
                width: 40,
                height: 40,
                child: _glyph(context, m.agent),
              ),
              title: Text('@${m.name}'),
              subtitle: m.name == _host ? Text(S.of(context, 'grpHost')) : null,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    key: Key('host-${m.name}'),
                    tooltip: S.of(context, 'grpSetHost'),
                    icon: Icon(
                      m.name == _host ? Icons.star : Icons.star_border,
                      color: m.name == _host ? colors.primary : null,
                    ),
                    onPressed: () => setState(() => _host = m.name),
                  ),
                  IconButton(
                    key: Key('remove-${m.name}'),
                    icon: const Icon(Icons.close),
                    onPressed: () => _remove(m),
                  ),
                ],
              ),
            ),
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
                  onPressed: () => _add(a.name),
                ),
            ],
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!, style: TextStyle(color: colors.error)),
            ),
          const SizedBox(height: 20),
          FilledButton(
            key: const Key('group-create-submit'),
            onPressed: _busy ? null : _create,
            child: Text(S.of(context, 'grpCreate')),
          ),
        ],
      ),
    );
  }

  Widget _glyph(BuildContext context, String agent) =>
      RymeshTheme.agentGlyph(context, agent, size: 36);
}
