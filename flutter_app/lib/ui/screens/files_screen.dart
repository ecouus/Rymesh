import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/client.dart';
import '../../api/models.dart';
import '../strings.dart';
import '../theme.dart';
import '../widgets/chrome.dart';

class FilesScreen extends StatefulWidget {
  const FilesScreen({
    super.key,
    required this.api,
    required this.node,
    required this.initialPath,
  });
  final RymeshApi api;
  final String node, initialPath;

  @override
  State<FilesScreen> createState() => _FilesScreenState();
}

class _FilesScreenState extends State<FilesScreen> {
  String path = '';
  List<Json> entries = [];
  String parent = '';
  bool truncated = false, hidden = false, loading = true;
  Object? failure;
  final jobs = <String>[];

  @override
  void initState() {
    super.initState();
    path = widget.initialPath;
    load(path);
  }

  static String joinPath(String dir, String name) =>
      dir == '/' ? '/$name' : '$dir/$name';

  static String formatSize(num n) {
    if (n < 1024) return '${n.toInt()} B';
    const units = ['KB', 'MB', 'GB', 'TB'];
    var v = n.toDouble();
    var i = -1;
    do {
      v /= 1024;
      i++;
    } while (v >= 1024 && i < units.length - 1);
    return '${v < 10 ? v.toStringAsFixed(1) : v.round()} ${units[i]}';
  }

