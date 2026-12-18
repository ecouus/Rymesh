import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';

import '../../api/client.dart';
import '../../ui/strings.dart';
import '../theme.dart';
import '../widgets/chrome.dart';

class TerminalScreen extends StatefulWidget {
  const TerminalScreen({
    super.key,
    required this.api,
    required this.node,
    required this.cwd,
    required this.sessionId,
  });
  final RymeshApi api;
  final String node, cwd, sessionId;

  @override
  State<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends State<TerminalScreen> {
  final terminal = Terminal(maxLines: 5000);
  final controller = TerminalController();
  StreamSubscription<Map<String, dynamic>>? subscription;
  Timer? reconnectTimer;
  String? id;
  int _offset = 0;
  String _sendQueue = '';
  bool _sending = false;
  bool ended = false, ctrl = false, alt = false, fn = false;

  String get prefKey => 'terminal:${widget.node}:${widget.sessionId}';

  @override
  void initState() {
    super.initState();
    terminal.onOutput = (data) {
      if (ended) {
        _reopen();
        return;
      }
      _send(_mods(data));
    };
    terminal.onResize = (w, h, _, _) {
      if (id != null && !ended && w > 0 && h > 0) {
        widget.api
            .terminalResize(id!, w, h, node: widget.node)
            .catchError((_) {});
      }
    };
    _attach();
  }

  Future<void> _attach() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(prefKey);
    if (saved != null && saved.isNotEmpty) {
      id = saved;
      final existing = await widget.api
          .terminalResize(
            saved,
            terminal.viewWidth > 0 ? terminal.viewWidth : 80,
            terminal.viewHeight > 0 ? terminal.viewHeight : 24,
            node: widget.node,
          )
          .then((_) => true)
          .catchError((_) => false);
      if (!mounted) return;
      if (existing) {
        _offset = 0;
        ended = false;
        _stream(saved);
        return;
      }
      await prefs.remove(prefKey);
    }
    await _create();
  }

