import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../api/client.dart';
import '../../api/models.dart';
import '../../state/app_state.dart';
import '../../state/update.dart';
import '../strings.dart';
import '../theme.dart';
import '../widgets/app_icon_picker.dart';
import '../widgets/chrome.dart';

/// Rounded card used on the settings pages: large radius, surface fill, thin
/// outline.
class SettingsCard extends StatelessWidget {
  const SettingsCard({super.key, required this.children, this.margin});
  final List<Widget> children;
  final EdgeInsetsGeometry? margin;
  static const radius = 28.0;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      margin: margin ?? const EdgeInsets.symmetric(vertical: 6),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: colors.outlineVariant, width: 1),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(children: children),
      ),
    );
  }
}

class _CardDivider extends StatelessWidget {
  const _CardDivider();
  @override
  Widget build(BuildContext context) =>
      Divider(height: 1, color: Theme.of(context).colorScheme.outlineVariant);
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.state,
    this.scanQrCode,
    this.embedded = false,
  });
  final AppState state;
  final Future<String?> Function(String code)? scanQrCode;
  final bool embedded;
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Json settings = {};
  Json inventory = {};
  List<Json> get detected =>
      (inventory['detected'] as List? ?? []).cast<Json>();
  List<Json> devices = [], keys = [], hosts = [];
  List<String> _agentOrder = [];
  bool loading = true;
  String? failure;
  String? _checkingUpdateAgent;
  String? _checkedSuccessAgent;
  String _loadedNode = '';
  int _loadVersion = 0;
  String? _latestRelease;
  Map<String, String> _nodeVersions = {};
  bool _checkingApp = false;
  RymeshApi get api => widget.state.api!;
  String t(String key) => S.of(context, key);

  @override
  void initState() {
    super.initState();
    _loadedNode = widget.state.node;
    widget.state.addListener(_onAppStateChanged);
    load();
    _loadAgentOrder();
  }

  void _onAppStateChanged() {
    if (!mounted) return;
    if (widget.state.node != _loadedNode) {
      _loadedNode = widget.state.node;
      load();
      _loadAgentOrder();
    }
  }

  Future<void> load() async {
    final version = ++_loadVersion;
    setState(() {
      loading = true;
      failure = null;
    });
    try {
      final values = await Future.wait([
        api.settings(node: widget.state.node),
        api.devices(),
        api.sshKeyInventory(),
        api.sshHosts(),
      ]);
      if (!mounted || version != _loadVersion) return;
      setState(() {
        settings = values[0] as Json;
        devices = (values[1] as List<Device>).map((d) => d.raw).toList();
        inventory = values[2] as Json;
        keys = (inventory['keys'] as List? ?? []).cast<Json>();
        hosts = values[3] as List<Json>;
        loading = false;
      });
      unawaited(_loadVersions());
    } catch (e) {
      if (mounted && version == _loadVersion) {
        setState(() {
          failure = errorText(e);
          loading = false;
        });
      }
    }
  }

  /// Each server's version and the newest release, for the upgrade badges.
  /// Failures are quiet: the page works without them.
  Future<void> _loadVersions() async {
    try {
      final list = await api.nodes();
      if (mounted) {
        setState(() {
          _nodeVersions = {
            for (final n in list.nodes)
              if ((n.raw['version'] ?? '').toString().isNotEmpty)
                n.id: n.raw['version'].toString(),
          };
        });
      }
    } catch (_) {}
    try {
      final r = await api.latestRelease();
      final latest = (r['latest'] ?? '').toString();
      if (mounted && latest.isNotEmpty) setState(() => _latestRelease = latest);
    } catch (_) {}
  }

  Future<void> _loadAgentOrder() async {
    final node = widget.state.node;
    final prefs = await SharedPreferences.getInstance();
    final order = prefs.getStringList('agent_order:$node') ?? const <String>[];
    if (mounted && node == widget.state.node) {
      setState(() => _agentOrder = order);
    }
  }

  Future<void> report(Future<void> Function() run) async {
    try {
      await run();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(errorText(e))));
      }
    }
  }

  String tr(String value) => S.tr(context, value);

  String errorText(Object error) => tr(switch (error) {
    HttpException(:final message) => message,
    StateError(:final message) => message.toString(),
    FormatException(:final message) => message,
    _ => error.toString(),
  });

  Future<Json?> importKey(Json key) async {
    final passphrase = key['encrypted'] == true
        ? await ask(
            t('keyPassphrase'),
            secret: true,
            note: t('keyPassphraseNote'),
          )
        : '';
    if (passphrase == null || !mounted) return null;
    final result = await api.importSshKey(key['path'] as String, passphrase);
    return result['key'] as Json;
  }

  Future<String?> ask(
    String label, {
    String initial = '',
    bool secret = false,
    String? note,
    int lines = 1,
  }) => showDialog<String>(
    context: context,
    builder: (_) => _AskDialog(
      label: label,
      initial: initial,
      secret: secret,
      note: note,
      lines: lines,
    ),
  );

  Future<bool> confirm(
    String title,
    String detail, {
    String action = 'continue',
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          scrollable: true,
          content: SelectableText(detail),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(S.of(ctx, 'cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(S.of(ctx, action)),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> addDevice([Json? host, Json? device]) async {
    final name = TextEditingController(
      text: (device?['name'] ?? host?['alias'] ?? '').toString(),
    );
    final address = TextEditingController(
      text: (device?['ssh_host'] ?? host?['host'] ?? '').toString(),
    );
    final user = TextEditingController(
      text: (device?['ssh_user'] ?? host?['user'] ?? 'root').toString(),
    );
    final port = TextEditingController(
      text: (device?['ssh_port'] ?? host?['port'] ?? 22).toString(),
    );
    final remotePort = TextEditingController(
      text: (device?['remote_port'] ?? 8899).toString(),
    );
    final password = TextEditingController();
    final keyChoices = [...keys];
    final existingKey = device?['key_id'] as String?;
    String? keyId = keys.any((key) => key['id'] == existingKey)
        ? existingKey
        : null;
    bool usePassword = device?['password_auth'] == true;
    bool useAgent = device?['use_agent'] == true;
    final direct = device != null && device['transport'] != 'ssh';
    String keyPath = (device?['key_path'] ?? host?['key_path'] ?? '')
        .toString();
    final ok = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, set) {
            final colors = Theme.of(ctx).colorScheme;
            InputDecoration cleanField(String label) => InputDecoration(
              labelText: label,
              filled: true,
              fillColor: colors.surfaceContainerLow,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 14,
              ),
            );
            Widget div() =>
                Divider(height: 0.5, indent: 16, color: colors.outlineVariant);
            return _grouped(
              Scaffold(
                appBar: AppBar(
                  leading: const HeaderBack(),
                  title: Text(t(device == null ? 'addServer' : 'edit')),
                  actions: [
                    Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        style: FilledButton.styleFrom(
                          shape: const StadiumBorder(),
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                        ),
                        child: Text(
                          S.of(ctx, device == null ? 'create' : 'save'),
                        ),
                      ),
                    ),
                  ],
                ),
                body: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                  children: [
                    _sectionHeader(t('connection')),
                    const SizedBox(height: 6),
                    SettingsCard(
                      margin: EdgeInsets.zero,
                      children: [
                        TextField(
                          controller: name,
                          decoration: cleanField(t('name')),
                        ),
                        if (!direct) ...[
                          div(),
                          TextField(
                            controller: address,
                            decoration: cleanField(t('host')),
                          ),
                          div(),
                          TextField(
                            controller: user,
                            decoration: cleanField(t('username')),
                          ),
                          div(),
                          TextField(
                            controller: port,
                            keyboardType: TextInputType.number,
                            decoration: cleanField(t('port')),
                          ),
                        ],
                      ],
                    ),
                    if (!direct) ...[
                      const SizedBox(height: 12),
                      _sectionHeader(t('authentication')),
                      const SizedBox(height: 6),
                      SettingsCard(
                        margin: EdgeInsets.zero,
                        children: [
                          SwitchListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 2,
                            ),
                            title: Text(t('usePassword')),
                            value: usePassword,
                            onChanged: (v) => set(() => usePassword = v),
                          ),
                          if (usePassword) ...[
                            div(),
                            TextField(
                              controller: password,
                              obscureText: true,
                              decoration: cleanField(t('password')),
                            ),
                          ],
                          div(),
                          DropdownButtonFormField<String>(
                            key: ValueKey((keyId, keyPath, useAgent)),
                            initialValue: useAgent
                                ? 'agent'
                                : keyId != null
                                ? 'id:$keyId'
                                : keyPath,
                            isExpanded: true,
                            decoration: cleanField(t('keys')),
                            items: [
                              DropdownMenuItem(
                                value: '',
                                child: Text(t('selectKey')),
                              ),
                              if (inventory['agent'] == true || useAgent)
                                const DropdownMenuItem(
                                  value: 'agent',
                                  child: Text('ssh-agent'),
                                ),
                              for (final key in keyChoices)
                                DropdownMenuItem(
                                  value: 'id:${key['id']}',
                                  child: Text(key['name'].toString()),
                                ),
                              for (final key in detected.where(
                                (k) => k['imported'] != true,
                              ))
                                DropdownMenuItem(
                                  value: key['path'] as String,
                                  child: Text(key['name'].toString()),
                                ),
                              if (keyPath.isNotEmpty &&
                                  !detected.any(
                                    (k) =>
                                        k['path'] == keyPath &&
                                        k['imported'] != true,
                                  ))
                                DropdownMenuItem(
                                  value: keyPath,
                                  child: Text(
                                    keyPath,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: (choice) => report(() async {
                              if (choice == null) return;
                              final file = detected
                                  .where((key) => key['path'] == choice)
                                  .firstOrNull;
                              final imported = file?['encrypted'] == true
                                  ? await importKey(file!)
                                  : null;
                              if (!ctx.mounted ||
                                  (file?['encrypted'] == true &&
                                      imported == null)) {
                                return;
                              }
                              set(() {
                                if (imported != null) keyChoices.add(imported);
                                useAgent = choice == 'agent';
                                keyId =
                                    imported?['id'] as String? ??
                                    (choice.startsWith('id:')
                                        ? choice.substring(3)
                                        : null);
                                keyPath = useAgent || keyId != null
                                    ? ''
                                    : choice;
                              });
                            }),
                          ),
                          div(),
                          ListTile(
                            leading: const Icon(
                              Icons.vpn_key_outlined,
                              size: 20,
                            ),
                            title: Text(t('generateKey')),
                            trailing: const Icon(Icons.add, size: 20),
                            onTap: () async {
                              final label = await ask(t('generateKey'));
                              if (label == null || !ctx.mounted) return;
                              await report(() async {
                                final response = await api.generateSshKey(
                                  label,
                                );
                                if (!ctx.mounted) return;
                                final key = response['key'] as Json;
                                set(() {
                                  keyChoices.add(key);
                                  keyId = key['id'] as String;
                                  keyPath = '';
                                  useAgent = false;
                                });
                              });
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _sectionHeader(t('advanced')),
                      const SizedBox(height: 6),
                      SettingsCard(
                        margin: EdgeInsets.zero,
                        children: [
                          TextField(
                            controller: remotePort,
                            keyboardType: TextInputType.number,
                            decoration: cleanField(t('nodePort')),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
    if (ok != true) return;
    await report(() async {
      final values = <String, dynamic>{
        'name': name.text.trim(),
        if (!direct) ...{
          'transport': 'ssh',
          'ssh_host': address.text.trim(),
          'ssh_user': user.text.trim(),
          'ssh_port': int.tryParse(port.text) ?? 22,
          'remote_port': int.tryParse(remotePort.text) ?? 8899,
          'key_id': keyId ?? '',
          'key_path': keyPath,
          'use_agent': useAgent,
          'password_auth': usePassword,
          if (usePassword && password.text.isNotEmpty)
            'password': password.text,
        },
      };
      if (device != null) {
        await api.updateDevice(device['id'].toString(), values);
        if (mounted) await load();
        return;
      }
      final result = await api.createDevice(values);
      if (!mounted) return;
      try {
        await deviceFlow((result['device'] as Map).cast<String, dynamic>());
      } finally {
        if (mounted) await load();
      }
    });
  }

  Future<void> deviceFlow(Json d) async {
    final id = d['id'].toString();
    while (mounted) {
      final probe = await api.testDevice(id);
      if (!mounted) return;
      switch (probe['stage']) {
        case 'hostkey':
          final key = probe['hostkey'] as Json;
          final detail = [
            if (key['mismatch'] == true) t('fingerprintMismatch'),
            t('fingerprintCheck'),
            key['fingerprint'],
            'ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub',
          ].join('\n\n');
          if (!await confirm(
            t('confirmFingerprint'),
            detail,
            action: 'trust',
          )) {
            return;
          }
          await api.trustDevice(id, key['key'] as String);
        case 'auth':
          if (!await authenticate(id, probe)) return;
        case 'error':
          if (!await confirm(
            t('connection'),
            tr(probe['error'].toString()),
            action: 'retry',
          )) {
            return;
          }
        case 'ready':
          await deploy(id, probe);
          return;
        default:
          throw StateError(t('unexpectedProbe'));
      }
    }
  }

  Future<bool> authenticate(String id, Json probe) async {
    final public = probe['public'] as String? ?? '';
    if (public.isEmpty && probe['password_auth'] != true) {
      return confirm(t('connection'), t('agentKeyRefused'), action: 'retry');
    }
    var action = 'password';
    if (public.isNotEmpty) {
      final escaped = public.replaceAll("'", "'\\''");
      final command =
          "mkdir -p ~/.ssh && chmod 700 ~/.ssh && printf '%s\\n' '$escaped' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys";
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(t('installPublicKey')),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(t('manualKeyDetail')),
              SelectableText(command),
              Wrap(
                children: [
                  TextButton(
                    onPressed: () =>
                        Clipboard.setData(ClipboardData(text: command)),
                    child: Text(t('copyCommand')),
                  ),
                  TextButton(
                    onPressed: () =>
                        Clipboard.setData(ClipboardData(text: public)),
                    child: Text(t('copyPublicKey')),
                  ),
                ],
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'retry'),
                child: Text(t('retryAfterInstall')),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'password'),
                child: Text(t('usePassword')),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(t('cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'install'),
              child: Text(t('oneTimeInstall')),
            ),
          ],
        ),
      );
      if (choice == null || !mounted) return false;
      action = choice;
      if (action == 'retry') return true;
    }
    final password = await ask(
      t('password'),
      secret: true,
      note: [
        if (public.isEmpty && probe['error'] is String)
          tr(probe['error'] as String),
        t(action == 'install' ? 'oneTimeNote' : 'savedPasswordNote'),
      ].join('\n'),
    );
    if (password == null || password.isEmpty || !mounted) return false;
    if (action == 'install') {
      await api.installDeviceKey(id, password);
    } else {
      await api.updateDevice(id, {
        'password': password,
        'password_auth': true,
        'key_id': '',
        'key_path': '',
        'use_agent': false,
      });
    }
    return true;
  }

  /// "v1.0.1" and, when a newer release exists, an "upgrade available" badge.
  Widget _versionLine(String id) {
    final v = _nodeVersions[id];
    if (v == null) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    final newer = upgradeAvailable(_latestRelease, v);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('v$v', key: Key('device-version-$id')),
          if (newer)
            Container(
              key: Key('device-upgrade-badge-$id'),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: colors.tertiaryContainer,
                borderRadius: BorderRadius.circular(99),
              ),
              child: Text(
                '${t('upgradeAvailable')} → $_latestRelease',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: colors.onTertiaryContainer,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Checks GitHub (through the console) for a newer app; on Android offers to
  /// download it, verified, and hand it to the package installer.
  Future<void> checkAppUpdate(String current) async {
    setState(() => _checkingApp = true);
    String latest;
    try {
      final r = await api.latestRelease(refresh: true);
      latest = (r['latest'] ?? '').toString();
      if (latest.isEmpty) {
        throw StateError(tr((r['error'] ?? t('updateCheckFailed')).toString()));
      }
      if (mounted) setState(() => _latestRelease = latest);
    } finally {
      if (mounted) setState(() => _checkingApp = false);
    }
    if (!mounted) return;
    if (!upgradeAvailable(latest, current)) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(t('upToDate'))));
      return;
    }
    if (defaultTargetPlatform != TargetPlatform.android) {
      await confirm(t('checkUpdate'), '${t('upgradeAvailable')} → $latest');
      return;
    }
    if (!await confirm(
          t('checkUpdate'),
          '${t('upgradeAvailable')} → $latest\n${t('appUpdateNote')}',
        ) ||
        !mounted) {
      return;
    }
    final progress = ValueNotifier<double?>(null);
    final lines = ValueNotifier<String>(t('updateStarting'));
    String? path;
    Object? error;
    final dialog = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(t('checkUpdate')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ValueListenableBuilder<String>(
                valueListenable: lines,
                builder: (_, v, _) => Text(v),
              ),
              ValueListenableBuilder<double?>(
                valueListenable: progress,
                builder: (_, v, _) => Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: LinearProgressIndicator(
                    key: const Key('app-update-progress'),
                    value: v,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    try {
      await for (final e in api.downloadAppUpdate()) {
        if (e['event'] == 'failed') {
          throw StateError(tr((e['error'] ?? '').toString()));
        }
        final total = (e['total'] as num?)?.toDouble() ?? 0;
        final done = (e['done'] as num?)?.toDouble() ?? 0;
        if (e['stage'] == 'download' && total > 0) {
          progress.value = done < total ? done / total : null;
        }
        final text = tr((e['text'] ?? '').toString());
        if (text.isNotEmpty) lines.value = text;
        if (e['event'] == 'done') path = e['path']?.toString();
      }
    } catch (e) {
      error = e;
    }
    if (mounted) Navigator.of(context, rootNavigator: true).pop();
    await dialog;
    progress.dispose();
    lines.dispose();
    if (error != null) throw error;
    if (path == null || !mounted) return;
    final result = await installApk(path);
    if (mounted && result == 'needs_permission') {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(t('allowInstallNote'))));
    }
  }

  Future<void> deploy(String id, Json probe) async {
    final installed = probe['installed']?.toString() ?? '';
    final online = (probe['node'] as Map?)?['online'] == true;
    final title = t(installed.isEmpty ? 'deployNode' : 'upgradeNode');
    final detail = [
      '${t('sshConnected')} ${probe['platform'] ?? ''}',
      installed.isEmpty
          ? t('notInstalled')
          : '$installed · ${t(online ? 'running' : 'notRunning')}',
      if (probe['platform'].toString().startsWith('darwin/'))
        t('macPairingNote'),
    ].join('\n');
    if (!await confirm(title, detail) || !mounted) return;
    final log = <String>[t('deployStarting')];
    // Download progress (0..1) of the new program, null when not downloading.
    final progress = ValueNotifier<double?>(null);
    final stream = api.deployDevice(id).map((event) {
      final total = (event['total'] as num?)?.toDouble() ?? 0;
      final done = (event['done'] as num?)?.toDouble() ?? 0;
      progress.value = event['stage'] == 'download' && total > 0 && done < total
          ? done / total
          : null;
      final line = event['event'] == 'done'
          ? t('deployDone')
          : tr((event['text'] ?? event['error'] ?? '').toString());
      if (line.isNotEmpty) log.add(line);
      return line;
    });
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StreamBuilder<String>(
        stream: stream,
        builder: (context, snapshot) {
          final running = snapshot.connectionState != ConnectionState.done;
          return PopScope(
            canPop: !running,
            child: AlertDialog(
              title: Text(title),
              scrollable: true,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(
                    [
                      ...log,
                      if (snapshot.hasError) errorText(snapshot.error!),
                    ].join('\n'),
                  ),
                  ValueListenableBuilder<double?>(
                    valueListenable: progress,
                    builder: (_, value, _) => value == null
                        ? const SizedBox.shrink()
                        : Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: LinearProgressIndicator(
                              key: const Key('deploy-progress'),
                              value: value,
                            ),
                          ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: running ? null : () => Navigator.pop(ctx),
                  child: Text(t('close')),
                ),
              ],
            ),
          );
        },
      ),
    );
    progress.dispose();
    if (mounted) await load();
  }

  Future<bool> keyDetails(Json key) async {
    final public = key['public'] as String? ?? '';
    final usedBy = (key['used_by'] as List? ?? []).join(' · ');
    final name = key['name'].toString();
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(name),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(
              [
                key['type'],
                key['fingerprint'],
                if (usedBy.isNotEmpty) usedBy,
                public,
              ].whereType<String>().join('\n').trim(),
            ),
            if (public.isNotEmpty)
              TextButton(
                onPressed: () => Clipboard.setData(ClipboardData(text: public)),
                child: Text(t('copyPublicKey')),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(t('close')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'edit'),
            child: Text(t('edit')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'delete'),
            child: Text(t('delete')),
          ),
        ],
      ),
    );
    if (!mounted) return false;
    final id = key['id'] as String;
    if (action == 'edit') {
      final label = (await ask(t('name'), initial: name))?.trim();
      if (label == null || label.isEmpty || label == name) return false;
      await api.renameSshKey(id, label);
      return true;
    }
    if (action == 'delete' &&
        await confirm(t('delete'), name, action: 'delete')) {
      await api.deleteSshKey(id);
      return true;
    }
    return false;
  }

  Future<List<String>?> exportSelection() async {
    final selected = devices.map((d) => d['id'].toString()).toSet();
    if (selected.isEmpty) throw StateError(t('noExportDevices'));
    if (selected.length < 2) return selected.toList();
    return showDialog<List<String>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(t('exportDevices')),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final device in devices)
                CheckboxListTile(
                  title: Text(device['name'].toString()),
                  value: selected.contains(device['id']),
                  onChanged: (checked) => set(() {
                    final id = device['id'].toString();
                    if (checked == true) {
                      selected.add(id);
                    } else {
                      selected.remove(id);
                    }
                  }),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(t('cancel')),
            ),
            FilledButton(
              onPressed: selected.isEmpty
                  ? null
                  : () => Navigator.pop(ctx, selected.toList()),
              child: Text(t('continue')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> exportFile() async {
    final selected = await exportSelection();
    if (selected == null || !mounted) return;
    final data = await api.exportVault(selected);
    if (!mounted ||
        !await confirm(
          t('filePassphrase'),
          [data['code'], t('fileCodeNote'), ...warnings(data)].join('\n\n'),
        )) {
      return;
    }
    final bytes = Uint8List.fromList(utf8.encode(data['bundle'] as String));
    await FilePicker.platform.saveFile(
      fileName: data['filename']?.toString() ?? 'rymesh.rymesh',
      bytes: bytes,
    );
  }

  Future<void> importFile() async {
    final file = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['rymesh'],
      withData: true,
    );
    if (file == null) return;
    final picked = file.files.single;
    final bytes =
        picked.bytes ??
        (picked.path != null ? await File(picked.path!).readAsBytes() : null);
    if (bytes == null) return;
    await importBundle(utf8.decode(bytes));
  }

  List<String> warnings(Json data) =>
      (data['warnings'] as List? ?? []).whereType<String>().map(tr).toList();

  Future<void> importBundle(String bundle) async {
    if (bundle.trim().isEmpty || !mounted) return;
    final code = await ask(t('filePassphrase'));
    if (code == null || !mounted) return;
    await imported(await api.importVault(code: code, bundle: bundle));
  }

  Future<void> imported(Json result) async {
    if (!mounted) return;
    final count = (result['added'] as int) + (result['updated'] as int);
    final keys = result['keys'] as int;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          tr(keys == 0 ? '已导入 $count 台设备' : '已导入 $count 台设备、$keys 把密钥'),
        ),
      ),
    );
    await load();
  }

  Future<void> showQr() async {
    final selected = await exportSelection();
    if (selected == null || !mounted) return;
    final code = await ask(t('pairingCode'));
    if (code == null) return;
    final normalized = code.toUpperCase().replaceAll(
      RegExp(r'[^23456789A-HJ-NP-Z]'),
      '',
    );
    if (normalized.length != 16) throw FormatException(t('invalidPairing'));
    final data = await api.exportVault(selected, code: normalized);
    if (!mounted) return;
    final expiry = Completer<void>();
    final timer = Timer(const Duration(minutes: 2), expiry.complete);
    try {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(t('showQr')),
          scrollable: true,
          content: data['qr_svg'] is String
              ? FutureBuilder<void>(
                  future: expiry.future,
                  builder: (context, snapshot) =>
                      snapshot.connectionState == ConnectionState.done
                      ? Text(t('qrExpired'))
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            AspectRatio(
                              aspectRatio: 1,
                              child: SvgPicture.string(
                                data['qr_svg'] as String,
                              ),
                            ),
                            Text(t('qrCodeNote')),
                            for (final warning in warnings(data)) Text(warning),
                          ],
                        ),
                )
              : Text(tr(data['qr_error'].toString())),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(t('close')),
            ),
          ],
        ),
      );
    } finally {
      timer.cancel();
    }
  }

  Future<void> scanQr() async {
    const alphabet = '23456789ABCDEFGHJKLMNPQRSTUVWXYZ';
    final random = Random.secure();
    final code = List.generate(
      4,
      (_) => List.generate(
        4,
        (_) => alphabet[random.nextInt(alphabet.length)],
      ).join(),
    ).join('-');
    if (!await confirm(t('pairingCode'), code, action: 'scanQr') || !mounted) {
      return;
    }
    final scanner = widget.scanQrCode;
    final value = scanner != null
        ? await scanner(code)
        : await Navigator.push<String>(
            context,
            MaterialPageRoute(builder: (_) => const _QrScanner()),
          );
    if (value == null || !mounted) return;
    if (!value.startsWith('RYMESH1:')) throw FormatException(t('invalidQr'));
    try {
      await imported(await api.importVault(code: code, qr: value));
    } on HttpException catch (error) {
      if (error.message.contains('解密码') && mounted) {
        throw FormatException(t('qrWrongCode'));
      }
      rethrow;
    }
  }

  Future<void> checkUpdate(String name) async {
    final node = widget.state.node;
    setState(() => _checkingUpdateAgent = name);
    final List<Json> updates;
    try {
      updates = await api.agentUpdates(node: node);
      if (mounted) {
        setState(() {
          _checkingUpdateAgent = null;
          _checkedSuccessAgent = name;
        });
        Future<void>.delayed(const Duration(milliseconds: 1200), () {
          if (mounted && _checkedSuccessAgent == name) {
            setState(() => _checkedSuccessAgent = null);
          }
        });
      }
    } catch (_) {
      if (mounted) setState(() => _checkingUpdateAgent = null);
      rethrow;
    }
    final update = updates.where((item) => item['name'] == name).firstOrNull;
    if (!mounted || update == null) return;
    if (update['error'] != null) throw StateError(update['error'].toString());
    final available = update['available'] == true;
    final summary = [
      '${t('currentVersion')} · ${update['installed'] ?? t('notInstalled')}',
      '${t('latestVersion')} · ${update['latest'] ?? '—'}',
      if (!available) t('upToDate'),
      if (available && update['command'] != null) ...[
        update['command'],
        t('updateNote'),
      ],
    ].join('\n');
    if (!await confirm(
          t('checkUpdate'),
          summary,
          action: available ? 'applyUpdate' : 'close',
        ) ||
        !mounted ||
        !available) {
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    final progress = messenger.showSnackBar(
      SnackBar(
        content: Text(t('updateStarting')),
        duration: const Duration(days: 1),
      ),
    );
    final Json result;
    try {
      result = await api.maintainAgent(name, node: node, restart: false);
    } finally {
      if (mounted) progress.close();
    }
    if (!mounted) return;
    await confirm(
      t('updateComplete'),
      [result['version'], result['output']].whereType<String>().join('\n'),
      action: 'close',
    );
    if (mounted) await load();
  }

  late final ValueNotifier<int> changes = ValueNotifier<int>(0);

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    changes.value++;
  }

  @override
  void dispose() {
    widget.state.removeListener(_onAppStateChanged);
    changes.dispose();
    super.dispose();
  }

  Json get cfg => (settings['config'] as Map?)?.cast<String, dynamic>() ?? {};

  Widget _grouped(Widget child) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final rowShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(SettingsCard.radius),
    );
    return Theme(
      data: theme.copyWith(
        scaffoldBackgroundColor: colors.surfaceContainerLowest,
        appBarTheme: theme.appBarTheme.copyWith(
          backgroundColor: colors.surfaceContainerLowest,
        ),
        listTileTheme: theme.listTileTheme.copyWith(
          tileColor: colors.surfaceContainerLow,
          shape: rowShape,
        ),
        expansionTileTheme: theme.expansionTileTheme.copyWith(
          backgroundColor: colors.surfaceContainerLow,
          collapsedBackgroundColor: colors.surfaceContainerLow,
          shape: rowShape,
          collapsedShape: rowShape,
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            backgroundColor: colors.surfaceContainerLow,
            foregroundColor: colors.onSurface,
            side: BorderSide.none,
            shape: rowShape,
            minimumSize: const Size.fromHeight(52),
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(horizontal: 16),
          ),
        ),
      ),
      child: child,
    );
  }

  Widget _shell(
    String title,
    List<Widget> Function() children, {
    bool root = false,
    Future<void> Function()? onRefresh,
  }) {
    final hideBack = widget.embedded && root;
    return _grouped(
      Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: !hideBack,
          leading: hideBack ? null : const HeaderBack(),
          title: Text(title),
        ),
        body: loading
            ? const Center(child: CircularProgressIndicator())
            : failure != null
            ? Center(
                child: TextButton(onPressed: load, child: Text(failure!)),
              )
            : RefreshIndicator(
                onRefresh: onRefresh ?? load,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: EdgeInsets.fromLTRB(16, 16, 16, hideBack ? 104 : 16),
                  children: _spaced(children()),
                ),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => _shell(t('settings'), () {
    final agentCount = (settings['agents'] as List? ?? const []).length;
    final mode = widget.state.themeMode;
    return [
      SettingsCard(
        margin: EdgeInsets.zero,
        children: [
          _categoryRow(
            Icons.dns_outlined,
            t('devices'),
            Localizations.localeOf(context).languageCode == 'en'
                ? '${devices.length} devices · ${keys.length} keys'
                : '${devices.length} 台设备 · ${keys.length} 把密钥',
            'devices',
          ),
          _categoryRow(
            Icons.swap_horiz,
            t('migration'),
            '${t('exportDevices')} · ${t('importDevices')}',
            'migration',
            last: true,
          ),
        ],
      ),
      SettingsCard(
        margin: EdgeInsets.zero,
        children: [
          _categoryRow(
            Icons.smart_toy_outlined,
            t('agents'),
            '$agentCount',
            'agents',
          ),
          _categoryRow(
            Icons.tune,
            t('general'),
            (cfg['default_cwd']?.toString().trim().isNotEmpty ?? false)
                ? cfg['default_cwd'].toString()
                : '~',
            'general',
            last: true,
          ),
        ],
      ),
      SettingsCard(
        margin: EdgeInsets.zero,
        children: [
          _categoryRow(
            Icons.palette_outlined,
            t('interface'),
            '${t(switch (mode) {
              ThemeMode.system => 'automatic',
              ThemeMode.light => 'light',
              _ => 'dark',
            })} · ${(api.language.isEmpty ? t('system') : (api.language == 'zh' ? '中文' : 'English'))}',
            'interface',
            last: true,
          ),
        ],
      ),
      SettingsCard(
        margin: EdgeInsets.zero,
        children: [
          if (upgradeAvailable(_latestRelease, settings['version']?.toString()))
            _categoryRow(
              Icons.auto_awesome_outlined,
              t('about'),
              '${t('upgradeAvailable')} → $_latestRelease',
              'about',
              accent: true,
            ),
          _categoryRow(
            Icons.info_outline,
            t('about'),
            settings['version']?.toString() ?? '',
            'about',
            last: true,
          ),
        ],
      ),
    ];
  }, root: true);

  Widget _sectionHeader(String label) => Padding(
    padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
    child: Text(
      label,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );

  Widget _agentCard(Map agent, {bool reorderable = false}) {
    final colors = Theme.of(context).colorScheme;
    final name = (agent['name'] ?? '').toString();
    final label = (agent['label'] ?? name).toString();
    final version = (agent['version'] ?? '').toString().trim();
    final available = agent['available'] == true;
    final authed = agent['authenticated'] == true;
    final binary = (agent['binary'] ?? '').toString().trim();
    final authDetail = S.tr(
      context,
      (agent['auth_detail'] ?? agent['error'] ?? '').toString(),
    );
    final permDetail = agent['permission_detail'] is String
        ? tr(agent['permission_detail'] as String).trim()
        : '';

    final statusKey = !available
        ? 'unavailable'
        : authed
        ? 'available'
        : 'unauthenticated';
    final statusColor = !available
        ? colors.onSurfaceVariant
        : authed
        ? RymeshTheme.success
        : RymeshTheme.warning;

    Widget kvRow(String k, String v, {Color? valueColor}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            k,
            style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              v,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: valueColor ?? colors.onSurface,
              ),
            ),
          ),
        ],
      ),
    );

    return ClipRRect(
      borderRadius: BorderRadius.circular(RymeshTheme.groupRadius),
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        leading: RymeshTheme.agentGlyph(context, name, size: 38),
        trailing: reorderable
            ? Icon(Icons.drag_handle, color: colors.onSurfaceVariant)
            : null,
        title: Row(
          children: [
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: statusColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(99),
              ),
              child: Text(
                t(statusKey),
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: statusColor,
                ),
              ),
            ),
          ],
        ),
        subtitle: version.isEmpty
            ? null
            : Text(
                version,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              ),
        children: [
          Divider(height: 1, thickness: 0.6, color: colors.outlineVariant),
          const SizedBox(height: 6),
          if (binary.isNotEmpty) kvRow('CLI', binary),
          if (authDetail.isNotEmpty) kvRow(t('authentication'), authDetail),
          kvRow(
            t('resumeSessions'),
            t(agent['supports_resume'] == true ? 'available' : 'unavailable'),
            valueColor: agent['supports_resume'] == true
                ? RymeshTheme.success
                : colors.onSurfaceVariant,
          ),
          kvRow(
            t('webApprovals'),
            t(
              agent['supports_permissions'] == true
                  ? 'available'
                  : 'unavailable',
            ),
            valueColor: agent['supports_permissions'] == true
                ? RymeshTheme.success
                : colors.onSurfaceVariant,
          ),
          if (permDetail.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colors.surfaceContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: SelectableText(
                permDetail,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.45,
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: _checkingUpdateAgent != null
                      ? null
                      : () => report(() => checkUpdate(name)),
                  icon: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    transitionBuilder: (child, anim) => ScaleTransition(
                      scale: CurvedAnimation(
                        parent: anim,
                        curve: Curves.easeOutBack,
                      ),
                      child: FadeTransition(opacity: anim, child: child),
                    ),
                    child: _checkingUpdateAgent == name
                        ? const SizedBox(
                            key: ValueKey('checking'),
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : _checkedSuccessAgent == name
                        ? const Icon(
                            Icons.check_circle_outline,
                            key: ValueKey('checked'),
                            size: 17,
                            color: RymeshTheme.success,
                          )
                        : const Icon(
                            Icons.system_update_alt,
                            key: ValueKey('idle'),
                            size: 17,
                          ),
                  ),
                  label: Text(
                    _checkingUpdateAgent == name
                        ? t('checkingUpdate')
                        : t('checkUpdate'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 42),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    shape: const StadiumBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: () => report(() async {
                    if (!await confirm(t('restartAgent'), t('restartDetail'))) {
                      return;
                    }
                    await api.maintainAgent(
                      name,
                      node: widget.state.node,
                      restart: true,
                    );
                    if (mounted) await load();
                  }),
                  icon: const Icon(Icons.restart_alt, size: 17),
                  label: Text(
                    Localizations.localeOf(context).languageCode == 'en'
                        ? 'Restart'
                        : '重启',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 42),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    shape: const StadiumBorder(),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _categoryRow(
    IconData icon,
    String title,
    String subtitle,
    String page, {
    bool last = false,
    bool accent = false,
  }) {
    final colors = Theme.of(context).colorScheme;
    final tint = accent ? const Color(0xFF2F6FE4) : colors.onSurface;
    return Column(
      children: [
        InkWell(
          key: Key(
            accent ? 'settings-update-$page' : 'settings-category-$page',
          ),
          onTap: () => Navigator.push<void>(
            context,
            MaterialPageRoute(
              builder: (_) => ValueListenableBuilder<int>(
                valueListenable: changes,
                builder: (_, _, _) => _shell(
                  title,
                  () => _pageChildren(page),
                  onRefresh: page == 'agents'
                      ? () async {
                          try {
                            await api.rescanAgents(node: widget.state.node);
                          } catch (_) {}
                          await load();
                        }
                      : null,
                ),
              ),
            ),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 64),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              child: Row(
                children: [
                  Icon(icon, size: 24, color: tint),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          accent ? subtitle : title,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontSize: 17, color: tint),
                        ),
                        if (!accent && subtitle.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(color: colors.onSurfaceVariant),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right, color: colors.onSurfaceVariant),
                ],
              ),
            ),
          ),
        ),
        if (!last) Divider(height: 1, color: colors.outlineVariant),
      ],
    );
  }

  List<Widget> _keysSectionWidgets() => [
    if (keys.isNotEmpty)
      SettingsCard(
        margin: EdgeInsets.zero,
        children: [
          for (var i = 0; i < keys.length; i++) ...[
            ListTile(
              leading: const Icon(Icons.vpn_key_outlined, size: 22),
              title: Text(keys[i]['name'].toString()),
              subtitle: Text(
                [
                  keys[i]['type'],
                  keys[i]['fingerprint'],
                ].whereType<String>().join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.chevron_right, size: 20),
              onTap: () => report(() async {
                if (await keyDetails(keys[i])) await load();
              }),
            ),
            if (i < keys.length - 1)
              Divider(
                height: .5,
                indent: 56,
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
          ],
        ],
      ),
    if (detected.any((k) => k['imported'] != true)) ...[
      _sectionHeader(t('importKey')),
      SettingsCard(
        margin: EdgeInsets.zero,
        children: [
          for (final key in detected.where((k) => k['imported'] != true))
            ListTile(
              leading: const Icon(Icons.key_outlined, size: 22),
              title: Text(key['name'].toString()),
              subtitle: Text(
                [
                  key['fingerprint'],
                  if (key['encrypted'] == true) t('keyPassphrase'),
                ].whereType<String>().join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: IconButton(
                tooltip: t('importKey'),
                icon: const Icon(Icons.download),
                onPressed: () => report(() async {
                  if (await importKey(key) != null) await load();
                }),
              ),
            ),
        ],
      ),
    ],
    OutlinedButton.icon(
      onPressed: () => report(() async {
        final n = await ask(t('generateKey'));
        if (n != null && n.trim().isNotEmpty) {
          await api.generateSshKey(n.trim());
          await load();
        }
      }),
      icon: const Icon(Icons.add, size: 20),
      label: Text(t('generateKey')),
    ),
  ];

  Future<void> _reorderDevices(int oldIndex, int newIndex) async {
    if (oldIndex == newIndex ||
        oldIndex < 0 ||
        oldIndex >= devices.length ||
        newIndex < 0 ||
        newIndex >= devices.length) {
      return;
    }
    setState(() {
      final moved = devices.removeAt(oldIndex);
      devices.insert(newIndex, moved);
    });
    try {
      await api.reorderDevices([for (final d in devices) d['id'].toString()]);
    } catch (e) {
      await load();
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  Future<void> _reorderAgents(
    List<Map> ordered,
    int oldIndex,
    int newIndex,
  ) async {
    if (oldIndex < 0 ||
        oldIndex >= ordered.length ||
        newIndex < 0 ||
        newIndex >= ordered.length ||
        oldIndex == newIndex) {
      return;
    }
    final list = [...ordered];
    final moved = list.removeAt(oldIndex);
    list.insert(newIndex, moved);
    final names = list.map((agent) => agent['name'].toString()).toList();
    setState(() => _agentOrder = names);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('agent_order:${widget.state.node}', names);
  }

  List<Widget> _pageChildren(String page) {
    return switch (page) {
      'devices' => [
        if (devices.isEmpty) ListTile(title: Text(S.of(context, 'noDevices'))),
        if (devices.isNotEmpty)
          ReorderableListView.builder(
            key: const Key('devices-reorder-list'),
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            itemCount: devices.length,
            onReorderItem: _reorderDevices,
            proxyDecorator: (child, index, animation) => ClipRRect(
              borderRadius: BorderRadius.circular(RymeshTheme.groupRadius),
              child: Material(
                color: Theme.of(context).colorScheme.surfaceContainerLow,
                elevation: 3,
                child: child,
              ),
            ),
            itemBuilder: (context, i) {
              final d = devices[i];
              return ReorderableDelayedDragStartListener(
                key: ValueKey('device-card-${d['id']}'),
                index: i,
                child: Card(
                  child: ListTile(
                    title: Text(d['name'].toString()),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${d['ssh_user'] ?? ''}@${d['ssh_host'] ?? ''}${(d['ssh_port'] != null && d['ssh_port'] != 22) ? ':${d['ssh_port']}' : ''}',
                        ),
                        _versionLine(d['id'].toString()),
                      ],
                    ),
                    trailing: PopupMenuButton<String>(
                      onSelected: (v) {
                        if (v == 'deploy') report(() => deviceFlow(d));
                        if (v == 'edit') addDevice(null, d);
                        if (v == 'delete') {
                          report(() async {
                            if (await confirm(
                              t('delete'),
                              d['name'].toString(),
                            )) {
                              await api.deleteDevice(d['id'].toString());
                              await load();
                            }
                          });
                        }
                      },
                      icon: const Icon(Icons.more_vert),
                      itemBuilder: (_) => [
                        if (d['transport'] == 'ssh')
                          PopupMenuItem(
                            value: 'deploy',
                            child: Text(t('deploy')),
                          ),
                        PopupMenuItem(
                          value: 'edit',
                          child: Text(S.of(context, 'edit')),
                        ),
                        PopupMenuItem(
                          value: 'delete',
                          child: Text(S.of(context, 'delete')),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        if (devices.length > 1)
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Text(
              Localizations.localeOf(context).languageCode == 'en'
                  ? 'Long-press and drag to reorder servers'
                  : '长按拖动可调整服务器顺序，首页切换同步生效',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: addDevice,
                icon: const Icon(Icons.add, size: 18),
                label: Text(
                  t('addServer'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            if (devices.any((d) => d['transport'] == 'ssh')) ...[
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.tonalIcon(
                  key: const Key('upgrade-all-devices'),
                  onPressed: () => report(upgradeAllDevices),
                  icon: const Icon(Icons.system_update_alt, size: 18),
                  label: Text(
                    Localizations.localeOf(context).languageCode == 'en'
                        ? 'Upgrade all'
                        : '一键更新全部',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          ],
        ),
        if (hosts.isNotEmpty)
          ExpansionTile(
            title: Text(t('sshHosts')),
            children: [
              for (final h in hosts)
                ListTile(
                  title: Text(h['alias'].toString()),
                  subtitle: Text(h['host'].toString()),
                  onTap: () => addDevice(h),
                ),
            ],
          ),
        _sectionHeader(t('keys')),
        ..._keysSectionWidgets(),
      ],
      'migration' => [
        OutlinedButton(
          onPressed: () => report(exportFile),
          child: Text(t('exportFile')),
        ),
        OutlinedButton(
          onPressed: () => report(showQr),
          child: Text(t('showQr')),
        ),
        _head(t('importDevices')),
        OutlinedButton(
          onPressed: () => report(importFile),
          child: Text(t('importFile')),
        ),
        OutlinedButton(
          onPressed: () => report(scanQr),
          child: Text(t('scanQr')),
        ),
        TextButton(
          onPressed: () => report(() async {
            final bundle = await ask(t('pasteBundle'), lines: 4);
            if (bundle != null) await importBundle(bundle);
          }),
          child: Text(t('pasteBundle')),
        ),
      ],
      'interface' => [
        SettingsCard(
          margin: EdgeInsets.zero,
          children: [
            ListTile(
              title: Text(t('appearance')),
              trailing: DropdownButton<ThemeMode>(
                value: widget.state.themeMode,
                items: [ThemeMode.system, ThemeMode.light, ThemeMode.dark]
                    .map(
                      (m) => DropdownMenuItem(
                        value: m,
                        child: Text(
                          t(switch (m) {
                            ThemeMode.system => 'automatic',
                            ThemeMode.light => 'light',
                            _ => 'dark',
                          }),
                        ),
                      ),
                    )
                    .toList(),
                onChanged: (m) async {
                  if (m == null) return;
                  await widget.state.setThemeMode(m);
                  if (mounted) setState(() {});
                },
              ),
            ),
            const _CardDivider(),
            ListTile(
              title: Text(t('language')),
              trailing: DropdownButton<String>(
                value: api.language.isEmpty ? 'system' : api.language,
                items: [
                  DropdownMenuItem(value: 'system', child: Text(t('system'))),
                  const DropdownMenuItem(value: 'zh', child: Text('中文')),
                  const DropdownMenuItem(value: 'en', child: Text('English')),
                ],
                onChanged: (v) => report(() async {
                  if (v == null) return;
                  await widget.state.setLanguage(v == 'system' ? '' : v);
                  if (mounted) setState(() {});
                }),
              ),
            ),
            if (defaultTargetPlatform == TargetPlatform.android) ...[
              const _CardDivider(),
              const AppIconPicker(),
            ],
          ],
        ),
      ],
      'agents' => () {
        final list = [...(settings['agents'] as List? ?? const [])]
          ..sort((a, b) {
            int rank(dynamic x) {
              final m = x as Map;
              if (m['available'] == true && m['authenticated'] == true) {
                return 0;
              }
              if (m['available'] == true) return 1;
              return 2;
            }

            return rank(a).compareTo(rank(b));
          });
        if (_agentOrder.isNotEmpty) {
          list.sort((a, b) {
            final ai = _agentOrder.indexOf((a as Map)['name'].toString());
            final bi = _agentOrder.indexOf((b as Map)['name'].toString());
            return (ai < 0 ? 1 << 20 : ai).compareTo(bi < 0 ? 1 << 20 : bi);
          });
        }
        return [
          if (list.length > 1)
            ReorderableListView.builder(
              key: const Key('settings-agent-order'),
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              itemCount: list.length,
              onReorderItem: (oldIndex, newIndex) =>
                  _reorderAgents(list.cast<Map>(), oldIndex, newIndex),
              proxyDecorator: (child, index, animation) => ClipRRect(
                borderRadius: BorderRadius.circular(RymeshTheme.groupRadius),
                child: Material(
                  color: Theme.of(context).colorScheme.surfaceContainerLow,
                  elevation: 3,
                  child: child,
                ),
              ),
              itemBuilder: (context, index) {
                final agent = list[index] as Map;
                return ReorderableDelayedDragStartListener(
                  key: ValueKey('settings-agent-${agent['name']}'),
                  index: index,
                  child: _agentCard(agent, reorderable: true),
                );
              },
            )
          else
            for (final agent in list) _agentCard(agent as Map),
        ];
      }(),
      'general' => [
        ListTile(
          title: Text(t('defaultDirectory')),
          subtitle: Text(
            (cfg['default_cwd']?.toString().trim().isNotEmpty ?? false)
                ? cfg['default_cwd'].toString()
                : '~',
          ),
          onTap: () async {
            final v = await ask(
              t('defaultDirectory'),
              initial:
                  (cfg['default_cwd']?.toString().trim().isNotEmpty ?? false)
                  ? cfg['default_cwd'].toString()
                  : '~',
            );
            if (v != null) {
              final trimmed = v.trim();
              final normalized = (trimmed == '~' || trimmed == '～')
                  ? ''
                  : trimmed.replaceFirst('～/', '~/');
              await report(() async {
                await api.updateSettings({
                  'default_cwd': normalized,
                }, node: widget.state.node);
                await load();
              });
            }
          },
        ),
        ListTile(
          key: const Key('agent-proxy-tile'),
          title: Text(
            Localizations.localeOf(context).languageCode == 'en'
                ? 'Agent proxy'
                : 'Agent 代理',
          ),
          subtitle: Text(_proxySummary((cfg['proxy'] ?? '').toString())),
          onTap: () => _editProxy((cfg['proxy'] ?? '').toString()),
        ),
        SettingsCard(
          margin: EdgeInsets.zero,
          children: [
            SwitchListTile(
              key: const Key('keep-alive-switch'),
              title: Text(
                Localizations.localeOf(context).languageCode == 'en'
                    ? 'Background keep-alive & alerts'
                    : '后台保活与审批通知',
              ),
              subtitle: Text(
                Localizations.localeOf(context).languageCode == 'en'
                    ? 'Show a persistent notification to keep SSH connected and push approval alerts in background'
                    : '开启后在通知栏常驻以保持后台连接并推送审批提醒',
              ),
              value: widget.state.keepAliveService,
              onChanged: (v) async {
                await widget.state.setKeepAliveService(v);
                if (mounted) setState(() {});
              },
            ),
          ],
        ),
      ],
      _ => serviceInfo(cfg),
    };
  }

  String _proxySummary(String raw) {
    final isEn = Localizations.localeOf(context).languageCode == 'en';
    final v = raw.trim();
    if (v.isEmpty || v.toLowerCase() == 'auto') {
      return isEn ? 'Auto (follow system / shell proxy)' : '自动（跟随系统或终端代理）';
    }
    if (v.toLowerCase() == 'none' ||
        v.toLowerCase() == 'off' ||
        v.toLowerCase() == 'direct') {
      return isEn ? 'Direct (no proxy)' : '不使用代理（直连）';
    }
    return v;
  }

  Future<void> _editProxy(String current) async {
    final isEn = Localizations.localeOf(context).languageCode == 'en';
    final trimmed = current.trim();
    final lower = trimmed.toLowerCase();
    String mode = (trimmed.isEmpty || lower == 'auto')
        ? 'auto'
        : (lower == 'none' || lower == 'off' || lower == 'direct')
        ? 'none'
        : 'custom';
    final ctrl = TextEditingController(text: mode == 'custom' ? trimmed : '');
    String? errText;
    final saved = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) {
          final colors = Theme.of(ctx).colorScheme;
          Widget option(String value, String title, String subtitle) {
            final selected = mode == value;
            return ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: Icon(
                selected
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                color: selected ? colors.primary : colors.onSurfaceVariant,
              ),
              title: Text(title),
              subtitle: Text(subtitle),
              onTap: () => set(() {
                mode = value;
                errText = null;
              }),
            );
          }

          return AlertDialog(
            title: Text(isEn ? 'Agent proxy' : 'Agent 代理'),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                option(
                  'auto',
                  isEn ? 'Auto' : '自动',
                  isEn
                      ? 'Follow OS system proxy or shell config on each task'
                      : '每次任务自动读取系统代理或终端配置',
                ),
                option(
                  'none',
                  isEn ? 'Direct (no proxy)' : '不使用代理',
                  isEn ? 'Force agents to connect directly' : '强制直连，不注入任何代理变量',
                ),
                option(
                  'custom',
                  isEn ? 'Custom proxy URL' : '手动指定代理',
                  isEn
                      ? 'Apply a fixed proxy address for this node'
                      : '为当前节点指定固定代理地址',
                ),
                if (mode == 'custom') ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: ctrl,
                    autofocus: true,
                    decoration: InputDecoration(
                      hintText: 'http://127.0.0.1:7890',
                      helperText: isEn
                          ? 'Supports http://, https://, socks5://, socks5h://'
                          : '支持 http://、https://、socks5://、socks5h://',
                      errorText: errText,
                    ),
                    onChanged: (_) {
                      if (errText != null) set(() => errText = null);
                    },
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(S.of(ctx, 'cancel')),
              ),
              FilledButton(
                onPressed: () {
                  if (mode == 'auto') {
                    Navigator.pop(ctx, '');
                    return;
                  }
                  if (mode == 'none') {
                    Navigator.pop(ctx, 'none');
                    return;
                  }
                  final v = ctrl.text.trim();
                  final uri = Uri.tryParse(v);
                  final okScheme = const {
                    'http',
                    'https',
                    'socks5',
                    'socks5h',
                  }.contains(uri?.scheme.toLowerCase());
                  if (uri == null || !okScheme || uri.host.isEmpty) {
                    set(
                      () => errText = isEn
                          ? 'Enter a valid proxy URL (e.g. http://127.0.0.1:7890)'
                          : '请填写有效的代理地址（如 http://127.0.0.1:7890）',
                    );
                    return;
                  }
                  Navigator.pop(ctx, v);
                },
                child: Text(S.of(ctx, 'save')),
              ),
            ],
          );
        },
      ),
    );
    ctrl.dispose();
    if (saved == null || !mounted) return;
    await report(() async {
      await api.updateSettings({'proxy': saved}, node: widget.state.node);
      await load();
    });
  }

  List<Widget> _spaced(List<Widget> items) => [
    for (var i = 0; i < items.length; i++) ...[
      if (i > 0) const SizedBox(height: 14),
      items[i] is ListTile || items[i] is SwitchListTile
          ? SettingsCard(margin: EdgeInsets.zero, children: [items[i]])
          : items[i],
    ],
  ];

  Future<void> upgradeAllDevices() async {
    final sshDevices = devices.where((d) => d['transport'] == 'ssh').toList();
    if (sshDevices.isEmpty || !mounted) return;
    final isEn = Localizations.localeOf(context).languageCode == 'en';
    final names = sshDevices.map((d) => d['name'].toString()).join('、');
    final title = isEn ? 'Upgrade all devices' : '一键更新所有设备';
    final detail = isEn
        ? 'Upgrade ${sshDevices.length} remote server node(s): $names?'
        : '将依次升级以下 ${sshDevices.length} 台远端服务器节点：\n$names';
    if (!await confirm(title, detail) || !mounted) return;

    final controller = StreamController<List<String>>.broadcast();
    final log = <String>[];
    var done = false;

    void emit(String line) {
      log.add(line);
      if (!controller.isClosed) controller.add(List.of(log));
    }

    unawaited(() async {
      var ok = 0;
      var fail = 0;
      for (var i = 0; i < sshDevices.length; i++) {
        final d = sshDevices[i];
        final id = d['id'].toString();
        final name = d['name'].toString();
        emit('[${i + 1}/${sshDevices.length}] $name — ${t('deployStarting')}');
        try {
          await for (final event in api.deployDevice(id)) {
            if (event['event'] == 'done') {
              emit('✓ $name — ${t('deployDone')}');
            } else {
              final txt = tr(
                (event['text'] ?? event['error'] ?? '').toString(),
              );
              if (txt.isNotEmpty) emit('  $txt');
            }
          }
          ok++;
        } catch (e) {
          fail++;
          emit('✗ $name — ${errorText(e)}');
        }
      }
      emit(
        isEn
            ? '\nFinished: $ok succeeded, $fail failed.'
            : '\n全部完成：成功 $ok 台，失败 $fail 台。',
      );
      done = true;
      if (!controller.isClosed) {
        controller.add(List.of(log));
        await controller.close();
      }
    }());

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StreamBuilder<List<String>>(
        stream: controller.stream,
        initialData: log,
        builder: (context, snapshot) {
          final running = !done;
          final lines = snapshot.data ?? const <String>[];
          return PopScope(
            canPop: !running,
            child: AlertDialog(
              title: Text(title),
              scrollable: true,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (running)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: LinearProgressIndicator(),
                    ),
                  SelectableText(
                    lines.join('\n'),
                    style: const TextStyle(fontSize: 13, height: 1.45),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: running ? null : () => Navigator.pop(ctx),
                  child: Text(t('close')),
                ),
              ],
            ),
          );
        },
      ),
    );
    if (mounted) await load();
  }

  List<Widget> serviceInfo(Json cfg) {
    final colors = Theme.of(context).colorScheme;
    final isEn = Localizations.localeOf(context).languageCode == 'en';
    final status = settings['status'] as Map? ?? {};
    final counts = settings['counts'] as Map? ?? {};
    final start = DateTime.tryParse(settings['started_at']?.toString() ?? '');
    final uptime = start == null ? null : DateTime.now().difference(start);
    final address = (cfg['easytier_ip'] as String?)?.isNotEmpty == true
        ? cfg['easytier_ip'] as String
        : api.baseUrl.host;
    final accessUri = Uri(
      scheme: 'http',
      host: address,
      port: cfg['port'] as int? ?? api.baseUrl.port,
    ).toString();
    final version = settings['version']?.toString() ?? '—';
    final activeNodeId = widget.state.node;
    final activeDevice = devices
        .where((d) => d['id']?.toString() == activeNodeId)
        .firstOrNull;
    final nodeLabel = activeNodeId == 'local'
        ? S.of(context, 'thisConsole')
        : (activeDevice?['name']?.toString() ?? activeNodeId);
    final uptimeStr = (uptime != null && !uptime.isNegative)
        ? '${uptime.inHours}:${(uptime.inMinutes % 60).toString().padLeft(2, '0')}'
        : null;

    String buildDiagnostics() => [
      'Rymesh $version',
      'Node: $nodeLabel ($activeNodeId)',
      'Address: $accessUri',
      if (uptimeStr != null) 'Uptime: $uptimeStr',
      if (start != null) 'Started: ${start.toLocal()}',
      if ((cfg['bind_addrs'] as List?)?.isNotEmpty ?? false)
        'Bind: ${(cfg['bind_addrs'] as List).join(', ')}',
      if (status['pid'] != null) 'PID: ${status['pid']}',
      if (status['service'] != null) 'Service: ${status['service']}',
      if (status['unit'] != null) 'Unit: ${status['unit']}',
      if (cfg['data_dir'] != null) 'DataDir: ${cfg['data_dir']}',
      if (cfg['db_path'] != null) 'DB: ${cfg['db_path']}',
      if (cfg['log_dir'] != null) 'LogDir: ${cfg['log_dir']}',
    ].join('\n');

    final div = Divider(
      height: 0.5,
      indent: 16,
      endIndent: 16,
      color: colors.outlineVariant.withValues(alpha: 0.5),
    );

    return [
      SettingsCard(
        margin: EdgeInsets.zero,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: colors.outlineVariant.withValues(alpha: 0.6),
                      width: 0.8,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.06),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: const Text(
                    '>_',
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 22,
                      fontWeight: FontWeight.w900,
                      color: Color(0xFF171718),
                      letterSpacing: -1,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            'Rymesh',
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                ),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: colors.primaryContainer,
                                borderRadius: BorderRadius.circular(99),
                              ),
                              child: Text(
                                version,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: colors.onPrimaryContainer,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Icon(
                            Icons.dns_outlined,
                            size: 14,
                            color: colors.onSurfaceVariant,
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              isEn ? 'Node: $nodeLabel' : '当前节点：$nodeLabel',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      const SizedBox(height: 4),
      SettingsCard(
        margin: EdgeInsets.zero,
        children: [
          _info(t('accessAddress'), accessUri),
          div,
          _info(t('version'), version),
          div,
          ListTile(
            key: const Key('check-app-update'),
            dense: true,
            title: Text(t('checkUpdate')),
            subtitle: _latestRelease == null
                ? null
                : Text(
                    upgradeAvailable(_latestRelease, version)
                        ? '${t('upgradeAvailable')} → $_latestRelease'
                        : t('upToDate'),
                  ),
            trailing: _checkingApp
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.system_update_alt, size: 20),
            onTap: _checkingApp
                ? null
                : () => report(() => checkAppUpdate(version)),
          ),
          if (uptimeStr != null) ...[div, _info(t('uptime'), uptimeStr)],
        ],
      ),
      const SizedBox(height: 4),
      SettingsCard(
        margin: EdgeInsets.zero,
        children: [
          ExpansionTile(
            title: Text(t('runtimeInfo')),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.tonalIcon(
                    onPressed: () async {
                      await Clipboard.setData(
                        ClipboardData(text: buildDiagnostics()),
                      );
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              isEn ? 'Diagnostics copied' : '已复制节点运行诊断信息',
                            ),
                          ),
                        );
                      }
                    },
                    icon: const Icon(Icons.copy_all_outlined, size: 17),
                    label: Text(isEn ? 'Copy diagnostics' : '一键复制诊断信息'),
                  ),
                ),
              ),
              _info(t('startedAt'), start?.toLocal()),
              _info(t('binding'), (cfg['bind_addrs'] as List?)?.join(' · ')),
              _info('PID', status['pid']),
              _info(t('serviceInfo'), status['service']),
              _info(t('unit'), status['unit']),
              _info(t('bootId'), status['boot_id']),
              _info(t('dataDir'), cfg['data_dir']),
              _info(t('database'), cfg['db_path']),
              _info(t('logDir'), cfg['log_dir']),
              _info(
                t('allowedRoots'),
                (cfg['allowed_roots'] as List?)?.join('\n'),
              ),
              for (final entry in counts.entries)
                _info(S.status(context, entry.key.toString()), entry.value),
            ],
          ),
        ],
      ),
    ];
  }

  Widget _info(String label, Object? value) => ListTile(
    dense: true,
    title: Text(label),
    subtitle: SelectableText(value?.toString() ?? '—'),
  );

  Widget _head(String text) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 2, left: 4),
    child: Text(
      text,
      style: Theme.of(context).textTheme.labelMedium
          ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
    ),
  );
}