  Future<void> load(String target) async {
    setState(() {
      loading = true;
      failure = null;
    });
    try {
      final data = await widget.api.files(target, node: widget.node);
      if (!mounted) return;
      setState(() {
        path = data['path'] as String;
        parent = data['parent'] as String? ?? '';
        entries = (data['entries'] as List? ?? [])
            .map((e) => Json.from(e as Map))
            .toList();
        truncated = data['truncated'] == true;
        loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          failure = e;
          loading = false;
        });
        _error(e);
      }
    }
  }

  Future<void> upload() async {
    final uploadLabel = S.chat(context, '上传完成');
    final result = await FilePicker.platform.pickFiles(withData: true);
    if (result == null) return;
    for (final file in result.files) {
      try {
        final data = file.bytes ?? await File(file.path!).readAsBytes();
        final r = await widget.api.uploadFile(
          path,
          file.name,
          data,
          node: widget.node,
        );
        jobs.insert(0, '${file.name} → ${r['name']} · $uploadLabel');
      } catch (e) {
        jobs.insert(0, '${file.name} · $e');
      }
    }
    if (mounted) {
      setState(() {});
      await load(path);
    }
  }

  Future<void> download(Json e) async {
    final savedLabel = S.chat(context, '已保存到 Downloads');
    try {
      final destination = await FilePicker.platform.saveFile(
        dialogTitle: S.chat(context, '保存到 Downloads'),
        fileName: e['name'] as String,
        bytes: null,
      );
      if (destination == null) return;
      await widget.api.downloadFileTo(
        joinPath(path, e['name'] as String),
        File(destination),
        node: widget.node,
      );
      jobs.insert(0, '${e['name']} · $savedLabel');
    } catch (error) {
      jobs.insert(0, '${e['name']} · $error');
    }
    if (mounted) setState(() {});
  }

  Future<void> menu(Json e) async {
    final name = e['name'] as String;
    final full = joinPath(path, name);
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Wrap(
          children: [
            if (e['dir'] == true)
              ListTile(
                leading: const Icon(Icons.folder_open),
                title: Text(S.chat(c, '打开')),
                onTap: () => Navigator.pop(c, 'open'),
              ),
            ListTile(
              leading: const Icon(Icons.download_outlined),
              title: Text(S.chat(c, '下载')),
              enabled: e['dir'] != true,
              onTap: () => Navigator.pop(c, 'download'),
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline),
              title: Text(S.chat(c, '重命名')),
              onTap: () => Navigator.pop(c, 'rename'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text(S.chat(c, '删除')),
              onTap: () => Navigator.pop(c, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (action == 'open') {
      await load(full);
      return;
    }
    if (action == 'download') await download(e);
    if (!mounted) return;
    if (action == 'rename') {
      final ctrl = TextEditingController(text: name);
      final next = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(S.chat(c, '重命名')),
          content: TextField(
            key: const Key('rename-field'),
            controller: ctrl,
            autofocus: true,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: Text(S.of(c, 'cancel')),
            ),
            FilledButton(
              key: const Key('confirm-rename-button'),
              onPressed: () => Navigator.pop(c, ctrl.text),
              child: Text(S.chat(c, '确认重命名')),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (next != null && next.trim().isNotEmpty) {
        try {
          await widget.api.renameFile(full, next.trim(), node: widget.node);
          await load(path);
        } catch (err) {
          _error(err);
        }
      }
    }
    if (action == 'delete') {
      if (!mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('${S.chat(c, '删除')} $name?'),
          content: Text(full),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: Text(S.of(c, 'cancel')),
            ),
            FilledButton(
              key: const Key('confirm-delete-button'),
              onPressed: () => Navigator.pop(c, true),
              child: Text(S.chat(c, '删除')),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (ok == true) {
        try {
          await widget.api.deleteFile(full, node: widget.node);
          await load(path);
        } catch (err) {
          _error(err);
        }
      }
    }
  }

  @visibleForTesting
  Future<void> reloadForTest() => load(path);

  @visibleForTesting
  void recordJobForTest(String text) => setState(() => jobs.insert(0, text));

  void _error(Object e) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));

  @override
  Widget build(BuildContext context) {
    final shown = entries
        .where((e) => hidden || !('${e['name']}').startsWith('.'))
        .toList();
    final hiddenCount = entries.length - shown.length;
    final segments = path.split('/').where((s) => s.isNotEmpty).toList();
    final crumbs = <(String, String)>[('/', '/')];
    var acc = '';
    for (final s in segments) {
      acc += '/$s';
      crumbs.add((s, acc));
    }
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLowest,
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerLowest,
        leading: const HeaderBack(),
        title: Text(S.chat(context, '文件')),
        actions: [
          HeaderButton(
            tooltip: S.chat(context, '显示隐藏文件'),
            onPressed: () => setState(() => hidden = !hidden),
            icon: Icon(hidden ? Icons.visibility : Icons.visibility_off),
          ),
          HeaderButton(
            key: const Key('files-upload-button'),
            tooltip: S.chat(context, '上传'),
            onPressed: upload,
            icon: const Icon(Icons.upload_file),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                for (var i = 0; i < crumbs.length; i++) ...[
                  if (i > 0) const Text('›'),
                  TextButton(
                    onPressed: () => load(crumbs[i].$2),
                    child: Text(crumbs[i].$1),
                  ),
                ],
              ],
            ),
          ),
          if (jobs.isNotEmpty)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 104),
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final job in jobs.take(4))
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.check_circle_outline, size: 18),
                      title: Text(job),
                    ),
                ],
              ),
            ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              child: Material(
                color: Theme.of(context).colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(RymeshTheme.groupRadius),
                clipBehavior: Clip.antiAlias,
                child: loading
                    ? const Center(child: CircularProgressIndicator())
                    : failure != null
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('$failure', textAlign: TextAlign.center),
                            TextButton(
                              onPressed: () => load(path),
                              child: Text(S.of(context, 'retry')),
                            ),
                          ],
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: () => load(path),
                        child: ListView(
                          children: [
                            if (parent.isNotEmpty)
                              ListTile(
                                leading: const Icon(Icons.arrow_upward),
                                title: Text(S.chat(context, '上一级')),
                                onTap: () => load(parent),
                              ),
                            for (final e in shown)
                              ListTile(
                                leading: Icon(
                                  e['dir'] == true
                                      ? Icons.folder_outlined
                                      : Icons.insert_drive_file_outlined,
                                ),
                                title: Text('${e['name']}'),
                                subtitle: e['dir'] == true
                                    ? (e['link'] == true
                                          ? Text(S.chat(context, '链接'))
                                          : null)
                                    : Text(
                                        '${formatSize((e['size'] as num?) ?? 0)}'
                                        '${e['link'] == true ? ' · ${S.chat(context, '链接')}' : ''}',
                                      ),
                                trailing: IconButton(
                                  key: ValueKey('file-more-${e['name']}'),
                                  icon: const Icon(Icons.more_vert),
                                  onPressed: () => menu(e),
                                ),
                                onTap: e['dir'] == true
                                    ? () => load(joinPath(path, '${e['name']}'))
                                    : () => menu(e),
                              ),
                            if (shown.isEmpty)
                              ListTile(
                                title: Text(
                                  hiddenCount > 0
                                      ? S.chat(
                                          context,
                                          '只有 %d 个隐藏项',
                                          hiddenCount,
                                        )
                                      : S.chat(context, '空文件夹'),
                                ),
                              ),
                            if (truncated)
                              ListTile(
                                title: Text(S.chat(context, '只显示了前 5000 项')),
                              ),
                          ],
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
