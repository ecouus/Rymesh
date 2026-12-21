import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:markdown/markdown.dart' as markdown;

import '../theme.dart';
import '../widgets/chrome.dart';
import '../widgets/motion.dart';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../api/client.dart';
import '../../api/models.dart';
import '../../state/transcript.dart';
import '../strings.dart';
import '../widgets/event_tile.dart';
import '../widgets/machine_stats.dart';
import 'terminal_screen.dart';
import 'files_screen.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.api,
    required this.session,
    required this.node,
    this.nodeOnline = true,
    required this.profile,
    this.preferredProfile,
    this.preferredModel,
    this.agentLabel,
    this.initialPermissionId,
    this.initialRecentSessions = const [],
  });

  /// A new, empty conversation for [agent]. Nothing is created on the server
  /// until the first message is sent.
  ChatScreen.draft({
    super.key,
    required this.api,
    required String agent,
    required String cwd,
    required this.node,
    this.nodeOnline = true,
    required this.profile,
    this.preferredProfile,
    this.preferredModel,
    this.agentLabel,
    this.initialRecentSessions = const [],
  }) : session = Session('', agent, cwd, '', '', '', '', const {}),
       initialPermissionId = null;

  final RymeshApi api;
  final Session session;
  final String node, profile;
  final bool nodeOnline;
  final String? preferredProfile;
  final String? preferredModel;
  final String? agentLabel;
  final String? initialPermissionId;
  final List<Session> initialRecentSessions;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  static const _speech = MethodChannel('dev.rymesh.app/speech');
  static const _voice = MethodChannel('dev.rymesh.app/voice');
  static _ChatScreenState? _activeVoiceOwner;
  String? _speechRequest;
  int? _speakingSeq;
  bool voiceListening = false;
  String _voicePrefix = '';
  bool _keyboardWasVisible = false;
  double _maxKeyboardInset = 0;
  final input = TextEditingController();
  final inputFocus = FocusNode();
  final scroll = ScrollController();
  final events = <ConversationEvent>[];
  final attachments = <(String name, String path)>[];
  bool inputFocused = false;
  bool uploading = false;
  StreamSubscription<ConversationEvent>? sub;
  Timer? _nodeStatusTimer;
  late bool _nodeOnline = widget.nodeOnline;
  SessionActivity activity = const SessionActivity();
  List<Json> permissions = [];
  List<Json> slashCommands = [];
  bool _commandsLoaded = false;
  List<Json> modelChoices = [];
  late List<Session> recentDraftSessions = widget.initialRecentSessions;
  Json sessionSettings = {};
  String selectedProfile = '';
  final Map<String, Set<int>> questionChoices = {};
  final Map<String, TextEditingController> questionText = {};
  String? pendingPermissionId;
  String? pendingDecision;
  final Set<String> _expandedPermissionCommands = {};
  final TextEditingController decisionReason = TextEditingController();
  late Session session = widget.session;
  bool loading = true, sending = false, stopping = false;
  bool hasMoreHistory = false, loadingOlder = false;
  bool _showScrollToBottom = false;
  int _anchorSeq = 0;
  static const Key _centerSliverKey = ValueKey('chat-center-sliver');
  final GlobalKey _viewportKey = GlobalKey();
  final GlobalKey _latestTurnKey = GlobalKey();
  bool get isDraft => session.id.isEmpty;
  late String draftCwd = widget.session.cwd;
  String get cwd => isDraft ? draftCwd : session.cwd;
  Object? failure;
  String get agent => widget.agentLabel ?? session.agent;
  String get profile =>
      selectedProfile.isEmpty ? widget.profile : selectedProfile;

  String title(BuildContext context) {
    const prefix = '新会话 · ';
    if (session.title.startsWith(prefix)) {
      return S.chat(
        context,
        '新会话 · %s',
        session.title.substring(prefix.length),
      );
    }
    return session.title.isEmpty ? agent : session.title;
  }

  late final MachineStatsController stats = MachineStatsController(
    api: widget.api,
    node: widget.node,
  );

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      stats.setForeground(state == AppLifecycleState.resumed);

  @override
  void initState() {
    super.initState();
    _nodeStatusTimer = Timer.periodic(const Duration(seconds: 15), (_) async {
      try {
        final listing = await widget.api.nodes(fast: false);
        final online =
            listing.nodes
                .where((item) => item.id == widget.node)
                .firstOrNull
                ?.online ??
            false;
        if (mounted && online != _nodeOnline) {
          setState(() => _nodeOnline = online);
        }
      } catch (_) {
        if (mounted && _nodeOnline) setState(() => _nodeOnline = false);
      }
    });
    WidgetsBinding.instance.addObserver(this);
    selectedProfile = widget.preferredProfile ?? '';
    if ((widget.preferredModel?.isNotEmpty ?? false) && isDraft) {
      sessionSettings['model'] = widget.preferredModel;
    }
    inputFocus.addListener(() {
      if (mounted && inputFocused != inputFocus.hasFocus) {
        setState(() => inputFocused = inputFocus.hasFocus);
      }
    });
    input.addListener(() {
      if (mounted) {
        if (input.text.startsWith('/') && !_commandsLoaded) {
          unawaited(_ensureSlashCommands());
        }
        setState(() {});
      }
    });
    scroll.addListener(_onScroll);
    _activeVoiceOwner = this;
    _voice.setMethodCallHandler(_handleVoiceEvent);
    if (isDraft) {
      loading = false;
      _loadDraftRecents();
    } else {
      load();
    }
  }

  Future<void> _loadDraftRecents() async {
    try {
      final data = await widget.api.bootstrap(node: widget.node);
      if (!mounted || !isDraft) return;
      final list = data.sessions.where((x) => x.agent == session.agent).toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      setState(() {
        recentDraftSessions = list.take(3).toList();
      });
    } catch (_) {
      // Ignore silently on draft screen if offline or mocked.
    }
  }

  void _onScroll() {
    if (scroll.hasClients) {
      final distFromBottom =
          scroll.position.maxScrollExtent - scroll.position.pixels;
      final show = !isDraft && !loading && distFromBottom > 180;
      if (show != _showScrollToBottom) {
        setState(() => _showScrollToBottom = show);
      }
    }
    if (!hasMoreHistory || loadingOlder || loading || isDraft) return;
    if (scroll.hasClients &&
        scroll.position.pixels <= scroll.position.minScrollExtent + 320) {
      unawaited(_loadOlder());
    }
  }

  void _jumpToBottom() {
    if (!scroll.hasClients) return;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients) return;
      if (scroll.position.pixels < scroll.position.maxScrollExtent) {
        scroll.jumpTo(scroll.position.maxScrollExtent);
      }
      if (_showScrollToBottom) {
        setState(() => _showScrollToBottom = false);
      }
    });
  }

  /// Auto-scrolls down while AI is replying, but stops once the latest user
  /// prompt reaches the top of the chat viewport.
  void _scrollForReply() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients) return;
      final viewportBox =
          _viewportKey.currentContext?.findRenderObject() as RenderBox?;
      final turnBox =
          _latestTurnKey.currentContext?.findRenderObject() as RenderBox?;
      if (viewportBox == null ||
          turnBox == null ||
          !viewportBox.attached ||
          !turnBox.attached) {
        scroll.jumpTo(scroll.position.maxScrollExtent);
        return;
      }
      const topPadding = 12.0;
      final viewportTop = viewportBox.localToGlobal(Offset.zero).dy;
      final turnTop = turnBox.localToGlobal(Offset.zero).dy;
      final allowedDown = (turnTop - (viewportTop + topPadding)).clamp(
        0.0,
        double.infinity,
      );
      if (allowedDown > 0.5) {
        final target = (scroll.position.pixels + allowedDown).clamp(
          scroll.position.minScrollExtent,
          scroll.position.maxScrollExtent,
        );
        if (target > scroll.position.pixels) {
          scroll.jumpTo(target);
        }
      }
      final distFromBottom =
          scroll.position.maxScrollExtent - scroll.position.pixels;
      final show = !isDraft && !loading && distFromBottom > 180;
      if (show != _showScrollToBottom) {
        setState(() => _showScrollToBottom = show);
      }
    });
  }

  Future<void> _loadOlder() async {
    if (loadingOlder || !hasMoreHistory || events.isEmpty || isDraft) return;
    final firstSeq = events.first.seq;
    setState(() => loadingOlder = true);
    try {
      final page = await widget.api.eventsPage(
        session.id,
        before: firstSeq,
        turns: 15,
        limit: 500,
        node: widget.node,
      );
      if (!mounted) return;
      final seen = events.map((e) => e.seq).toSet();
      final older = page.events.where((e) => !seen.contains(e.seq)).toList();
      setState(() {
        if (older.isNotEmpty) {
          events.insertAll(0, older);
        }
        hasMoreHistory = page.hasMore && older.isNotEmpty;
        loadingOlder = false;
      });
    } catch (_) {
      if (mounted) setState(() => loadingOlder = false);
    }
  }

  void _openDraftRecent(Session picked) {
    sub?.cancel();
    setState(() {
      session = picked;
      recentDraftSessions = const [];
      events.clear();
      hasMoreHistory = false;
      loadingOlder = false;
      _showScrollToBottom = false;
      _anchorSeq = 0;
      loading = true;
      failure = null;
    });
    load();
  }

  Future<void> load() async {
    final api = widget.api;
    final node = widget.node;
    if (!loading) {
      setState(() {
        loading = true;
        failure = null;
      });
    }
    try {
      final (detail, page) = await (
        api.sessionDetail(session.id, node: node),
        api.eventsPage(
          session.id,
          tail: true,
          turns: 10,
          limit: 400,
          node: node,
        ),
      ).wait;
      final initial = page.events;
      final persistedPermissions = await api.permissions(
        node: node,
        sessionId: session.id,
      );
      if (!mounted) return;
      setState(() {
        session = detail.session;
        activity = detail.activity;
        permissions = persistedPermissions.isEmpty
            ? detail.activity.pendingPermissions
            : persistedPermissions;
        sessionSettings = Json.from(detail.rawSettings);
        events.addAll(initial);
        _anchorSeq = initial.firstOrNull?.seq ?? 0;
        hasMoreHistory = page.hasMore;
        _showScrollToBottom = false;
        loading = false;
      });
      scrollToEnd();
      sub = api
          .watch(
            session.id,
            after: initial.lastOrNull?.seq ?? 0,
            node: node,
            onTasks: (frame) {
              if (mounted) {
                setState(() {
                  activity = SessionActivity.fromJson(frame);
                  permissions = activity.pendingPermissions;
                });
              }
            },
          )
          .listen((event) {
            if (!mounted || (events.lastOrNull?.seq ?? 0) >= event.seq) return;
            final follow =
                !scroll.hasClients || scroll.position.extentAfter < 100;
            setState(() {
              events.add(event);
              if (event.kind == 'permission') {
                final permission = Map<String, dynamic>.from(event.payload);
                permission['id'] ??= permission['permission_id'];
                permission['status'] ??= 'pending';
                if (!permissions.any((p) => p['id'] == permission['id'])) {
                  permissions.add(permission);
                }
              } else if (event.kind == 'permission_result') {
                permissions.removeWhere(
                  (p) => p['id'] == event.payload['permission_id'],
                );
              }
            });
            if (event.kind == 'user') {
              scrollToEnd();
            } else if (follow) {
              _scrollForReply();
            } else {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted || !scroll.hasClients) return;
                final dist =
                    scroll.position.maxScrollExtent - scroll.position.pixels;
                final show = !isDraft && !loading && dist > 180;
                if (show != _showScrollToBottom) {
                  setState(() => _showScrollToBottom = show);
                }
              });
            }
          });
    } catch (error) {
      if (mounted) {
        setState(() {
          failure = error;
          loading = false;
        });
      }
    }
  }

  void scrollToEnd() {
    void jump() {
      if (!mounted || !scroll.hasClients) return;
      scroll.jumpTo(scroll.position.maxScrollExtent);
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      jump();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        jump();
      });
    });
    Future<void>.delayed(const Duration(milliseconds: 180), jump);
  }

  Future<Object?> loadField(int seq, String field) async =>
      (await widget.api.event(
        session.id,
        seq,
        node: widget.node,
      )).payload[field];

  Future<Json> loadFull(int seq) =>
      widget.api.eventFull(session.id, seq, node: widget.node);

  void showMessage(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> send() async {
    final active = activity.activeTask;
    if (active != null) return; // Block sending until current reply completes
    final rawText = input.text.trim();
    if ((rawText.isEmpty && attachments.isEmpty) ||
        sending ||
        loading ||
        failure != null) {
      return;
    }
    if (attachments.isEmpty && await _handleClientSlashCommand(rawText)) {
      return;
    }
    final attachedPaths = [for (final a in attachments) '@${a.$2}'].join(' ');
    final value = attachedPaths.isEmpty
        ? rawText
        : rawText.isEmpty
        ? attachedPaths
        : '$attachedPaths\n$rawText';
    final prevAttachments = [...attachments];
    setState(() {
      sending = true;
      attachments.clear();
    });
    input.clear();
    try {
      if (isDraft) {
        final created = await widget.api.createSession(
          agent: session.agent,
          cwd: draftCwd,
          node: widget.node,
        );
        if (sessionSettings.isNotEmpty) {
          await widget.api.saveSessionSettings(
            created.id,
            sessionSettings,
            node: widget.node,
          );
        }
        if (!mounted) return;
        setState(() {
          session = created;
          loading = true;
        });
        await load();
        if (!mounted || failure != null) return;
      }
      final task = await _enqueueMessage(value);
      if (mounted) {
        if (task.raw['_session'] is Map) {
          _openDraftRecent(
            Session.fromJson(Json.from(task.raw['_session'] as Map)),
          );
        } else {
          scrollToEnd();
        }
      }
    } catch (error) {
      if (mounted) {
        if (input.text.isEmpty) input.text = rawText;
        if (attachments.isEmpty) attachments.addAll(prevAttachments);
        showMessage(S.chat(context, '$error'));
      }
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Future<Task> _enqueueMessage(String text) =>
      widget.api.send(session.id, text, profile: profile, node: widget.node);

  bool get _canRegenerate =>
      !isDraft &&
      session.readOnly.isEmpty &&
      !sending &&
      !loading &&
      failure == null &&
      activity.activeTask == null;

  Future<void> _regenerate(ConversationEvent prompt) async {
    if (!_canRegenerate) return;
    setState(() => sending = true);
    try {
      final displayed = prompt.payload['text'];
      final text = displayed is Map && displayed['__clipped'] == true
          ? await loadField(prompt.seq, 'text')
          : displayed;
      if (!mounted || activity.activeTask != null) return;
      if (text is! String || text.trim().isEmpty) {
        showMessage(S.chat(context, '找不到原消息'));
        return;
      }
      final snapshot = activity;
      final task = await _enqueueMessage(text);
      if (!mounted) return;
      // A task frame may have arrived before the POST response.
      if (identical(activity, snapshot) && task.id.isNotEmpty) {
        setState(
          () => activity = SessionActivity(
            tasks: [task],
            permissions: activity.permissions,
          ),
        );
      }
      scrollToEnd();
    } catch (error) {
      if (mounted) showMessage(S.chat(context, '$error'));
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Future<void> _readAloud(int seq, String text) async {
    if (_speakingSeq == seq) {
      await _stopSpeech();
      return;
    }
    final document = markdown.Document(
      extensionSet: markdown.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
    );
    final spoken = document
        .parseLines(const LineSplitter().convert(text))
        .map((node) => _speechText(node).trim())
        .where((block) => block.isNotEmpty)
        .join('\n\n');
    if (spoken.isEmpty) return;
    final request = '${DateTime.now().microsecondsSinceEpoch}-$seq';
    final locale = Localizations.localeOf(context).toLanguageTag();
    setState(() {
      _speechRequest = request;
      _speakingSeq = seq;
    });
    try {
      await _speech.invokeMethod<void>('speak', {
        'id': request,
        'text': spoken,
        'locale': locale,
      });
    } on PlatformException {
      if (mounted && _speechRequest == request) {
        showMessage(S.chat(context, '无法朗读，请检查系统语音设置'));
      }
    } on MissingPluginException {
      if (mounted && _speechRequest == request) {
        showMessage(S.chat(context, '无法朗读，请检查系统语音设置'));
      }
    } finally {
      if (mounted && _speechRequest == request) {
        setState(() {
          _speechRequest = null;
          _speakingSeq = null;
        });
      }
    }
  }

  String _speechText(markdown.Node node) {
    if (node is! markdown.Element) return node.textContent;
    final text = node.children?.map(_speechText).join() ?? '';
    return switch (node.tag) {
      'img' => node.attributes['alt'] ?? '',
      'br' || 'hr' => '\n',
      'td' || 'th' => '$text, ',
      'li' || 'p' || 'tr' => '$text\n',
      _ => text,
    };
  }

  Future<void> _stopSpeech() async {
    final request = _speechRequest;
    if (request == null) return;
    try {
      await _speech.invokeMethod<void>('stop', {'id': request});
    } on PlatformException {
      if (mounted) showMessage(S.chat(context, '无法停止朗读'));
    } on MissingPluginException {
      // This platform has no speech engine to stop.
    }
  }

  Future<void> pickAttachment(FileType type) async {
    final picked = await FilePicker.platform.pickFiles(
      type: type,
      withData: true,
    );
    final file = picked?.files.firstOrNull;
    if (file == null || !mounted) return;
    final bytes =
        file.bytes ??
        (file.path != null ? await File(file.path!).readAsBytes() : null);
    if (bytes == null || !mounted) return;
    setState(() => uploading = true);
    try {
      final targetDir = cwd.isEmpty ? '~' : cwd;
      final res = await widget.api.uploadFile(
        targetDir,
        file.name,
        bytes,
        node: widget.node,
      );
      if (!mounted) return;
      final remotePath =
          res['path']?.toString() ??
          (targetDir == '/' ? '/${file.name}' : '$targetDir/${file.name}');
      setState(() => attachments.add((file.name, remotePath)));
    } catch (e) {
      if (mounted) showMessage('$e');
    } finally {
      if (mounted) setState(() => uploading = false);
    }
  }

  Future<void> showUploadMenu() async {
    final choice = await showModalBottomSheet<FileType>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.image_outlined),
                title: Text(S.chat(ctx, '上传图片')),
                onTap: () => Navigator.pop(ctx, FileType.image),
              ),
              ListTile(
                leading: const Icon(Icons.attach_file),
                title: Text(S.chat(ctx, '上传文件')),
                onTap: () => Navigator.pop(ctx, FileType.any),
              ),
            ],
          ),
        ),
      ),
    );
    if (choice != null && mounted) await pickAttachment(choice);
  }

  Future<void> openAgentDetails() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => _AgentDetailScreen(
          api: widget.api,
          node: widget.node,
          agentName: session.agent,
          agentLabel: agent,
          getModel: () => sessionSettings['model']?.toString() ?? '',
          getProfile: () => profile,
          onPickModel: chooseModel,
          onPickProfile: chooseProfile,
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> stop(Task task) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(S.chat(c, '停止任务？')),
        content: Text(S.chat(c, '将向 Agent 发送终止信号，正在执行的命令可能被中断。排在后面的消息会继续执行。')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(S.of(c, 'cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(S.chat(c, '停止')),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || activity.activeTask?.id != task.id) {
      return;
    }
    setState(() => stopping = true);
    try {
      await widget.api.cancelTask(task.id, node: widget.node);
      if (mounted) showMessage(S.chat(context, '正在停止…'));
    } catch (error) {
      if (mounted) showMessage(S.chat(context, '$error'));
    } finally {
      if (mounted) setState(() => stopping = false);
    }
  }

  Future<void> _handleVoiceEvent(MethodCall call) async {
    if (!mounted) return;
    switch (call.method) {
      case 'onPartial':
        final partial = call.arguments?.toString() ?? '';
        if (partial.isNotEmpty) {
          final merged = _joinVoice(_voicePrefix, partial);
          input.value = TextEditingValue(
            text: merged,
            selection: TextSelection.collapsed(offset: merged.length),
          );
        }
      case 'onFinal':
        final text = call.arguments?.toString() ?? '';
        if (text.isNotEmpty) {
          final merged = _joinVoice(_voicePrefix, text);
          _voicePrefix = merged;
          input.value = TextEditingValue(
            text: merged,
            selection: TextSelection.collapsed(offset: merged.length),
          );
        }
      case 'onDone':
        if (voiceListening) setState(() => voiceListening = false);
      case 'onError':
        final code = call.arguments?.toString() ?? '';
        if (voiceListening) setState(() => voiceListening = false);
        final isEn = Localizations.localeOf(context).languageCode == 'en';
        final msg = switch (code) {
          'permission_denied' =>
            isEn ? 'Microphone permission denied' : '麦克风权限未开启',
          'speech_unavailable' =>
            isEn ? 'Voice input unavailable on this device' : '当前设备暂不支持系统语音识别',
          'network_error' =>
            isEn ? 'Voice recognition network error' : '语音识别网络异常',
          _ => isEn ? 'Voice input failed' : '语音识别失败，请重试',
        };
        showMessage(msg);
    }
  }

  static String _joinVoice(String prefix, String addition) {
    final p = prefix.trimRight();
    final a = addition.trim();
    if (p.isEmpty) return a;
    if (a.isEmpty) return p;
    final needsSpace =
        RegExp(r'[A-Za-z0-9]$').hasMatch(p) &&
        RegExp(r'^[A-Za-z0-9]').hasMatch(a);
    return needsSpace ? '$p $a' : '$p$a';
  }

  Future<void> toggleVoiceInput() async {
    if (voiceListening) {
      setState(() => voiceListening = false);
      try {
        await _voice.invokeMethod<void>('stop');
      } catch (_) {}
      return;
    }
    _voicePrefix = input.text;
    inputFocus.requestFocus();
    setState(() => voiceListening = true);
    final isEn = Localizations.localeOf(context).languageCode == 'en';
    try {
      await _voice.invokeMethod<void>('start', {
        'locale': isEn ? 'en-US' : 'zh-CN',
      });
    } on MissingPluginException {
      if (mounted) {
        setState(() => voiceListening = false);
        showMessage(isEn ? 'Voice input unavailable' : '当前平台暂不支持语音输入');
      }
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() => voiceListening = false);
        showMessage(
          e.code == 'permission_denied'
              ? (isEn ? 'Microphone permission denied' : '麦克风权限未开启')
              : (isEn ? 'Voice input unavailable' : '当前设备暂不支持系统语音识别'),
        );
      }
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
    if (view == null) return;
    final bottom = view.viewInsets.bottom / view.devicePixelRatio;
    if (bottom > 100) {
      _keyboardWasVisible = true;
      if (bottom > _maxKeyboardInset) _maxKeyboardInset = bottom;
    }
    if (_keyboardWasVisible &&
        (bottom == 0 ||
            (_maxKeyboardInset > 100 && bottom < _maxKeyboardInset * 0.55))) {
      _keyboardWasVisible = false;
      _maxKeyboardInset = 0;
      if (inputFocus.hasFocus) {
        inputFocus.unfocus();
      }
    }
  }

  @override
  void dispose() {
    stats.dispose();
    _nodeStatusTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_stopSpeech());
    if (voiceListening) {
      unawaited(_voice.invokeMethod<void>('cancel').catchError((_) {}));
    }
    if (_activeVoiceOwner == this) {
      _voice.setMethodCallHandler(null);
      _activeVoiceOwner = null;
    }
    sub?.cancel();
    inputFocus.dispose();
    input.dispose();
    decisionReason.dispose();
    for (final c in questionText.values) {
      c.dispose();
    }
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) {
    final active = activity.activeTask;
    final ahead = active?.queueAhead ?? 0;
    final hint = switch (active?.status) {
      'waiting_input' when permissions.any((p) => p['kind'] != 'question') =>
        S.chat(c, 'Agent 正在等待审批，请处理上方请求'),
      'waiting_input' => S.of(c, 'officeWaitingInput'),
      'pending' =>
        ahead > 0
            ? S.chat(c, '排队中 · 前面还有 %d 个任务，结束后自动执行', ahead)
            : S.chat(c, '正在启动…'),
      _ => '',
    };
    final selectedId = widget.initialPermissionId;
    final pending = selectedId == null
        ? permissions
        : [
            ...permissions.where((p) => p['id'] == selectedId),
            ...permissions.where((p) => p['id'] != selectedId),
          ];
    final turns = TranscriptTurn.fromEvents(events);
    final scheme = Theme.of(c).colorScheme;
    final surface = RymeshTheme.chatBubble(c);
    final statusText = !_nodeOnline
        ? S.chat(c, '节点离线')
        : (active == null && activity.status == 'idle')
        ? S.chat(c, '空闲')
        : S.status(c, activity.status, ahead);
    return ChatBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          leading: HeaderBack(fill: surface),
          leadingWidth: 48,
          titleSpacing: 2,
          centerTitle: false,
          title: Material(
            color: surface,
            borderRadius: BorderRadius.circular(RymeshTheme.composerRadius),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: const Key('chat-agent-detail-button'),
              onTap: openAgentDetails,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 210),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(6, 5, 12, 5),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      RymeshTheme.agentGlyph(c, session.agent, size: 28),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              title(c),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14,
                                height: 18 / 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (active != null)
                              ShimmerText(
                                statusText,
                                style: const TextStyle(
                                  fontSize: 12,
                                  height: 15 / 12,
                                  fontWeight: FontWeight.w600,
                                ),
                                baseColor: RymeshTheme.status.withValues(
                                  alpha: 0.65,
                                ),
                                highlightColor: RymeshTheme.status,
                              )
                            else
                              Text(
                                statusText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12,
                                  height: 15 / 12,
                                  color: RymeshTheme.status,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          actions: [
            _headerAction(
              key: const Key('chat-stats-button'),
              tooltip: S.chat(c, '状态'),
              icon: Icons.speed,
              onPressed: stats.toggleExpanded,
            ),
            _headerAction(
              key: const Key('chat-terminal-button'),
              tooltip: S.chat(c, '终端'),
              icon: Icons.terminal,
              onPressed: openTerminal,
            ),
            _headerAction(
              key: const Key('chat-files-button'),
              tooltip: S.chat(c, '浏览文件'),
              icon: Icons.folder_open,
              onPressed: openFiles,
            ),
            HeaderButton(
              key: const Key('chat-history-button'),
              tooltip: S.chat(c, '历史对话'),
              fill: surface,
              icon: const Icon(Icons.forum_outlined, size: 19),
              onPressed: showHistory,
            ),
            const SizedBox(width: 6),
          ],
        ),
        body: MachineStatsHost(
          controller: stats,
          child: Column(
          children: [
            if (pending.isNotEmpty)
              Expanded(
                flex: 5,
                child: SingleChildScrollView(
                  key: const Key('pending-cards-scroll'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [for (final p in pending) _permissionCard(c, p)],
                  ),
                ),
              ),
            Expanded(
              flex: pending.isEmpty ? 1 : 2,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () {
                        if (inputFocus.hasFocus) inputFocus.unfocus();
                      },
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 180),
                        switchInCurve: Curves.easeOut,
                        switchOutCurve: Curves.easeIn,
                        child: isDraft && events.isEmpty && !sending
                            ? KeyedSubtree(
                                key: const ValueKey('chat-body-draft'),
                                child: _emptyDraft(c),
                              )
                            : loading
                            ? const Center(
                                key: ValueKey('chat-body-loading'),
                                child: CircularProgressIndicator(),
                              )
                            : failure != null
                            ? Center(
                                key: const ValueKey('chat-body-failure'),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(S.of(c, 'error')),
                                    Text('$failure'),
                                    TextButton(
                                      onPressed: load,
                                      child: Text(S.of(c, 'retry')),
                                    ),
                                  ],
                                ),
                              )
                            : KeyedSubtree(
                                key: ValueKey(
                                  'chat-body-transcript-${session.id}',
                                ),
                                child: () {
                                  int turnFirstSeq(TranscriptTurn t) {
                                    if (t.user != null) return t.user!.seq;
                                    if (t.steps.isNotEmpty) {
                                      return t.steps.first.seq;
                                    }
                                    if (t.answer.isNotEmpty) {
                                      return t.answer.first.seq;
                                    }
                                    if (t.attention.isNotEmpty) {
                                      return t.attention.first.seq;
                                    }
                                    return _anchorSeq;
                                  }

                                  final splitAt = _anchorSeq == 0
                                      ? 0
                                      : turns.indexWhere(
                                          (t) => turnFirstSeq(t) >= _anchorSeq,
                                        );
                                  final effectiveSplit = splitAt < 0
                                      ? 0
                                      : splitAt;
                                  final olderCount = effectiveSplit;
                                  final currentCount =
                                      turns.length - effectiveSplit;

                                  Widget buildTurnAt(int ti) {
                                    final day = _day(turns[ti].user?.ts);
                                    final before = ti == 0
                                        ? null
                                        : _day(turns[ti - 1].user?.ts);
                                    final isLatestPromptTurn =
                                        ti == turns.length - 1 &&
                                        turns[ti].user != null;
                                    return Column(
                                      key: isLatestPromptTurn
                                          ? _latestTurnKey
                                          : null,
                                      children: [
                                        if (day != null && day != before)
                                          _dateChip(c, turns[ti].user!.ts),
                                        buildTurn(turns[ti], pending),
                                      ],
                                    );
                                  }

                                  return CustomScrollView(
                                    key: _viewportKey,
                                    controller: scroll,
                                    center: _centerSliverKey,
                                    slivers: [
                                      if (loadingOlder)
                                        SliverToBoxAdapter(
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              vertical: 12,
                                            ),
                                            child: Center(
                                              child: SizedBox(
                                                width: 14,
                                                height: 14,
                                                child:
                                                    CircularProgressIndicator(
                                                      strokeWidth: 1.6,
                                                      color: scheme
                                                          .onSurfaceVariant
                                                          .withValues(
                                                            alpha: 0.45,
                                                          ),
                                                    ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      if (olderCount > 0)
                                        SliverPadding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 16,
                                          ),
                                          sliver: SliverList(
                                            delegate:
                                                SliverChildBuilderDelegate(
                                                  (context, i) => buildTurnAt(
                                                    olderCount - 1 - i,
                                                  ),
                                                  childCount: olderCount,
                                                ),
                                          ),
                                        ),
                                      SliverPadding(
                                        key: _centerSliverKey,
                                        padding: const EdgeInsets.fromLTRB(
                                          16,
                                          12,
                                          16,
                                          12,
                                        ),
                                        sliver: SliverList(
                                          delegate: SliverChildBuilderDelegate(
                                            (context, i) =>
                                                buildTurnAt(effectiveSplit + i),
                                            childCount: currentCount,
                                          ),
                                        ),
                                      ),
                                    ],
                                  );
                                }(),
                              ),
                      ),
                    ),
                  ),
                  Positioned(
                    bottom: 10,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: AnimatedScale(
                        scale: _showScrollToBottom ? 1 : 0.75,
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOutCubic,
                        child: AnimatedOpacity(
                          opacity: _showScrollToBottom ? 1 : 0,
                          duration: const Duration(milliseconds: 160),
                          curve: Curves.easeOut,
                          child: IgnorePointer(
                            ignoring: !_showScrollToBottom,
                            child: Material(
                              color: surface,
                              elevation: 3,
                              shadowColor: Colors.black.withValues(alpha: 0.16),
                              shape: CircleBorder(
                                side: BorderSide(
                                  color: scheme.outlineVariant.withValues(
                                    alpha: 0.45,
                                  ),
                                  width: 0.8,
                                ),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                key: const Key('chat-scroll-to-bottom'),
                                onTap: _jumpToBottom,
                                child: SizedBox(
                                  width: 36,
                                  height: 36,
                                  child: Icon(
                                    Icons.keyboard_double_arrow_down_rounded,
                                    size: 21,
                                    color: scheme.onSurface,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (session.readOnly.isNotEmpty)
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    '${session.source.isEmpty ? '' : '${S.chat(c, '来源')}: ${session.source} · '}${S.chat(c, session.readOnly)}',
                  ),
                ),
              )
            else
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (hint.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: surface.withValues(alpha: .8),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Text(
                            hint,
                            style: Theme.of(c).textTheme.bodySmall
                                ?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ),
                      if (attachments.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (var i = 0; i < attachments.length; i++)
                                InputChip(
                                  avatar: const Icon(
                                    Icons.insert_drive_file_outlined,
                                    size: 16,
                                  ),
                                  label: Text(
                                    attachments[i].$1,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  onDeleted: () =>
                                      setState(() => attachments.removeAt(i)),
                                ),
                            ],
                          ),
                        ),
                      AnimatedSize(
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOutCubic,
                        alignment: Alignment.bottomCenter,
                        child: _slashSuggestions(c).isNotEmpty
                            ? _buildSlashSuggestions(c, scheme)
                            : const SizedBox.shrink(),
                      ),
                      _buildComposer(c, active, scheme),
                    ],
                  ),
                ),
              ),
          ],
        )),
      ),
    );
  }

  Future<void> _ensureSlashCommands() async {
    _commandsLoaded = true;
    try {
      final list = await widget.api.commands(session.agent, node: widget.node);
      if (mounted) setState(() => slashCommands = list);
    } catch (_) {}
  }

  List<Json> _allSlashCommands(BuildContext c) {
    final isEn = Localizations.localeOf(c).languageCode == 'en';
    final fallback = <Json>[
      {'name': 'model', 'description': isEn ? 'Switch model' : '选择或切换模型'},
      {
        'name': 'mode',
        'description': isEn ? 'Switch permission mode' : '切换工作模式与权限',
      },
      {
        'name': 'permissions',
        'description': isEn ? 'Switch permission mode' : '切换权限模式',
      },
      {'name': 'plan', 'description': isEn ? 'Switch to plan mode' : '切换到计划模式'},
    ];
    final seen = <String>{};
    final out = <Json>[];
    for (final cmd in [...slashCommands, ...fallback]) {
      final n = cmd['name']?.toString() ?? '';
      if (n.isEmpty || !seen.add(n)) continue;
      out.add(cmd);
    }
    return out;
  }

  List<Json> _slashSuggestions(BuildContext c) {
    final text = input.text;
    if (!text.startsWith('/') || text.contains(' ') || text.contains('\n')) {
      return const [];
    }
    final q = text.substring(1).toLowerCase();
    return _allSlashCommands(c)
        .where(
          (cmd) => (cmd['name']?.toString() ?? '').toLowerCase().startsWith(q),
        )
        .toList();
  }

  Future<bool> _handleClientSlashCommand(String rawText) async {
    if (!rawText.startsWith('/')) return false;
    final parts = rawText.substring(1).trim().split(RegExp(r'\s+'));
    if (parts.isEmpty) return false;
    final name = parts.first.toLowerCase();
    final arg = parts.length > 1 ? parts.sublist(1).join(' ').trim() : '';
    final isEn = Localizations.localeOf(context).languageCode == 'en';

    if (name == 'plan') {
      input.clear();
      setState(() => selectedProfile = 'plan');
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('profile:${widget.node}:${session.agent}', 'plan');
      if (mounted) {
        showMessage(isEn ? 'Switched to plan mode' : '已切换到计划模式 (plan)');
      }
      return true;
    }
    if (name == 'mode' || name == 'permissions') {
      input.clear();
      if (arg.isEmpty) {
        await chooseProfile();
      } else {
        try {
          final b = await widget.api.bootstrap(node: widget.node);
          final valid = (b.profiles[session.agent] as List? ?? const [])
              .whereType<Map>()
              .map((m) => m['id']?.toString() ?? '')
              .where((id) => id.isNotEmpty)
              .toList();
          if (valid.isNotEmpty && !valid.contains(arg)) {
            if (mounted) {
              showMessage(
                isEn
                    ? 'Unknown mode "$arg". Valid: ${valid.join(', ')}'
                    : '未知模式 "$arg"，可选：${valid.join(' / ')}',
              );
            }
            return true;
          }
        } catch (_) {}
        if (!mounted) return true;
        setState(() => selectedProfile = arg);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('profile:${widget.node}:${session.agent}', arg);
        if (mounted) {
          showMessage(isEn ? 'Mode set to $arg' : '已切换到模式：$arg');
        }
      }
      return true;
    }
    return false;
  }

  Widget _buildSlashSuggestions(BuildContext c, ColorScheme scheme) {
    final items = _slashSuggestions(c);
    final isDark = Theme.of(c).brightness == Brightness.dark;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      constraints: const BoxConstraints(maxHeight: 200),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF22242C) : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.10)
              : Colors.black.withValues(alpha: 0.08),
          width: 0.8,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.28 : 0.08),
            blurRadius: 14,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: ListView.separated(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 4),
          itemCount: items.length,
          separatorBuilder: (_, _) => Divider(
            height: 0.5,
            indent: 14,
            endIndent: 14,
            color: scheme.outlineVariant.withValues(alpha: 0.4),
          ),
          itemBuilder: (ctx, i) {
            final cmd = items[i];
            final name = cmd['name']?.toString() ?? '';
            final desc = cmd['description']?.toString() ?? '';
            return InkWell(
              onTap: () async {
                if (name == 'mode' || name == 'permissions') {
                  input.clear();
                  await chooseProfile();
                } else if (name == 'plan') {
                  await _handleClientSlashCommand('/plan');
                } else if (name == 'model') {
                  input.clear();
                  await chooseModel();
                } else {
                  final text = '/$name';
                  input.value = TextEditingValue(
                    text: text,
                    selection: TextSelection.collapsed(offset: text.length),
                  );
                }
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 9,
                ),
                child: Row(
                  children: [
                    Text(
                      '/$name',
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: scheme.primary,
                      ),
                    ),
                    if (desc.isNotEmpty) ...[
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          desc,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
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
  }

  Widget _buildComposer(BuildContext c, Task? active, ColorScheme scheme) {
    final isDark = Theme.of(c).brightness == Brightness.dark;
    final isEn = Localizations.localeOf(c).languageCode == 'en';
    final hasContent = input.text.trim().isNotEmpty || attachments.isNotEmpty;
    final expanded = inputFocused || hasContent || voiceListening;
    final cardBg = isDark ? const Color(0xFF22242C) : Colors.white;
    final borderCol = voiceListening
        ? const Color(0xFFEF4444).withValues(alpha: 0.55)
        : (isDark
              ? Colors.white.withValues(alpha: 0.10)
              : Colors.black.withValues(alpha: 0.08));
    final hintText = active != null
        ? S.chat(c, '等待当前回复完成…')
        : voiceListening
        ? (isEn ? 'Listening…' : '正在聆听…')
        : (isEn ? 'Ask $agent' : '询问 $agent');
    final modelText =
        (sessionSettings['model']?.toString().trim().isNotEmpty ?? false)
        ? sessionSettings['model'].toString().trim()
        : S.chat(c, '默认模型');

    Widget plusButton({required bool keyed}) => SizedBox(
      width: 40,
      height: 40,
      child: uploading
          ? const Center(
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          : IconButton(
              key: keyed ? const Key('composer-plus') : null,
              padding: EdgeInsets.zero,
              tooltip: S.chat(c, '上传'),
              onPressed: showUploadMenu,
              icon: Icon(Icons.add, size: 25, color: scheme.onSurface),
            ),
    );

    Widget trailingButton({required bool keyed}) => AnimatedSwitcher(
      duration: const Duration(milliseconds: 180),
      transitionBuilder: (child, anim) => ScaleTransition(
        scale: CurvedAnimation(parent: anim, curve: Curves.easeOutBack),
        child: FadeTransition(opacity: anim, child: child),
      ),
      child: active != null
          ? SizedBox(
              key: const ValueKey('stop-button-wrap'),
              width: 38,
              height: 38,
              child: IconButton.filled(
                key: keyed ? const Key('stop-button') : null,
                padding: EdgeInsets.zero,
                onPressed: stopping ? null : () => stop(active),
                tooltip: S.chat(c, '停止'),
                style: IconButton.styleFrom(
                  backgroundColor: const Color(0xFFD64545),
                  foregroundColor: Colors.white,
                ),
                icon: const Icon(Icons.stop_rounded, size: 20),
              ),
            )
          : voiceListening
          ? SizedBox(
              key: const ValueKey('voice-stop-wrap'),
              width: 38,
              height: 38,
              child: IconButton.filled(
                key: keyed ? const Key('composer-voice-stop') : null,
                padding: EdgeInsets.zero,
                onPressed: toggleVoiceInput,
                tooltip: S.chat(c, '停止'),
                style: IconButton.styleFrom(
                  backgroundColor: const Color(0xFFEF4444),
                  foregroundColor: Colors.white,
                ),
                icon: const Icon(Icons.stop_rounded, size: 20),
              ),
            )
          : hasContent
          ? SizedBox(
              key: const ValueKey('send-button-wrap'),
              width: 38,
              height: 38,
              child: IconButton.filled(
                key: keyed ? const Key('send-button') : null,
                padding: EdgeInsets.zero,
                onPressed: sending || loading || failure != null ? null : send,
                style: IconButton.styleFrom(
                  backgroundColor: isDark
                      ? Colors.white
                      : const Color(0xFF171718),
                  foregroundColor: isDark
                      ? const Color(0xFF171718)
                      : Colors.white,
                ),
                icon: const Icon(Icons.arrow_upward_rounded, size: 20),
              ),
            )
          : SizedBox(
              key: const ValueKey('voice-button-wrap'),
              width: 40,
              height: 40,
              child: IconButton(
                key: keyed ? const Key('composer-voice') : null,
                padding: EdgeInsets.zero,
                tooltip: isEn ? 'Voice input' : '语音输入',
                onPressed: toggleVoiceInput,
                icon: Icon(
                  Icons.mic_none_rounded,
                  size: 24,
                  color: scheme.onSurface,
                ),
              ),
            ),
    );

    final textField = TextField(
      key: const Key('composer-field'),
      controller: input,
      focusNode: inputFocus,
      minLines: 1,
      maxLines: 6,
      textAlign: TextAlign.start,
      onSubmitted: (_) => send(),
      style: TextStyle(fontSize: 16, height: 1.4, color: scheme.onSurface),
      decoration: InputDecoration(
        hintText: hintText,
        hintStyle: TextStyle(
          fontSize: 16,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.72),
        ),
        filled: false,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
      ),
    );

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: expanded ? 1.0 : 0.0),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      builder: (context, t, _) {
        final inlineAlpha = (1.0 - t * 2.2).clamp(0.0, 1.0);
        final barAlpha = ((t - 0.25) / 0.75).clamp(0.0, 1.0);
        final radius = 28.0 - 6.0 * t;
        final pad = EdgeInsets.lerp(
          const EdgeInsets.fromLTRB(8, 5, 8, 5),
          const EdgeInsets.fromLTRB(12, 10, 10, 8),
          t,
        )!;
        return Container(
          padding: pad,
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(
              color: borderCol,
              width: voiceListening ? 1.2 : 0.8,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.30 : 0.08),
                blurRadius: 18,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (t < 0.99)
                    ClipRect(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        widthFactor: (1.0 - t).clamp(0.0, 1.0),
                        child: Opacity(
                          opacity: inlineAlpha,
                          child: IgnorePointer(
                            ignoring: t > 0.3,
                            child: plusButton(keyed: t < 0.5),
                          ),
                        ),
                      ),
                    ),
                  Expanded(
                    key: const ValueKey('composer-field-expanded'),
                    child: textField,
                  ),
                  if (t < 0.99)
                    ClipRect(
                      child: Align(
                        alignment: Alignment.centerRight,
                        widthFactor: (1.0 - t).clamp(0.0, 1.0),
                        child: Opacity(
                          opacity: inlineAlpha,
                          child: IgnorePointer(
                            ignoring: t > 0.3,
                            child: trailingButton(keyed: t < 0.5),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              if (t > 0.01)
                ClipRect(
                  child: Align(
                    alignment: Alignment.topCenter,
                    heightFactor: t.clamp(0.0, 1.0),
                    child: Opacity(
                      opacity: barAlpha,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Row(
                          children: [
                            plusButton(keyed: t >= 0.5),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Material(
                                  type: MaterialType.transparency,
                                  child: InkWell(
                                    key: const Key('composer-model-pill'),
                                    borderRadius: BorderRadius.circular(12),
                                    onTap: chooseModel,
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 6,
                                      ),
                                      child: Text(
                                        modelText,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w500,
                                          color: scheme.onSurface.withValues(
                                            alpha: 0.82,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            if (voiceListening)
                              Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const PulseDot(size: 7),
                                    const SizedBox(width: 6),
                                    Text(
                                      isEn ? 'Listening…' : '正在听…',
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: Color(0xFFEF4444),
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            else if (active == null && hasContent)
                              SizedBox(
                                width: 38,
                                height: 38,
                                child: IconButton(
                                  padding: EdgeInsets.zero,
                                  tooltip: isEn ? 'Voice input' : '语音输入',
                                  onPressed: toggleVoiceInput,
                                  icon: Icon(
                                    Icons.mic_none_rounded,
                                    size: 22,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            if (active == null && hasContent && !voiceListening)
                              const SizedBox(width: 4),
                            trailingButton(keyed: t >= 0.5),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  /// Opens another screen over the chat; the stats poll rests meanwhile.
  Future<void> _pushAway(Route<void> route) {
    stats.setForeground(false);
    return Navigator.push(context, route).whenComplete(() {
      if (mounted) stats.setForeground(true);
    });
  }

  void openTerminal() => _pushAway(
    MaterialPageRoute<void>(
      builder: (_) => TerminalScreen(
        api: widget.api,
        node: widget.node,
        cwd: cwd,
        sessionId: isDraft ? 'draft:$cwd' : session.id,
      ),
    ),
  );

  void openFiles() => _pushAway(
    MaterialPageRoute<void>(
      builder: (_) =>
          FilesScreen(api: widget.api, node: widget.node, initialPath: cwd),
    ),
  );

  Future<void> editCwd() async {
    final value = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _DirectoryPickerSheet(
        api: widget.api,
        node: widget.node,
        initialPath: draftCwd,
      ),
    );
    if (value != null && value.isNotEmpty && mounted) {
      setState(() => draftCwd = value);
    }
  }

  Future<void> showHistory() async {
    final List<Session> all;
    try {
      all =
          (await widget.api.bootstrap(node: widget.node)).sessions
              .where((x) => x.agent == session.agent)
              .toList()
            ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    } catch (error) {
      if (mounted) showMessage('$error');
      return;
    }
    if (!mounted) return;
    final picked = await showModalBottomSheet<Session>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) => _HistorySheet(sessions: all, current: session.id),
    );
    if (picked == null || !mounted || picked.id == session.id) return;
    final data = await widget.api.bootstrap(node: widget.node);
    if (!mounted) return;
    final route = await chatRoute(
      api: widget.api,
      node: widget.node,
      session: picked,
      data: data,
    );
    if (mounted) await Navigator.pushReplacement(context, route);
  }

  Widget _emptyDraft(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    final parts = cwd.split('/').where((part) => part.isNotEmpty);
    final isEn = Localizations.localeOf(c).languageCode == 'en';
    final bubble = RymeshTheme.chatBubble(c);
    return LayoutBuilder(
      builder: (context, constraints) {
        final showRecents =
            recentDraftSessions.isNotEmpty && constraints.maxHeight >= 260;
        return Column(
          children: [
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      RymeshTheme.agentGlyph(c, session.agent, size: 72),
                      const SizedBox(height: 14),
                      Text(agent, style: Theme.of(c).textTheme.titleLarge),
                      const SizedBox(height: 4),
                      Text(
                        S.chat(c, '开始新对话'),
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                      const SizedBox(height: 16),
                      Pill(
                        key: const Key('draft-cwd-chip'),
                        onTap: editCwd,
                        leading: const Icon(Icons.folder_outlined, size: 16),
                        child: Text(parts.isEmpty ? cwd : parts.last),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOut,
                opacity: showRecents ? 1 : 0,
                child: showRecents
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(
                                left: 6,
                                bottom: 6,
                              ),
                              child: Text(
                                isEn ? 'Recent chats' : '最近对话',
                                style: Theme.of(c).textTheme.labelSmall
                                    ?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                      fontWeight: FontWeight.w600,
                                    ),
                              ),
                            ),
                            Material(
                              color: bubble.withValues(alpha: 0.88),
                              borderRadius: BorderRadius.circular(16),
                              clipBehavior: Clip.antiAlias,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  for (
                                    var i = 0;
                                    i < recentDraftSessions.length;
                                    i++
                                  ) ...[
                                    InkWell(
                                      key: ValueKey(
                                        'draft-recent-${recentDraftSessions[i].id}',
                                      ),
                                      onTap: () => _openDraftRecent(
                                        recentDraftSessions[i],
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 10,
                                        ),
                                        child: Row(
                                          children: [
                                            Icon(
                                              Icons.chat_bubble_outline_rounded,
                                              size: 16,
                                              color: scheme.onSurfaceVariant,
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: Text(
                                                recentDraftSessions[i]
                                                        .title
                                                        .isEmpty
                                                    ? S.of(c, 'new')
                                                    : recentDraftSessions[i]
                                                          .title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: Theme.of(c)
                                                    .textTheme
                                                    .bodyMedium
                                                    ?.copyWith(fontSize: 13.5),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              relativeTime(
                                                c,
                                                recentDraftSessions[i]
                                                    .updatedAt,
                                              ),
                                              style: Theme.of(c)
                                                  .textTheme
                                                  .bodySmall
                                                  ?.copyWith(
                                                    fontSize: 11.5,
                                                    color:
                                                        scheme.onSurfaceVariant,
                                                  ),
                                            ),
                                            const SizedBox(width: 2),
                                            Icon(
                                              Icons.chevron_right_rounded,
                                              size: 16,
                                              color: scheme.onSurfaceVariant
                                                  .withValues(alpha: 0.7),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    if (i < recentDraftSessions.length - 1)
                                      Divider(
                                        height: 0.5,
                                        indent: 40,
                                        color: scheme.outlineVariant.withValues(
                                          alpha: 0.5,
                                        ),
                                      ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> chooseProfile() async {
    final b = await widget.api.bootstrap(node: widget.node);
    final options = (b.profiles[session.agent] as List? ?? const [])
        .whereType<Map>()
        .where((m) => (m['id']?.toString() ?? '').isNotEmpty)
        .toList();
    if (!mounted || options.isEmpty) return;
    final choice = await showDialog<String>(
      context: context,
      builder: (c) {
        final colors = Theme.of(c).colorScheme;
        return SimpleDialog(
          title: Text(S.chat(c, '默认模式')),
          children: [
            for (final o in options)
              Builder(
                builder: (_) {
                  final id = o['id'].toString();
                  final rawLabel = o['label']?.toString() ?? '';
                  final label = rawLabel.isNotEmpty ? S.tr(c, rawLabel) : id;
                  final rawDetail = o['detail']?.toString() ?? '';
                  final detail = rawDetail.isNotEmpty ? S.tr(c, rawDetail) : '';
                  final selected = id == profile;
                  final dangerous = o['dangerous'] == true;
                  return SimpleDialogOption(
                    onPressed: () => Navigator.pop(c, id),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        label,
                                        style: TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w600,
                                          color: dangerous
                                              ? colors.error
                                              : colors.onSurface,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      id,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontFamily: 'monospace',
                                        color: colors.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                                if (detail.isNotEmpty) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    detail,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (selected)
                            Padding(
                              padding: const EdgeInsets.only(left: 8, top: 2),
                              child: Icon(
                                Icons.check,
                                size: 18,
                                color: colors.primary,
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
          ],
        );
      },
    );
    if (choice != null && mounted) {
      setState(() => selectedProfile = choice);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('profile:${widget.node}:${session.agent}', choice);
    }
  }

  Future<void> chooseModel() async {
    try {
      modelChoices = await widget.api.models(session.agent, node: widget.node);
    } catch (e) {
      if (mounted) showMessage('$e');
      return;
    }
    if (!mounted) return;
    final choices = modelChoices
        .map((m) => (m['id'] ?? '').toString())
        .where((s) => s.isNotEmpty)
        .toList();
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(c, ''),
            child: Text(S.chat(c, '默认模型')),
          ),
          for (final m in choices)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, m),
              child: Text(m),
            ),
        ],
      ),
    );
    if (choice != null && mounted) {
      sessionSettings['model'] = choice;
      if (!isDraft) {
        await widget.api.saveSessionSettings(
          session.id,
          sessionSettings,
          node: widget.node,
        );
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('model:${widget.node}:${session.agent}', choice);
      if (mounted) setState(() {});
    }
  }

  Widget _permissionCard(BuildContext c, Json p) {
    final kind = p['kind']?.toString() ?? 'permission';
    final id = p['id']?.toString() ?? '';
    final detail = p['detail'] is Map
        ? Json.from(p['detail'] as Map)
        : <String, dynamic>{};
    final rawOptions =
        (p['options'] as List? ?? (detail['options'] as List? ?? const []));
    final options = rawOptions.isNotEmpty
        ? rawOptions
        : const [
            {'id': 'allow', 'label': '允许'},
            {'id': 'deny', 'label': '拒绝'},
          ];
    final questions =
        (p['questions'] as List? ?? detail['questions'] as List? ?? const [])
            .map((raw) {
              final question = Json.from(raw as Map);
              question['multi'] ??= question['multiSelect'] == true;
              return question;
            })
            .toList();
    final input = p['input'] is Map
        ? Json.from(p['input'] as Map)
        : <String, dynamic>{};
    final command = input['command'] ?? input['cmd'];
    final filePath = input['file_path'] ?? input['path'];
    final description =
        p['description'] ?? input['description'] ?? detail['description'];
    final descriptionText = description?.toString().trim() ?? '';
    final codeBlock = command != null && '$command'.isNotEmpty
        ? '$command'
        : filePath != null && '$filePath'.isNotEmpty
        ? '$filePath'
        : p['input'] is String && (p['input'] as String).trim().isNotEmpty
        ? (p['input'] as String).trim()
        : null;
    final titleText = kind == 'question'
        ? S.chat(c, 'Agent 在提问')
        : kind == 'plan'
        ? S.chat(c, '计划待批准')
        : S.chat(c, '需要批准：%s', _toolTitle(p['tool_name']?.toString()));
    return BorderBeamCard(
      key: ValueKey('permission-card-$id'),
      margin: const EdgeInsets.symmetric(vertical: 4),
      color: RymeshTheme.warning,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: RymeshTheme.warning.withValues(alpha: .14),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    kind == 'question'
                        ? Icons.help_outline
                        : Icons.shield_outlined,
                    size: 16,
                    color: RymeshTheme.warning,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    titleText,
                    style: Theme.of(c).textTheme.titleMedium
                        ?.copyWith(fontSize: 15),
                  ),
                ),
              ],
            ),
            if (kind == 'permission' && descriptionText.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                S.tr(c, descriptionText),
                style: Theme.of(c).textTheme.bodyMedium,
              ),
            ],
            if (kind == 'permission' && codeBlock != null) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                margin: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: Theme.of(c).colorScheme.surfaceContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: SelectableText(
                  codeBlock,
                  key: Key('permission-command-$id'),
                  maxLines: _expandedPermissionCommands.contains(id) ? null : 4,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                ),
              ),
              if (codeBlock.length > 160)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    key: Key('permission-command-toggle-$id'),
                    onPressed: () => setState(() {
                      if (!_expandedPermissionCommands.add(id)) {
                        _expandedPermissionCommands.remove(id);
                      }
                    }),
                    icon: Icon(
                      _expandedPermissionCommands.contains(id)
                          ? Icons.expand_less
                          : Icons.expand_more,
                      size: 18,
                    ),
                    label: Text(
                      S.chat(
                        c,
                        _expandedPermissionCommands.contains(id)
                            ? '收起命令'
                            : '查看完整命令',
                      ),
                    ),
                  ),
                ),
            ],
            if (kind == 'plan') ...[
              const SizedBox(height: 6),
              Text('${p['plan'] ?? detail['plan'] ?? ''}'),
            ],
            if (kind == 'question') ...[
              const SizedBox(height: 6),
              ..._questionFields(questions),
            ],
            if (pendingPermissionId == id) ...[
              const SizedBox(height: 8),
              TextField(
                key: const Key('deny-reason-field'),
                controller: decisionReason,
                maxLength: kind == 'plan' ? 2000 : 300,
                decoration: InputDecoration(
                  labelText: S.chat(
                    c,
                    kind == 'plan' ? '希望怎么调整计划？（可选）' : '拒绝原因（可选，会告诉 Agent）',
                  ),
                ),
              ),
              Row(
                children: [
                  TextButton(
                    onPressed: () => setState(() {
                      pendingPermissionId = null;
                      pendingDecision = null;
                    }),
                    child: Text(S.chat(c, '取消')),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const Key('confirm-deny-button'),
                    onPressed: () => _resolve(id, {
                      'decision': pendingDecision,
                      'message': decisionReason.text.trim(),
                    }),
                    child: Text(S.chat(c, kind == 'plan' ? '继续规划' : '确认拒绝')),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: kind == 'question'
                  ? [
                      TextButton(
                        onPressed: () => _resolve(id, {'decision': 'skip'}),
                        child: Text(S.chat(c, '跳过')),
                      ),
                      FilledButton(
                        key: const Key('submit-answer-button'),
                        onPressed: () => _answerQuestions(id, p),
                        child: Text(S.chat(c, '提交回答')),
                      ),
                    ]
                  : options.map<Widget>((raw) {
                      final o = raw as Map;
                      final optId = o['id']?.toString() ?? '';
                      final label = S.tr(c, o['label']?.toString() ?? optId);
                      final optDetail = o['detail']?.toString() ?? '';
                      final isPrimary =
                          optId == 'allow' || optId == 'approve_accept_edits';
                      final isDanger = optId == 'deny' || optId == 'deny_stop';
                      void onPressed() {
                        if (optId == 'deny' ||
                            optId == 'deny_stop' ||
                            optId == 'revise') {
                          setState(() {
                            pendingPermissionId = id;
                            pendingDecision = optId;
                          });
                        } else {
                          _resolve(id, {'decision': optId});
                        }
                      }

                      final child = optDetail.isEmpty
                          ? Text(label)
                          : Tooltip(
                              message: S.tr(c, optDetail),
                              child: Text(label),
                            );
                      if (isPrimary) {
                        return FilledButton(
                          key: ValueKey('permission-option-$optId'),
                          style: FilledButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: onPressed,
                          child: child,
                        );
                      }
                      return OutlinedButton(
                        key: ValueKey('permission-option-$optId'),
                        style: isDanger
                            ? OutlinedButton.styleFrom(
                                foregroundColor: Theme.of(c).colorScheme.error,
                              )
                            : null,
                        onPressed: onPressed,
                        child: child,
                      );
                    }).toList(),
            ),
          ],
        ),
      ),
    );
  }

  String _toolTitle(String? tool) {
    const titles = {
      'Bash': '终端',
      'shell': '终端',
      'Read': '读取',
      'Write': '写入',
      'Edit': '编辑',
      'Glob': '查找文件',
      'Grep': '搜索',
      'request_user_input': '提问',
      'permissions': '额外权限',
    };
    final label = tool == null || tool.isEmpty
        ? S.chat(context, '权限请求')
        : S.chat(context, titles[tool] ?? tool);
    return label;
  }

  List<Widget> _questionFields(List<Json> questions) {
    return [
      for (var qi = 0; qi < questions.length; qi++) ...[
        if (questions[qi]['header'] != null &&
            '${questions[qi]['header']}'.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text(
              '${questions[qi]['header']}',
              style: Theme.of(context).textTheme.labelMedium,
            ),
          ),
        Text(
          questions[qi]['multi'] == true
              ? '${questions[qi]['question']} ${S.chat(context, '（可多选）')}'
              : '${questions[qi]['question']}',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        if (questions[qi]['multi'] == true)
          for (
            var oi = 0;
            oi < ((questions[qi]['options'] as List?) ?? const []).length;
            oi++
          )
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text('${questions[qi]['options'][oi]['label']}'),
              subtitle:
                  questions[qi]['options'][oi]['description'] != null &&
                      '${questions[qi]['options'][oi]['description']}'
                          .isNotEmpty
                  ? Text('${questions[qi]['options'][oi]['description']}')
                  : null,
              value: (questionChoices['$qi'] ?? {}).contains(oi),
              onChanged: (v) => setState(() {
                final set = questionChoices.putIfAbsent('$qi', () => <int>{});
                v == true ? set.add(oi) : set.remove(oi);
              }),
            )
        else
          RadioGroup<int>(
            groupValue: (questionChoices['$qi'] ?? {}).firstOrNull,
            onChanged: (v) => setState(() {
              questionChoices['$qi'] = v == null ? <int>{} : <int>{v};
            }),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (
                  var oi = 0;
                  oi < ((questions[qi]['options'] as List?) ?? const []).length;
                  oi++
                )
                  RadioListTile<int>(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: oi,
                    title: Text('${questions[qi]['options'][oi]['label']}'),
                    subtitle:
                        questions[qi]['options'][oi]['description'] != null &&
                            '${questions[qi]['options'][oi]['description']}'
                                .isNotEmpty
                        ? Text('${questions[qi]['options'][oi]['description']}')
                        : null,
                  ),
              ],
            ),
          ),
        if (questions[qi]['other'] == true ||
            ((questions[qi]['options'] as List?) ?? const []).isEmpty)
          TextField(
            controller: questionText.putIfAbsent(
              '$qi',
              TextEditingController.new,
            ),
            obscureText: questions[qi]['secret'] == true,
            maxLength: 2000,
            decoration: InputDecoration(
              hintText:
                  ((questions[qi]['options'] as List?) ?? const []).isNotEmpty
                  ? S.chat(context, '其它（自己输入）')
                  : S.chat(context, '输入你的回答'),
            ),
          ),
      ],
    ];
  }

  Future<void> _answerQuestions(String id, Json p) async {
    final questions =
        (p['questions'] as List? ??
        (p['detail'] is Map
            ? (p['detail']['questions'] as List? ?? const [])
            : const []));
    final answers = <String, List<String>>{};
    for (var qi = 0; qi < questions.length; qi++) {
      final q = questions[qi];
      final selected = questionChoices['$qi'] ?? {};
      final values = selected
          .map((i) => '${q['options'][i]['label']}')
          .toList();
      final typed = questionText['$qi']?.text.trim() ?? '';
      if (typed.isNotEmpty) values.add(typed);
      if (values.isEmpty) {
        showMessage(S.chat(context, '请先回答问题'));
        return;
      }
      answers['${q['id']}'] = values;
    }
    await _resolve(id, {'decision': 'answer', 'answers': answers});
  }

  Future<void> _resolve(String id, Json body) async {
    try {
      await widget.api.resolvePermission(id, body, node: widget.node);
      if (!mounted) return;
      setState(() {
        permissions.removeWhere((p) => p['id'] == id);
        if (pendingPermissionId == id) {
          pendingPermissionId = null;
          pendingDecision = null;
          decisionReason.clear();
        }
        questionChoices.clear();
        for (final controller in questionText.values) {
          controller.clear();
        }
      });
    } catch (e) {
      if (mounted) showMessage('$e');
    }
  }

  Widget _headerAction({
    required Key key,
    required String tooltip,
    required IconData icon,
    required VoidCallback onPressed,
  }) => Center(
    child: IconButton(
      key: key,
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: 19),
      style: IconButton.styleFrom(
        backgroundColor: Colors.transparent,
        padding: EdgeInsets.zero,
        fixedSize: const Size(38, 40),
        minimumSize: const Size(38, 40),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    ),
  );

  Widget buildTurn(TranscriptTurn turn, List<Json> pending) {
    Widget tile(
      ConversationEvent event, {
      bool expanded = false,
      Widget? footer,
      ConversationEvent? prompt,
      Map<String, num> replyUsage = const {},
    }) => EventTile(
      key: PageStorageKey(('event', event.seq)),
      event: event,
      loadField: loadField,
      loadFull: loadFull,
      expanded: expanded,
      footer: footer,
      replyUsage: replyUsage,
      onRegenerate: prompt == null ? null : () => _regenerate(prompt),
      canRegenerate: _canRegenerate,
      onReadAloud: event.kind == 'assistant'
          ? (text) => _readAloud(event.seq, text)
          : null,
      speaking: _speakingSeq == event.seq,
      pending: pending.any(
        (permission) => permission['id'] == event.payload['permission_id'],
      ),
    );
    final visibleAttention = turn.attention
        .where(
          (event) =>
              event.kind != 'permission' ||
              !pending.any(
                (permission) =>
                    permission['id'] == event.payload['permission_id'],
              ),
        )
        .toList();
    final hasAgent =
        visibleAttention.isNotEmpty ||
        turn.steps.isNotEmpty ||
        turn.answer.isNotEmpty;
    final answer = turn.answer.firstOrNull;
    final hasFinal = answer?.kind == 'assistant';
    final stepsKey =
        turn.user?.seq ?? (turn.steps.isEmpty ? -1 : turn.steps.first.seq);
    // While thinking/working (no final answer yet), expand by default unless user closed it;
    // once the reply finishes, collapse by default unless user explicitly opens it.
    final open = hasFinal
        ? openSteps.contains(stepsKey)
        : !closedSteps.contains(stepsKey);
    final isEn = Localizations.localeOf(context).languageCode == 'en';
    final scheme = Theme.of(context).colorScheme;
    final thinkingBar = turn.steps.isEmpty
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Material(
                    color: scheme.surfaceContainer.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(12),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      key: PageStorageKey(('steps', stepsKey)),
                      onTap: () => setState(() {
                        if (hasFinal) {
                          open
                              ? openSteps.remove(stepsKey)
                              : openSteps.add(stepsKey);
                        } else {
                          open
                              ? closedSteps.add(stepsKey)
                              : closedSteps.remove(stepsKey);
                        }
                      }),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                hasFinal
                                    ? (isEn
                                          ? 'Thought process · ${turn.steps.length} steps'
                                          : '思考过程 · ${turn.steps.length} 步')
                                    : (isEn
                                          ? 'Thinking · ${turn.steps.length} steps'
                                          : '正在思考 · ${turn.steps.length} 步'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            const SizedBox(width: 2),
                            AnimatedRotation(
                              turns: open ? 0.5 : 0.0,
                              duration: const Duration(milliseconds: 200),
                              curve: Curves.easeOutCubic,
                              child: Icon(
                                Icons.expand_more,
                                size: 16,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  child: open
                      ? Container(
                          margin: const EdgeInsets.only(top: 6, left: 4),
                          padding: const EdgeInsets.only(left: 10),
                          decoration: BoxDecoration(
                            border: Border(
                              left: BorderSide(
                                color: scheme.outlineVariant,
                                width: 2,
                              ),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (final event in turn.steps)
                                tile(event, expanded: false),
                            ],
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          );
    final user = turn.user;
    final prompt = hasFinal && answer!.payload['console'] != true
        ? (user != null && user.taskId == answer.taskId)
              ? user
              : events.reversed
                    .where(
                      (event) =>
                          event.kind == 'user' &&
                          event.taskId == answer.taskId &&
                          event.seq < answer.seq,
                    )
                    .firstOrNull
        : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (turn.user case final user?) tile(user),
          for (final event in visibleAttention) tile(event),
          ?thinkingBar,
          if (hasAgent && hasFinal) ...[
            tile(answer!, prompt: prompt, replyUsage: turn.replyUsage),
            for (final event in turn.answer.skip(1)) tile(event),
          ] else ...[
            for (final event in turn.answer) tile(event),
          ],
        ],
      ),
    );
  }

  final Set<int> openSteps = {};
  final Set<int> closedSteps = {};

  String? _day(String? ts) {
    final t = DateTime.tryParse(ts ?? '')?.toLocal();
    return t == null ? null : '${t.year}-${t.month}-${t.day}';
  }

  Widget _dateChip(BuildContext c, String ts) {
    final t = DateTime.parse(ts).toLocal();
    final now = DateTime.now();
    final days = DateTime(
      now.year,
      now.month,
      now.day,
    ).difference(DateTime(t.year, t.month, t.day)).inDays;
    final label = days == 0
        ? S.chat(c, '今天')
        : days == 1
        ? S.chat(c, '昨天')
        : '${t.month}-${t.day}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        decoration: BoxDecoration(
          color: const Color(0x8a6c7390),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

/// Opens [session] with the profile remembered for its agent.
Future<Route<void>> chatRoute({
  required RymeshApi api,
  required String node,
  required Session session,
  required Bootstrap data,
  bool nodeOnline = true,
  String? initialPermissionId,
}) async {
  final prefs = await SharedPreferences.getInstance();
  return MaterialPageRoute<void>(
    builder: (_) => ChatScreen(
      api: api,
      session: session,
      initialPermissionId: initialPermissionId,
      node: node,
      nodeOnline: nodeOnline,
      profile: data.defaultProfile(session.agent),
      agentLabel: data.agents
          .where((agent) => agent.name == session.agent)
          .firstOrNull
          ?.label,
      preferredProfile: prefs.getString('profile:$node:${session.agent}'),
    ),
  );
}

/// Opens an empty draft for [agent]; the server hears nothing until a message is sent.
Future<Route<void>> draftRoute({
  required RymeshApi api,
  required String node,
  required String agent,
  required Bootstrap data,
  bool nodeOnline = true,
}) async {
  final prefs = await SharedPreferences.getInstance();
  final initialRecents = data.sessions.where((x) => x.agent == agent).toList()
    ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  return MaterialPageRoute<void>(
    builder: (_) => ChatScreen.draft(
      api: api,
      agent: agent,
      cwd: (data.config['default_cwd']?.toString().trim().isNotEmpty ?? false)
          ? data.config['default_cwd'].toString().trim()
          : '~',
      node: node,
      nodeOnline: nodeOnline,
      profile: data.defaultProfile(agent),
      agentLabel: data.agents
          .where((item) => item.name == agent)
          .firstOrNull
          ?.label,
      preferredProfile: prefs.getString('profile:$node:$agent'),
      preferredModel: prefs.getString('model:$node:$agent'),
      initialRecentSessions: initialRecents.take(3).toList(),
    ),
  );
}

String relativeTime(BuildContext c, String iso) {
  final t = DateTime.tryParse(iso)?.toLocal();
  if (t == null) return '';
  final now = DateTime.now();
  final diff = now.difference(t);
  if (diff.inMinutes < 1) return S.chat(c, '刚刚');
  if (diff.inMinutes < 60) return S.chat(c, '%d 分钟前', diff.inMinutes);
  final days = DateTime(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime(t.year, t.month, t.day)).inDays;
  if (days == 0) return S.chat(c, '%d 小时前', diff.inHours);
  if (days == 1) return S.chat(c, '昨天');
  String two(int v) => v.toString().padLeft(2, '0');
  return t.year == now.year
      ? '${two(t.month)}-${two(t.day)}'
      : '${t.year}-${two(t.month)}-${two(t.day)}';
}

class _HistorySheet extends StatefulWidget {
  const _HistorySheet({required this.sessions, required this.current});
  final List<Session> sessions;
  final String current;
  @override
  State<_HistorySheet> createState() => _HistorySheetState();
}

class _HistorySheetState extends State<_HistorySheet> {
  String query = '';
  @override
  Widget build(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    final shown = widget.sessions
        .where(
          (x) =>
              query.isEmpty ||
              '${x.title} ${x.cwd}'.toLowerCase().contains(query.toLowerCase()),
        )
        .toList();
    final bottomInset = MediaQuery.of(c).viewInsets.bottom;
    final maxH = ((MediaQuery.of(c).size.height - bottomInset) * 0.72).clamp(
      240.0,
      MediaQuery.of(c).size.height * 0.72,
    );
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: SizedBox(
          height: maxH,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  key: const Key('history-search-field'),
                  onChanged: (v) => setState(() => query = v),
                  decoration: InputDecoration(
                    hintText: S.chat(c, '搜索'),
                    prefixIcon: const Icon(Icons.search),
                  ),
                ),
              ),
              Expanded(
                child: shown.isEmpty
                    ? Center(
                        child: Text(
                          S.chat(c, '没有历史对话'),
                          style: TextStyle(color: scheme.onSurfaceVariant),
                        ),
                      )
                    : ListView(
                        children: [
                          for (final x in shown)
                            ListTile(
                              key: ValueKey('history-${x.id}'),
                              selected: x.id == widget.current,
                              title: Text(
                                x.title.isEmpty ? S.of(c, 'new') : x.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                x.cwd
                                        .split('/')
                                        .where((p) => p.isNotEmpty)
                                        .lastOrNull ??
                                    x.cwd,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: Text(
                                relativeTime(c, x.updatedAt),
                                style: Theme.of(c).textTheme.bodySmall,
                              ),
                              onTap: () => Navigator.pop(c, x),
                            ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Opens the shared directory picker and returns the chosen path, if any.
Future<String?> pickDirectory(
  BuildContext context, {
  required RymeshApi api,
  required String node,
  required String initialPath,
}) => showModalBottomSheet<String>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) =>
      _DirectoryPickerSheet(api: api, node: node, initialPath: initialPath),
);

class _DirectoryPickerSheet extends StatefulWidget {
  const _DirectoryPickerSheet({
    required this.api,
    required this.node,
    required this.initialPath,
  });

  final RymeshApi api;
  final String node;
  final String initialPath;

  @override
  State<_DirectoryPickerSheet> createState() => _DirectoryPickerSheetState();
}

class _DirectoryPickerSheetState extends State<_DirectoryPickerSheet> {
  late final TextEditingController _field;
  String _currentPath = '';
  String _parent = '';
  List<Json> _dirs = const [];
  bool _loading = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _currentPath = widget.initialPath;
    _field = TextEditingController(text: widget.initialPath);
    _browse(widget.initialPath);
  }

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  static String _join(String dir, String name) =>
      dir == '/' ? '/$name' : '$dir/$name';

  Future<void> _browse(String target) async {
    final trimmed = target.trim();
    if (trimmed.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await widget.api.files(trimmed, node: widget.node);
      if (!mounted) return;
      final resolved = (data['path'] as String?) ?? trimmed;
      final rawEntries = (data['entries'] as List? ?? const []).cast<Json>();
      final dirs =
          rawEntries
              .where(
                (e) =>
                    (e['dir'] == true || e['type'] == 'dir') &&
                    !(e['name']?.toString().startsWith('.') ?? false),
              )
              .toList()
            ..sort(
              (a, b) => (a['name']?.toString() ?? '').toLowerCase().compareTo(
                (b['name']?.toString() ?? '').toLowerCase(),
              ),
            );
      setState(() {
        _currentPath = resolved;
        _parent = (data['parent'] as String?) ?? '';
        _dirs = dirs;
        _loading = false;
        _field.text = resolved;
        _field.selection = TextSelection.collapsed(offset: resolved.length);
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e;
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final maxH = ((MediaQuery.of(context).size.height - bottomInset) * 0.72)
        .clamp(240.0, MediaQuery.of(context).size.height * 0.72);
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: SizedBox(
          height: maxH,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        S.of(context, 'working'),
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    IconButton(
                      tooltip: S.of(context, 'cancel'),
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(context),
                    ),
                    FilledButton.icon(
                      key: const Key('draft-cwd-save'),
                      onPressed: () =>
                          Navigator.pop(context, _field.text.trim()),
                      icon: const Icon(Icons.check, size: 18),
                      label: Text(S.chat(context, '确定')),
                      style: FilledButton.styleFrom(
                        shape: const StadiumBorder(),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: TextField(
                  key: const Key('draft-cwd-field'),
                  controller: _field,
                  textInputAction: TextInputAction.go,
                  onSubmitted: _browse,
                  decoration: InputDecoration(
                    isDense: true,
                    filled: true,
                    prefixIcon: const Icon(Icons.folder_outlined, size: 20),
                    suffixIcon: IconButton(
                      tooltip: S.chat(context, '前往'),
                      icon: const Icon(Icons.arrow_forward, size: 18),
                      onPressed: () => _browse(_field.text),
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ),
              Divider(height: 1, color: colors.outlineVariant),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            S.chat(context, '无法浏览目录，可在上方直接输入路径后点击确定'),
                            textAlign: TextAlign.center,
                            style: TextStyle(color: colors.onSurfaceVariant),
                          ),
                        ),
                      )
                    : ListView(
                        children: [
                          if (_parent.isNotEmpty)
                            ListTile(
                              leading: Icon(
                                Icons.arrow_upward,
                                color: colors.onSurfaceVariant,
                              ),
                              title: Text(S.chat(context, '上一级')),
                              subtitle: Text(
                                _parent,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              onTap: () => _browse(_parent),
                            ),
                          if (_dirs.isEmpty)
                            Padding(
                              padding: const EdgeInsets.all(28),
                              child: Center(
                                child: Text(
                                  S.chat(context, '空文件夹'),
                                  style: TextStyle(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ),
                          for (final dir in _dirs)
                            ListTile(
                              leading: const Icon(
                                Icons.folder_rounded,
                                color: Color(0xFFE09F3E),
                              ),
                              title: Text(dir['name']?.toString() ?? ''),
                              trailing: Icon(
                                Icons.chevron_right,
                                color: colors.onSurfaceVariant,
                              ),
                              onTap: () => _browse(
                                _join(
                                  _currentPath,
                                  dir['name']?.toString() ?? '',
                                ),
                              ),
                            ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AgentDetailScreen extends StatefulWidget {
  const _AgentDetailScreen({
    required this.api,
    required this.node,
    required this.agentName,
    required this.agentLabel,
    required this.getModel,
    required this.getProfile,
    required this.onPickModel,
    required this.onPickProfile,
  });

  final RymeshApi api;
  final String node;
  final String agentName;
  final String agentLabel;
  final String Function() getModel;
  final String Function() getProfile;
  final Future<void> Function() onPickModel;
  final Future<void> Function() onPickProfile;

  @override
  State<_AgentDetailScreen> createState() => _AgentDetailScreenState();
}

class _AgentDetailScreenState extends State<_AgentDetailScreen> {
  Json? _details;
  bool _loading = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await widget.api.agentDetails(
        widget.agentName,
        node: widget.node,
      );
      if (!mounted) return;
      setState(() {
        _details = data;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e;
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final currentModel = widget.getModel();
    final cliDefaultModel = _details?['default_model']?.toString() ?? '';
    final shownModel = currentModel.isNotEmpty
        ? currentModel
        : (cliDefaultModel.isNotEmpty
              ? cliDefaultModel
              : S.chat(context, '默认'));
    final shownProfile = widget.getProfile();
    final mcps = (_details?['mcp'] as List? ?? const []).cast<Map>();
    final skills = (_details?['skills'] as List? ?? const []).cast<Map>();

    Widget sectionTitle(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 6),
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: colors.onSurfaceVariant,
        ),
      ),
    );

    return Scaffold(
      backgroundColor: colors.surfaceContainerLowest,
      appBar: AppBar(
        backgroundColor: colors.surfaceContainerLowest,
        leading: const HeaderBack(),
        title: Text(widget.agentLabel),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            // Agent Header Card
            GroupCard(
              margin: EdgeInsets.zero,
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      RymeshTheme.agentGlyph(
                        context,
                        widget.agentName,
                        size: 48,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.agentLabel,
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            if ((_details?['version']?.toString() ?? '')
                                .isNotEmpty)
                              Text(
                                _details!['version'].toString(),
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(color: colors.onSurfaceVariant),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),

            // Model & Mode controls
            sectionTitle(S.chat(context, '对话配置')),
            GroupCard(
              margin: EdgeInsets.zero,
              children: [
                ListTile(
                  leading: const Icon(Icons.auto_awesome_outlined, size: 22),
                  title: Text(S.chat(context, '默认模型')),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 160),
                        child: Text(
                          shownModel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.onSurfaceVariant,
                            fontSize: 13.5,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        Icons.chevron_right,
                        size: 20,
                        color: colors.onSurfaceVariant,
                      ),
                    ],
                  ),
                  onTap: () async {
                    await widget.onPickModel();
                    if (mounted) setState(() {});
                  },
                ),
                Divider(height: 0.5, indent: 56, color: colors.outlineVariant),
                ListTile(
                  leading: const Icon(Icons.shield_outlined, size: 22),
                  title: Text(S.chat(context, '默认模式')),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        S.chat(context, shownProfile),
                        style: TextStyle(
                          color: colors.onSurfaceVariant,
                          fontSize: 13.5,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        Icons.chevron_right,
                        size: 20,
                        color: colors.onSurfaceVariant,
                      ),
                    ],
                  ),
                  onTap: () async {
                    await widget.onPickProfile();
                    if (mounted) setState(() {});
                  },
                ),
              ],
            ),

            // MCP Servers
            sectionTitle('MCP (${mcps.length})'),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null)
              GroupCard(
                margin: EdgeInsets.zero,
                children: [
                  Builder(
                    builder: (ctx) {
                      final errStr = '$_error';
                      final isOldNode =
                          errStr.contains('404') ||
                          errStr.toLowerCase().contains('not found');
                      final isEn =
                          Localizations.localeOf(ctx).languageCode == 'en';
                      return ListTile(
                        leading: Icon(
                          Icons.info_outline,
                          color: colors.onSurfaceVariant,
                        ),
                        title: Text(
                          isOldNode
                              ? (isEn ? 'Node version outdated' : '服务器节点版本较旧')
                              : S.of(ctx, 'error'),
                        ),
                        subtitle: Text(
                          isOldNode
                              ? (isEn
                                    ? 'Upgrade this node in Settings → Devices to view MCP and Skills.'
                                    : '请先在「设置 → 设备」中升级该服务器节点，升级后即可查看 MCP 与 Skills。')
                              : errStr,
                        ),
                      );
                    },
                  ),
                ],
              )
            else if (mcps.isEmpty)
              GroupCard(
                margin: EdgeInsets.zero,
                children: [
                  ListTile(
                    title: Text(
                      S.chat(context, '未检测到 MCP 服务'),
                      style: TextStyle(color: colors.onSurfaceVariant),
                    ),
                  ),
                ],
              )
            else
              GroupCard(
                margin: EdgeInsets.zero,
                children: [
                  for (var i = 0; i < mcps.length; i++) ...[
                    ListTile(
                      leading: const Icon(Icons.extension_outlined, size: 20),
                      title: Text(mcps[i]['name']?.toString() ?? ''),
                      subtitle: (mcps[i]['detail']?.toString() ?? '').isEmpty
                          ? null
                          : Text(
                              mcps[i]['detail'].toString(),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                    ),
                    if (i < mcps.length - 1)
                      Divider(
                        height: 0.5,
                        indent: 56,
                        color: colors.outlineVariant,
                      ),
                  ],
                ],
              ),

            // Skills
            sectionTitle('Skills (${skills.length})'),
            if (!_loading && _error == null)
              skills.isEmpty
                  ? GroupCard(
                      margin: EdgeInsets.zero,
                      children: [
                        ListTile(
                          title: Text(
                            S.chat(context, '未检测到已安装的 Skill'),
                            style: TextStyle(color: colors.onSurfaceVariant),
                          ),
                        ),
                      ],
                    )
                  : GroupCard(
                      margin: EdgeInsets.zero,
                      children: [
                        for (var i = 0; i < skills.length; i++) ...[
                          ListTile(
                            leading: const Icon(Icons.bolt_outlined, size: 20),
                            title: Text(skills[i]['name']?.toString() ?? ''),
                            subtitle:
                                (skills[i]['description']?.toString() ?? '')
                                    .isEmpty
                                ? null
                                : Text(
                                    skills[i]['description'].toString(),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                            trailing:
                                (skills[i]['source']?.toString() ?? '').isEmpty
                                ? null
                                : Text(
                                    skills[i]['source'].toString(),
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                          ),
                          if (i < skills.length - 1)
                            Divider(
                              height: 0.5,
                              indent: 56,
                              color: colors.outlineVariant,
                            ),
                        ],
                      ],
                    ),
          ],
        ),
      ),
    );
  }
}