  Future<void> _create() async {
    try {
      final result = await widget.api.createTerminal(
        widget.cwd,
        terminal.viewWidth > 0 ? terminal.viewWidth : 80,
        terminal.viewHeight > 0 ? terminal.viewHeight : 24,
        node: widget.node,
      );
      if (!mounted) return;
      id = result['id'] as String;
      _offset = 0;
      ended = false;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefKey, id!);
      if (!mounted) return;
      _stream(id!);
      setState(() {});
    } catch (e) {
      if (!mounted) return;
      ended = true;
      terminal.write(
        '\r\n\x1b[31m${S.chat(context, '无法打开终端：%s', '$e')}\x1b[0m\r\n',
      );
      setState(() {});
    }
  }

  Future<void> _reopen() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(prefKey);
    await subscription?.cancel();
    subscription = null;
    id = null;
    terminal.write('\r\n');
    await _create();
  }

  void _stream(String terminalId) {
    reconnectTimer?.cancel();
    subscription?.cancel();
    subscription = widget.api
        .terminalOutput(terminalId, after: _offset, node: widget.node)
        .listen(
          (frame) {
            if (!mounted || id != terminalId) return;
            if (frame['event'] == 'exit') {
              ended = true;
              SharedPreferences.getInstance().then((p) => p.remove(prefKey));
              terminal.write(
                '\r\n\x1b[2m${S.chat(context, '[已退出 · 按任意键重新打开]')}\x1b[0m\r\n',
              );
              setState(() {});
              return;
            }
            final raw = frame['d'] as String? ?? '';
            final bytes = base64Decode(raw);
            if (bytes.isNotEmpty) {
              terminal.write(utf8.decode(bytes, allowMalformed: true));
              _offset = (frame['at'] as num).toInt() + bytes.length;
            }
          },
          onError: (_) => _scheduleReconnect(terminalId),
          onDone: () {
            if (!ended) _scheduleReconnect(terminalId);
          },
        );
  }

  void _scheduleReconnect(String terminalId) {
    if (!mounted || ended || id != terminalId) return;
    reconnectTimer?.cancel();
    reconnectTimer = Timer(const Duration(milliseconds: 1200), () async {
      if (!mounted || ended || id != terminalId) return;
      final alive = await widget.api
          .terminalResize(
            terminalId,
            terminal.viewWidth > 0 ? terminal.viewWidth : 80,
            terminal.viewHeight > 0 ? terminal.viewHeight : 24,
            node: widget.node,
          )
          .then((_) => true)
          .catchError((_) => false);
      if (!mounted || ended || id != terminalId) return;
      if (alive) {
        _stream(terminalId);
      } else {
        terminal.write(
          '\r\n\x1b[2m${S.chat(context, '[终端已结束，已重新打开]')}\x1b[0m\r\n',
        );
        await _reopen();
      }
    });
  }

  String _mods(String data) {
    if (!ctrl && !alt) return data;
    if (ctrl && data.isNotEmpty) {
      final raw = data.codeUnitAt(0);
      final c = raw >= 97 && raw <= 122 ? raw - 32 : raw;
      final control = c >= 64 && c <= 95
          ? c - 64
          : raw == 32
          ? 0
          : raw == 63
          ? 127
          : raw;
      data = String.fromCharCode(control) + data.substring(1);
    }
    if (alt) data = '\x1b$data';
    if (mounted) {
      setState(() {
        ctrl = false;
        alt = false;
      });
    } else {
      ctrl = false;
      alt = false;
    }
    return data;
  }

  Future<void> _send(String text) async {
    _sendQueue += text;
    if (_sending || _sendQueue.isEmpty || id == null) return;
    _sending = true;
    try {
      while (_sendQueue.isNotEmpty && id != null && mounted) {
        final chunk = _sendQueue;
        _sendQueue = '';
        await widget.api.terminalInput(id!, chunk, node: widget.node);
      }
    } catch (_) {
      if (mounted) setState(() => ended = true);
    } finally {
      _sending = false;
    }
  }

  Future<void> _copySelection() async {
    final selection = controller.selection;
    if (selection == null) return;
    final text = terminal.buffer.getText(selection);
    if (text.isNotEmpty) {
      await Clipboard.setData(ClipboardData(text: text));
    }
  }

  Future<void> _pasteClipboard() async {
    final data = await Clipboard.getData('text/plain');
    if (data?.text != null && data!.text!.isNotEmpty) {
      await _send(data.text!);
    }
  }

  Future<void> _end() async {
    final terminalId = id;
    reconnectTimer?.cancel();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(prefKey);
    await subscription?.cancel();
    if (terminalId != null) {
      await widget.api
          .endTerminal(terminalId, node: widget.node)
          .catchError((_) {});
    }
    if (mounted) Navigator.pop(context);
  }

  void _key(String key) {
    if (key == 'Ctrl') {
      setState(() => ctrl = !ctrl);
      return;
    }
    if (key == 'Alt') {
      setState(() => alt = !alt);
      return;
    }
    if (key == 'Fn') {
      setState(() => fn = !fn);
      return;
    }
    const values = <String, String>{
      'Esc': '\x1b',
      'Tab': '\t',
      '↑': '\x1b[A',
      '↓': '\x1b[B',
      '←': '\x1b[D',
      '→': '\x1b[C',
      'F1': '\x1bOP',
      'F2': '\x1bOQ',
      'F3': '\x1bOR',
      'F4': '\x1bOS',
      'F5': '\x1b[15~',
      'F6': '\x1b[17~',
      'F7': '\x1b[18~',
      'F8': '\x1b[19~',
      'F9': '\x1b[20~',
      'F10': '\x1b[21~',
      'F11': '\x1b[23~',
      'F12': '\x1b[24~',
      'Home': '\x1b[H',
      'End': '\x1b[F',
      'PgUp': '\x1b[5~',
      'PgDn': '\x1b[6~',
    };
    _send(_mods(values[key] ?? key));
  }

  @visibleForTesting
  bool get isReady => id != null && !ended;

  @visibleForTesting
  Future<void> sendForTest(String text) => _send(text);

  @visibleForTesting
  String get bufferText {
    final lines = <String>[];
    for (var i = 0; i < terminal.buffer.lines.length; i++) {
      lines.add(terminal.buffer.lines[i].getText());
    }
    return lines.join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    final head = ['Esc', 'Tab', 'Ctrl', 'Alt', 'Fn'];
    final keys = fn
        ? [
            ...head,
            ...List.generate(12, (i) => 'F${i + 1}'),
            'Home',
            'End',
            'PgUp',
            'PgDn',
          ]
        : [...head, '↑', '↓', '←', '→', '|', '/', '~', '-'];
    final scheme = Theme.of(c).colorScheme;
    return Scaffold(
      appBar: AppBar(
        leading: const HeaderBack(),
        title: Text(S.chat(c, '终端')),
        actions: [
          HeaderButton(
            tooltip: S.chat(c, '复制'),
            onPressed: _copySelection,
            icon: const Icon(Icons.copy_outlined),
          ),
          HeaderButton(
            tooltip: S.chat(c, '粘贴'),
            onPressed: _pasteClipboard,
            icon: const Icon(Icons.paste_outlined),
          ),
          HeaderButton(
            key: const Key('end-terminal-button'),
            tooltip: S.chat(c, '结束终端'),
            onPressed: _end,
            icon: const Icon(Icons.stop_circle_outlined),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                widget.cwd,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(c).textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurface.withValues(alpha: .65)),
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(RymeshTheme.groupRadius),
                child: TerminalView(
                  terminal,
                  controller: controller,
                  autofocus: true,
                  padding: const EdgeInsets.all(8),
                  textStyle: const TerminalStyle(fontSize: 13),
                  onSecondaryTapDown: (_, _) => _pasteClipboard(),
                ),
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                children: [
                  for (final key in keys)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 2,
                        vertical: 4,
                      ),
                      child:
                          (key == 'Ctrl' && ctrl) ||
                              (key == 'Alt' && alt) ||
                              (key == 'Fn' && fn)
                          ? FilledButton.tonal(
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(44, 34),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                ),
                              ),
                              onPressed: () => _key(key),
                              child: Text(key),
                            )
                          : OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(44, 34),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                ),
                              ),
                              onPressed: () => _key(key),
                              child: Text(key),
                            ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    reconnectTimer?.cancel();
    subscription?.cancel();
    controller.dispose();
    super.dispose();
  }
}
