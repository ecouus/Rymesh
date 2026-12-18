import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';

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
import 'terminal_screen.dart';
import 'files_screen.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.api,
    required this.session,
    required this.node,
    required this.profile,
    this.preferredProfile,
    this.agentLabel,
  });

  /// A new, empty conversation for [agent]. Nothing is created on the server
  /// until the first message is sent.
  ChatScreen.draft({
    super.key,
    required this.api,
    required String agent,
    required String cwd,
    required this.node,
    required this.profile,
    this.preferredProfile,
    this.agentLabel,
  }) : session = Session('', agent, cwd, '', '', '', '', const {});

  final RymeshApi api;
  final Session session;
  final String node, profile;
  final String? preferredProfile;
  final String? agentLabel;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final input = TextEditingController();
  final inputFocus = FocusNode();
  final scroll = ScrollController();
  final events = <ConversationEvent>[];
  final attachments = <(String name, String path)>[];
  bool inputFocused = false;
  bool uploading = false;
  StreamSubscription<ConversationEvent>? sub;
  SessionActivity activity = const SessionActivity();
  List<Json> permissions = [];
  List<Json> slashCommands = [];
  List<Json> modelChoices = [];
  List<Session> recentDraftSessions = const [];
  Json sessionSettings = {};
  String selectedProfile = '';
  final Map<String, Set<int>> questionChoices = {};
  final Map<String, TextEditingController> questionText = {};
  String? pendingPermissionId;
  String? pendingDecision;
  final TextEditingController decisionReason = TextEditingController();
  late Session session = widget.session;
  bool loading = true, sending = false, stopping = false;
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

  @override
  void initState() {
    super.initState();
    selectedProfile = widget.preferredProfile ?? '';
    inputFocus.addListener(() {
      if (mounted && inputFocused != inputFocus.hasFocus) {
        setState(() => inputFocused = inputFocus.hasFocus);
      }
    });
    input.addListener(() {
      if (mounted) setState(() {});
    });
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
      final list =
          data.sessions.where((x) => x.agent == session.agent).toList()
            ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      setState(() {
        recentDraftSessions = list.take(3).toList();
      });
    } catch (_) {
      // Ignore silently on draft screen if offline or mocked.
    }
  }

  void _openDraftRecent(Session picked) {
    sub?.cancel();
    setState(() {
      session = picked;
      recentDraftSessions = const [];
      events.clear();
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
      final (detail, initial) = await (
        api.sessionDetail(session.id, node: node),
        api.events(session.id, tail: true, node: node),
      ).wait;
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
            if (follow) scrollToEnd();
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
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && scroll.hasClients) {
        scroll.jumpTo(scroll.position.maxScrollExtent);
      }
    });
  }

  Future<Object?> loadField(int seq, String field) async =>
      (await widget.api.event(
        session.id,
        seq,
        node: widget.node,
      )).payload[field];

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
      }
      await widget.api.send(
        session.id,
        value,
        profile: profile,
        node: widget.node,
      );
      if (mounted) scrollToEnd();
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

  Future<void> pickAttachment(FileType type) async {
    final picked = await FilePicker.platform.pickFiles(
      type: type,
      withData: true,
    );
    final file = picked?.files.firstOrNull;
    if (file == null || !mounted) return;
    final bytes = file.bytes ??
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

  @override
  void dispose() {
    sub?.cancel();
    inputFocus.dispose();
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) {
    final active = activity.activeTask;
    final ahead = active?.queueAhead ?? 0;
    final hint = switch (active?.status) {
      'waiting_input' => S.chat(c, 'Agent 正在等待审批，请处理上方请求'),
      'pending' =>
        ahead > 0
            ? S.chat(c, '排队中 · 前面还有 %d 个任务，结束后自动执行', ahead)
            : S.chat(c, '正在启动…'),
      _ => '',
    };
    final pending = permissions;
    final turns = TranscriptTurn.fromEvents(events);
    final scheme = Theme.of(c).colorScheme;
    final surface = RymeshTheme.chatBubble(c);
    final statusText = (active == null && activity.status == 'idle')
        ? S.chat(c, '在线')
        : S.status(c, activity.status, ahead);
    return ChatBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          leading: HeaderBack(fill: surface),
          centerTitle: true,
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
            HeaderButton(
              key: const Key('chat-terminal-button'),
              tooltip: S.chat(c, '终端'),
              fill: surface,
              icon: const Icon(Icons.terminal, size: 19),
              onPressed: openTerminal,
            ),
            HeaderButton(
              key: const Key('chat-files-button'),
              tooltip: S.chat(c, '浏览文件'),
              fill: surface,
              icon: const Icon(Icons.folder_open, size: 19),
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
        body: Column(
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
              child: isDraft && events.isEmpty && !sending
                  ? _emptyDraft(c)
                  : loading
                  ? const Center(child: CircularProgressIndicator())
                  : failure != null
                  ? Center(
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
                  : ListView.builder(
                      controller: scroll,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 12,
                      ),
                      itemCount: turns.length,
                      itemBuilder: (context, index) {
                        final day = _day(turns[index].user?.ts);
                        final before = index == 0
                            ? null
                            : _day(turns[index - 1].user?.ts);
                        return Column(
                          children: [
                            if (day != null && day != before)
                              _dateChip(context, turns[index].user!.ts),
                            buildTurn(turns[index], pending),
                          ],
                        );
                      },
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
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Container(
                            margin: const EdgeInsets.only(bottom: 2),
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              color: surface,
                              shape: BoxShape.circle,
                            ),
                            child: uploading
                                ? const Center(
                                    child: SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    ),
                                  )
                                : IconButton(
                                    key: const Key('composer-plus'),
                                    tooltip: S.chat(c, '上传'),
                                    onPressed: showUploadMenu,
                                    icon: const Icon(Icons.add, size: 26),
                                  ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 220),
                              curve: Curves.easeOut,
                              padding: const EdgeInsets.fromLTRB(18, 2, 6, 2),
                              decoration: BoxDecoration(
                                color: surface,
                                borderRadius: BorderRadius.circular(28),
                                border: Border.all(
                                  color: inputFocused
                                      ? const Color(0xFF3B82F6).withValues(
                                          alpha: 0.65,
                                        )
                                      : scheme.outline.withValues(alpha: 0.35),
                                  width: inputFocused ? 1.4 : 0.7,
                                ),
                                boxShadow: inputFocused
                                    ? [
                                        BoxShadow(
                                          color: const Color(0xFF3B82F6)
                                              .withValues(alpha: 0.16),
                                          blurRadius: 14,
                                          spreadRadius: 1,
                                        ),
                                      ]
                                    : null,
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Expanded(
                                    child: TextField(
                                      key: const Key('composer-field'),
                                      controller: input,
                                      focusNode: inputFocus,
                                      minLines: 1,
                                      maxLines: 6,
                                      onSubmitted: (_) => send(),
                                      decoration: InputDecoration(
                                        hintText: active != null
                                            ? S.chat(c, '等待当前回复完成…')
                                            : S.of(c, 'message'),
                                        filled: false,
                                        border: InputBorder.none,
                                        enabledBorder: InputBorder.none,
                                        focusedBorder: InputBorder.none,
                                        isDense: true,
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                              vertical: 14,
                                            ),
                                      ),
                                    ),
                                  ),
                                  AnimatedSwitcher(
                                    duration: const Duration(milliseconds: 200),
                                    transitionBuilder: (child, anim) =>
                                        ScaleTransition(
                                          scale: CurvedAnimation(
                                            parent: anim,
                                            curve: Curves.easeOutBack,
                                          ),
                                          child: FadeTransition(
                                            opacity: anim,
                                            child: child,
                                          ),
                                        ),
                                    child: active != null
                                        ? IconButton.filled(
                                            key: const Key('stop-button'),
                                            onPressed: stopping
                                                ? null
                                                : () => stop(active),
                                            tooltip: S.chat(c, '停止'),
                                            style: IconButton.styleFrom(
                                              backgroundColor:
                                                  const Color(0xFFD64545),
                                              foregroundColor: Colors.white,
                                            ),
                                            icon: const Icon(
                                              Icons.stop_rounded,
                                            ),
                                          )
                                        : IconButton.filled(
                                            key: const Key('send-button'),
                                            onPressed:
                                                sending ||
                                                    loading ||
                                                    failure != null
                                                ? null
                                                : send,
                                            style: IconButton.styleFrom(
                                              backgroundColor:
                                                  (input.text.trim().isEmpty &&
                                                          attachments.isEmpty)
                                                      ? scheme.surfaceContainerHigh
                                                      : const Color(0xFF2563EB),
                                              foregroundColor:
                                                  (input.text.trim().isEmpty &&
                                                          attachments.isEmpty)
                                                      ? scheme.onSurfaceVariant
                                                      : Colors.white,
                                            ),
                                            icon: const Icon(
                                              Icons.arrow_upward,
                                            ),
                                          ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void openTerminal() => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => TerminalScreen(
        api: widget.api,
        node: widget.node,
        cwd: cwd,
        sessionId: isDraft ? 'server' : session.id,
      ),
    ),
  );

  void openFiles() => Navigator.push(
    context,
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
            if (showRecents)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(left: 6, bottom: 6),
                      child: Text(
                        isEn ? 'Recent chats' : '最近对话',
                        style: Theme.of(c).textTheme.labelSmall?.copyWith(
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
                          for (var i = 0;
                              i < recentDraftSessions.length;
                              i++) ...[
                            InkWell(
                              key: ValueKey(
                                'draft-recent-${recentDraftSessions[i].id}',
                              ),
                              onTap: () =>
                                  _openDraftRecent(recentDraftSessions[i]),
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
                                        recentDraftSessions[i].title.isEmpty
                                            ? S.of(c, 'new')
                                            : recentDraftSessions[i].title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(c).textTheme.bodyMedium
                                            ?.copyWith(fontSize: 13.5),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      relativeTime(
                                        c,
                                        recentDraftSessions[i].updatedAt,
                                      ),
                                      style: Theme.of(c).textTheme.bodySmall
                                          ?.copyWith(
                                            fontSize: 11.5,
                                            color: scheme.onSurfaceVariant,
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
                                color: scheme.outlineVariant
                                    .withValues(alpha: 0.5),
                              ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  Future<void> showOptions() async {
    final c = context;
    final model = (sessionSettings['model']?.toString().isNotEmpty ?? false)
        ? sessionSettings['model'].toString()
        : S.chat(c, '默认模型');
    await showModalBottomSheet<void>(
      context: c,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const Key('profile-chip'),
              leading: const Icon(Icons.shield_outlined),
              title: Text(S.chat(c, '模式')),
              subtitle: Text(profile),
              onTap: () {
                Navigator.pop(sheet);
                chooseProfile();
              },
            ),
            ListTile(
              key: const Key('model-chip'),
              leading: const Icon(Icons.memory),
              title: Text(S.chat(c, '模型')),
              subtitle: Text(model),
              onTap: () {
                Navigator.pop(sheet);
                chooseModel();
              },
            ),
            ListTile(
              key: const Key('open-terminal-button'),
              leading: const Icon(Icons.terminal),
              title: Text(S.chat(c, '终端')),
              onTap: () {
                Navigator.pop(sheet);
                openTerminal();
              },
            ),
            ListTile(
              key: const Key('open-files-button'),
              leading: const Icon(Icons.folder_open),
              title: Text(S.chat(c, '浏览文件')),
              onTap: () {
                Navigator.pop(sheet);
                openFiles();
              },
            ),
            ListTile(
              key: const Key('slash-chip'),
              leading: const Icon(Icons.code),
              title: Text(S.chat(c, '斜杠命令')),
              subtitle: const Text('/'),
              onTap: () {
                Navigator.pop(sheet);
                loadCommands();
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> chooseProfile() async {
    final b = await widget.api.bootstrap(node: widget.node);
    final options = (b.profiles[session.agent] as List? ?? const [])
        .whereType<Map>()
        .map((m) => m['id'].toString())
        .toList();
    if (!mounted || options.isEmpty) return;
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        children: [
          for (final o in options)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, o),
              child: Text(o),
            ),
        ],
      ),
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
      setState(() {});
    }
  }

  Future<void> loadCommands() async {
    try {
      slashCommands = await widget.api.commands(
        session.agent,
        node: widget.node,
      );
    } catch (e) {
      if (mounted) showMessage('$e');
      return;
    }
    if (!mounted) return;
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        children: [
          for (final command in slashCommands)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, '/${command['name']}'),
              child: Text(
                '/${command['name']}  ${command['description'] ?? ''}',
              ),
            ),
        ],
      ),
    );
    if (choice != null) {
      input.text = choice;
      input.selection = TextSelection.collapsed(offset: choice.length);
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
            if (kind == 'permission' && codeBlock != null)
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
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                ),
              ),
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

  Widget buildTurn(TranscriptTurn turn, List<Json> pending) {
    Widget tile(ConversationEvent event, {bool expanded = false}) => EventTile(
      key: PageStorageKey(('event', event.seq)),
      event: event,
      loadField: loadField,
      expanded: expanded,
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
    final stepsKey =
        turn.user?.seq ?? (turn.steps.isEmpty ? -1 : turn.steps.first.seq);
    final open = openSteps.contains(stepsKey);
    final chip = turn.steps.isEmpty
        ? null
        : Align(
            alignment: Alignment.centerLeft,
            child: InkWell(
              key: PageStorageKey(('steps', stepsKey)),
              borderRadius: BorderRadius.circular(12),
              onTap: () => setState(() {
                open ? openSteps.remove(stepsKey) : openSteps.add(stepsKey);
              }),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.layers_outlined,
                      size: 14,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      S.chat(context, '执行过程 · %d 步', turn.steps.length),
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    Icon(
                      open ? Icons.expand_less : Icons.chevron_right,
                      size: 14,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          );
    final hasFinal =
        turn.answer.isNotEmpty && turn.answer.first.kind == 'assistant';
    final stepTiles = open
        ? Padding(
            padding: const EdgeInsets.only(right: 24, bottom: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final event in turn.steps) tile(event, expanded: true),
              ],
            ),
          )
        : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (turn.user case final user?) tile(user),
          for (final event in visibleAttention) tile(event),
          if (hasAgent && hasFinal) ...[
            EventTile(
              key: PageStorageKey(('event', turn.answer.first.seq)),
              event: turn.answer.first,
              loadField: loadField,
              footer: chip,
            ),
            ?stepTiles,
            for (final event in turn.answer.skip(1)) tile(event),
          ] else ...[
            if (chip != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 6, right: 24),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                    decoration: BoxDecoration(
                      color: RymeshTheme.chatBubble(context),
                      borderRadius: BorderRadius.circular(
                        RymeshTheme.bubbleRadius,
                      ),
                    ),
                    child: chip,
                  ),
                ),
              ),
            ?stepTiles,
            for (final event in turn.answer) tile(event),
          ],
        ],
      ),
    );
  }

  final Set<int> openSteps = {};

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
          '$label ${clockOf(ts)}',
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
}) async {
  final prefs = await SharedPreferences.getInstance();
  return MaterialPageRoute<void>(
    builder: (_) => ChatScreen(
      api: api,
      session: session,
      node: node,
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
}) async {
  final prefs = await SharedPreferences.getInstance();
  return MaterialPageRoute<void>(
    builder: (_) => ChatScreen.draft(
      api: api,
      agent: agent,
      cwd: (data.config['default_cwd']?.toString().trim().isNotEmpty ?? false)
          ? data.config['default_cwd'].toString().trim()
          : '~',
      node: node,
      profile: data.defaultProfile(agent),
      agentLabel: data.agents
          .where((item) => item.name == agent)
          .firstOrNull
          ?.label,
      preferredProfile: prefs.getString('profile:$node:$agent'),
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
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(c).viewInsets.bottom),
        child: SizedBox(
          height: MediaQuery.of(c).size.height * .7,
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
      final dirs = rawEntries
          .where((e) => e['type'] == 'dir' && !(e['name']?.toString().startsWith('.') ?? false))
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
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.72,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      S.of(context, 'working'),
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: S.of(context, 'cancel'),
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                  FilledButton.icon(
                    key: const Key('draft-cwd-save'),
                    onPressed: () => Navigator.pop(context, _field.text.trim()),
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
                              _join(_currentPath, dir['name']?.toString() ?? ''),
                            ),
                          ),
                      ],
                    ),
            ),
          ],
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
                Divider(
                  height: 0.5,
                  indent: 56,
                  color: colors.outlineVariant,
                ),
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
                      final isOldNode = errStr.contains('404') ||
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
                            leading: const Icon(
                              Icons.bolt_outlined,
                              size: 20,
                            ),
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
                            trailing: (skills[i]['source']?.toString() ?? '')
                                    .isEmpty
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