class _AskDialog extends StatefulWidget {
  const _AskDialog({
    required this.label,
    required this.initial,
    required this.secret,
    required this.note,
    required this.lines,
  });
  final String label, initial;
  final bool secret;
  final String? note;
  final int lines;
  @override
  State<_AskDialog> createState() => _AskDialogState();
}

class _AskDialogState extends State<_AskDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.label),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.note != null) Text(widget.note!),
        TextField(
          controller: _controller,
          obscureText: widget.secret,
          maxLines: widget.lines,
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(S.of(context, 'cancel')),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _controller.text),
        child: Text(S.of(context, 'save')),
      ),
    ],
  );
}

class _QrScanner extends StatefulWidget {
  const _QrScanner();
  @override
  State<_QrScanner> createState() => _QrScannerState();
}

class _QrScannerState extends State<_QrScanner> {
  bool done = false;
  final controller = MobileScannerController(formats: [BarcodeFormat.qrCode]);

  @override
  void dispose() {
    unawaited(controller.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(S.of(context, 'scanQr'))),
    body: MobileScanner(
      controller: controller,
      placeholderBuilder: (_) =>
          const Center(child: CircularProgressIndicator()),
      errorBuilder: (context, error) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(S.of(context, 'scannerUnavailable')),
        ),
      ),
      onDetect: (capture) {
        if (done) return;
        final value = capture.barcodes.firstOrNull?.rawValue;
        if (value != null) {
          done = true;
          Navigator.pop(context, value);
        }
      },
    ),
  );
}
