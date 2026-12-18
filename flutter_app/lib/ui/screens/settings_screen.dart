import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../api/client.dart';
import '../../api/models.dart';
import '../../state/app_state.dart';
import '../strings.dart';
import '../theme.dart';
import '../widgets/chrome.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.state, this.scanQrCode});
  final AppState state;
  final Future<String?> Function(String code)? scanQrCode;
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Json settings = {};
  Json inventory = {};
  List<Json> get detected =>
      (inventory['detected'] as List? ?? []).cast<Json>();
  List<Json> devices = [], keys = [], hosts = [];
  bool loading = true;
  String? failure;
  RymeshApi get api => widget.state.api!;
  String t(String key) => S.of(context, key);

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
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
      if (!mounted) return;
      setState(() {
        settings = values[0] as Json;
        devices = (values[1] as List<Device>).map((d) => d.raw).toList();
        inventory = values[2] as Json;
        keys = (inventory['keys'] as List? ?? []).cast<Json>();
        hosts = values[3] as List<Json>;
        loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          failure = errorText(e);
          loading = false;
        });
      }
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
  }) async {
    final c = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(label),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (note != null) Text(note),
            TextField(controller: c, obscureText: secret, maxLines: lines),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(S.of(ctx, 'cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, c.text),
            child: Text(S.of(ctx, 'save')),
          ),
        ],
      ),
    );
  }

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
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(t(device == null ? 'addServer' : 'edit')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: name,
                  decoration: InputDecoration(labelText: t('name')),
                ),
                if (!direct) ...[
                  TextField(
                    controller: address,
                    decoration: InputDecoration(labelText: t('host')),
                  ),
                  TextField(
                    controller: user,
                    decoration: InputDecoration(labelText: t('username')),
                  ),
                  TextField(
                    controller: port,
                    decoration: InputDecoration(labelText: t('port')),
                  ),
                  ExpansionTile(
                    title: Text(t('advanced')),
                    children: [
                      TextField(
                        controller: remotePort,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(labelText: t('nodePort')),
                      ),
                    ],
                  ),
                  SwitchListTile(
                    title: Text(t('usePassword')),
                    value: usePassword,
                    onChanged: (v) => set(() => usePassword = v),
                  ),
                  if (usePassword)
                    TextField(
                      controller: password,
                      obscureText: true,
                      decoration: InputDecoration(labelText: t('password')),
                    ),
                  ...[
                    DropdownButtonFormField<String>(
                      key: ValueKey((keyId, keyPath, useAgent)),
                      initialValue: useAgent
                          ? 'agent'
                          : keyId != null
                          ? 'id:$keyId'
                          : keyPath,
                      isExpanded: true,
                      decoration: InputDecoration(labelText: t('keys')),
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
                                  k['path'] == keyPath && k['imported'] != true,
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
                            (file?['encrypted'] == true && imported == null)) {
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
                          keyPath = useAgent || keyId != null ? '' : choice;
                        });
                      }),
                    ),
                    TextButton(
                      onPressed: () async {
                        final label = await ask(t('generateKey'));
                        if (label == null || !ctx.mounted) return;
                        await report(() async {
                          final response = await api.generateSshKey(label);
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
                      child: Text(t('generateKey')),
                    ),
                  ],
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(S.of(ctx, 'cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(S.of(ctx, device == null ? 'create' : 'save')),
            ),
          ],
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
    final stream = api.deployDevice(id).map((event) {
      final line = event['event'] == 'done'
          ? t('deployDone')
          : tr((event['text'] ?? event['error'] ?? '').toString());
      log.add(line);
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
              content: SelectableText(
                [
                  ...log,
                  if (snapshot.hasError) errorText(snapshot.error!),
                ].join('\n'),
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

  Future<void> manageKeys() async {
    final inventory = await api.sshKeyInventory();
    final list = inventory['keys'] as List? ?? const [];
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              title: Text(t('keys')),
              trailing: IconButton(
                icon: const Icon(Icons.add),
                onPressed: () async {
                  final n = await ask(t('generateKey'));
                  if (n != null) {
                    await api.generateSshKey(n);
                    if (ctx.mounted) Navigator.pop(ctx);
                    await manageKeys();
                  }
                },
              ),
            ),
            for (final k in list)
              ListTile(
                title: Text(k['name'].toString()),
                subtitle: Text(
                  [k['type'], k['fingerprint']].whereType<String>().join(' · '),
                ),
                onTap: () => report(() async {
                  final changed = await keyDetails(k as Json);
                  if (changed && ctx.mounted) {
                    Navigator.pop(ctx);
                    await manageKeys();
                  }
                }),
              ),
            for (final key in (inventory['detected'] as List? ?? const []))
              if (key['imported'] != true)
                ListTile(
                  title: Text(key['name'].toString()),
                  subtitle: Text(
                    [
                      key['fingerprint'],
                      if (key['encrypted'] == true) t('keyPassphrase'),
                    ].whereType<String>().join(' · '),
                  ),
                  trailing: IconButton(
                    tooltip: t('importKey'),
                    icon: const Icon(Icons.download),
                    onPressed: () => report(() async {
                      if (await importKey(key as Json) == null) return;
                      if (!ctx.mounted) return;
                      Navigator.pop(ctx);
                      await manageKeys();
                    }),
                  ),
                ),
          ],
        ),
      ),
    );
    await load();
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
    await importBundle(utf8.decode(file.files.single.bytes!));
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
    final updates = await api.agentUpdates(node: node);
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
    changes.dispose();
    super.dispose();
  }

  Json get cfg => (settings['config'] as Map?)?.cast<String, dynamic>() ?? {};

  Widget _grouped(Widget child) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final rowShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(RymeshTheme.groupRadius),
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

  Widget _shell(String title, List<Widget> Function() children) => _grouped(
    Scaffold(
      appBar: AppBar(
        leading: const HeaderBack(),
        title: Text(title),
        actions: [
          HeaderButton(onPressed: load, icon: const Icon(Icons.refresh)),
          const SizedBox(width: 8),
        ],
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : failure != null
          ? Center(
              child: TextButton(onPressed: load, child: Text(failure!)),
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: _spaced(children()),
            ),
    ),
  );

  @override
  Widget build(BuildContext context) => _shell(t('settings'), () {
    final agentCount = (settings['agents'] as List? ?? const []).length;
    final mode = widget.state.themeMode;
    return [
      GroupCard(
        margin: EdgeInsets.zero,
        children: [
          _categoryRow(
            Icons.dns_outlined,
            t('devices'),
            '${devices.length}',
            'devices',
          ),
          _categoryRow(
            Icons.vpn_key_outlined,
            t('keys'),
            '${keys.length}',
            'keys',
          ),
          _categoryRow(
            Icons.swap_horiz,
            t('migration'),
            '${t('exportDevices')} · ${t('importDevices')}',
            'migration',
          ),
          _categoryRow(
            Icons.palette_outlined,
            t('interface'),
            '${t(switch (mode) {
              ThemeMode.system => 'automatic',
              ThemeMode.light => 'light',
              _ => 'dark',
            })} · ${(api.language.isEmpty ? t('system') : (api.language == 'zh' ? '中文' : 'English'))}',
            'interface',
          ),
          _categoryRow(
            Icons.smart_toy_outlined,
            t('agents'),
            '$agentCount',
            'agents',
          ),
          _categoryRow(
            Icons.tune,
            t('general'),
            cfg['default_cwd']?.toString() ?? '',
            'general',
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
  });

  Widget _categoryRow(
    IconData icon,
    String title,
    String subtitle,
    String page, {
    bool last = false,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      children: [
        InkWell(
          key: Key('settings-category-$page'),
          onTap: () => Navigator.push<void>(
            context,
            MaterialPageRoute(
              builder: (_) => ValueListenableBuilder<int>(
                valueListenable: changes,
                builder: (_, _, _) => _shell(title, () => _pageChildren(page)),
              ),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: colors.surfaceContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, size: 20, color: colors.onSurfaceVariant),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      if (subtitle.isNotEmpty)
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: colors.onSurfaceVariant),
                        ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, color: colors.onSurfaceVariant),
              ],
            ),
          ),
        ),
        if (!last)
          Divider(height: .5, indent: 62, color: colors.outlineVariant),
      ],
    );
  }

  List<Widget> _pageChildren(String page) {
    return switch (page) {
      'devices' => [
        if (devices.isEmpty) ListTile(title: Text(S.of(context, 'noDevices'))),
        for (final d in devices)
          Card(
            child: ListTile(
              title: Text(d['name'].toString()),
              subtitle: Text(
                '${d['ssh_user'] ?? ''}@${d['ssh_host'] ?? ''} · ${d['fingerprint'] ?? ''}',
              ),
              trailing: PopupMenuButton<String>(
                onSelected: (v) {
                  if (v == 'deploy') report(() => deviceFlow(d));
                  if (v == 'edit') addDevice(null, d);
                  if (v == 'delete') {
                    report(() async {
                      if (await confirm(t('delete'), d['name'].toString())) {
                        await api.deleteDevice(d['id'].toString());
                        await load();
                      }
                    });
                  }
                },
                itemBuilder: (_) => [
                  if (d['transport'] == 'ssh')
                    PopupMenuItem(value: 'deploy', child: Text(t('deploy'))),
                  PopupMenuItem(
                    value: 'edit',
                    child: Text(S.of(context, 'edit')),
                  ),
                  PopupMenuItem(value: 'delete', child: Text(t('delete'))),
                ],
              ),
            ),
          ),
        FilledButton.icon(
          onPressed: addDevice,
          icon: const Icon(Icons.add),
          label: Text(t('addServer')),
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
      ],
      'keys' => [
        OutlinedButton(
          onPressed: () => report(manageKeys),
          child: Text(t('keys')),
        ),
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
      ],
      'agents' => [
        for (final agent in (settings['agents'] as List? ?? const []))
          ExpansionTile(
            title: Text((agent['label'] ?? agent['name']).toString()),
            subtitle: Text(
              [
                agent['version'],
                t(
                  agent['available'] != true
                      ? 'unavailable'
                      : agent['authenticated'] == true
                      ? 'available'
                      : 'unauthenticated',
                ),
              ].whereType<String>().join(' · '),
            ),
            children: [
              ListTile(
                title: Text((agent['binary'] ?? '').toString()),
                subtitle: Text(
                  S.tr(
                    context,
                    (agent['auth_detail'] ?? agent['error'] ?? '').toString(),
                  ),
                ),
              ),
              _info(
                t('resumeSessions'),
                t(
                  agent['supports_resume'] == true
                      ? 'available'
                      : 'unavailable',
                ),
              ),
              _info(
                t('webApprovals'),
                t(
                  agent['supports_permissions'] == true
                      ? 'available'
                      : 'unavailable',
                ),
              ),
              if (agent['permission_detail'] is String &&
                  (agent['permission_detail'] as String).isNotEmpty)
                SelectableText(tr(agent['permission_detail'] as String)),
              ListTile(
                title: Text(t('checkUpdate')),
                onTap: () => report(() => checkUpdate(agent['name'] as String)),
              ),
              ListTile(
                title: Text(t('restartAgent')),
                onTap: () => report(() async {
                  if (!await confirm(t('restartAgent'), t('restartDetail'))) {
                    return;
                  }
                  await api.maintainAgent(
                    agent['name'] as String,
                    node: widget.state.node,
                    restart: true,
                  );
                  if (mounted) await load();
                }),
              ),
            ],
          ),
      ],
      'general' => [
        ListTile(
          title: Text(t('defaultDirectory')),
          subtitle: Text(cfg['default_cwd']?.toString() ?? ''),
          onTap: () async {
            final v = await ask(
              t('defaultDirectory'),
              initial: cfg['default_cwd']?.toString() ?? '',
            );
            if (v != null) {
              await report(() async {
                await api.updateSettings({
                  'default_cwd': v,
                }, node: widget.state.node);
                await load();
              });
            }
          },
        ),
        ListTile(
          title: Text(t('concurrency')),
          subtitle: Text(cfg['max_concurrent']?.toString() ?? '4'),
          onTap: () async {
            final v = await ask(
              t('concurrency'),
              initial: cfg['max_concurrent']?.toString() ?? '4',
            );
            if (v != null) {
              await report(() async {
                final maximum = int.tryParse(v);
                if (maximum == null || maximum < 1 || maximum > 32) {
                  throw FormatException(t('invalidConcurrency'));
                }
                await api.updateSettings({
                  'max_concurrent': maximum,
                }, node: widget.state.node);
                await load();
              });
            }
          },
        ),
      ],
      _ => serviceInfo(cfg),
    };
  }

  List<Widget> _spaced(List<Widget> items) => [
    for (var i = 0; i < items.length; i++) ...[
      if (i > 0) const SizedBox(height: 6),
      items[i],
    ],
  ];

  List<Widget> serviceInfo(Json cfg) {
    final status = settings['status'] as Map? ?? {};
    final counts = settings['counts'] as Map? ?? {};
    final start = DateTime.tryParse(settings['started_at']?.toString() ?? '');
    final uptime = start == null ? null : DateTime.now().difference(start);
    final address = (cfg['easytier_ip'] as String?)?.isNotEmpty == true
        ? cfg['easytier_ip'] as String
        : api.baseUrl.host;
    return [
      _info(
        t('accessAddress'),
        Uri(
          scheme: 'http',
          host: address,
          port: cfg['port'] as int? ?? api.baseUrl.port,
        ),
      ),
      _info(t('version'), settings['version']),
      if (uptime != null && !uptime.isNegative)
        _info(
          t('uptime'),
          '${uptime.inHours}:${(uptime.inMinutes % 60).toString().padLeft(2, '0')}',
        ),
      ExpansionTile(
        title: Text(t('runtimeInfo')),
        children: [
          _info(t('startedAt'), start?.toLocal()),
          _info(t('binding'), (cfg['bind_addrs'] as List?)?.join(' · ')),
          _info('PID', status['pid']),
          _info(t('serviceInfo'), status['service']),
          _info(t('unit'), status['unit']),
          _info(t('bootId'), status['boot_id']),
          _info(t('dataDir'), cfg['data_dir']),
          _info(t('database'), cfg['db_path']),
          _info(t('logDir'), cfg['log_dir']),
          _info(t('allowedRoots'), (cfg['allowed_roots'] as List?)?.join('\n')),
          for (final entry in counts.entries)
            _info(S.status(context, entry.key.toString()), entry.value),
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
