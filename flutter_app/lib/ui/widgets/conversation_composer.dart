import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/client.dart';
import '../strings.dart';
import 'motion.dart';

mixin ConversationComposer<T extends StatefulWidget>
    on State<T>, WidgetsBindingObserver {
  static const _voice = MethodChannel('dev.rymesh.app/voice');
  static Object? _activeVoiceOwner;

  final input = TextEditingController();
  final inputFocus = FocusNode();
  final attachments = <(String name, String path)>[];
  bool voiceListening = false;
  bool uploading = false;
  String _voicePrefix = '';
  bool _keyboardWasVisible = false;
  double _maxKeyboardInset = 0;

  RymeshApi get composerApi;
  String get composerNode;
  String get composerDirectory;
  void showMessage(String message);

  String get composerText {
    final text = input.text.trim();
    final paths = [for (final attachment in attachments) '@${attachment.$2}']
        .join(' ');
    if (paths.isEmpty) return text;
    return text.isEmpty ? paths : '$paths\n$text';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    inputFocus.addListener(_updateComposer);
  }

  void _updateComposer() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_activeVoiceOwner == this) {
      if (voiceListening) {
        unawaited(_voice.invokeMethod<void>('cancel').catchError((_) {}));
      }
      _voice.setMethodCallHandler(null);
      _activeVoiceOwner = null;
    }
    inputFocus.dispose();
    input.dispose();
    super.dispose();
  }

  Widget buildAttachmentChips() {
    if (attachments.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (var i = 0; i < attachments.length; i++)
            InputChip(
              avatar: const Icon(Icons.insert_drive_file_outlined, size: 16),
              label: Text(
                attachments[i].$1,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onDeleted: () => setState(() => attachments.removeAt(i)),
            ),
        ],
      ),
    );
  }

  Future<void> _pickAttachment(FileType type) async {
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
      final targetDir = composerDirectory.isEmpty ? '~' : composerDirectory;
      final res = await composerApi.uploadFile(
        targetDir,
        file.name,
        bytes,
        node: composerNode,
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
    if (choice != null && mounted) await _pickAttachment(choice);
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
    _activeVoiceOwner = this;
    _voice.setMethodCallHandler(_handleVoiceEvent);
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

  Widget buildComposer(
    BuildContext c, {
    required String hintText,
    required String modelText,
    required VoidCallback onChooseModel,
    required VoidCallback onSend,
    required bool canSend,
    VoidCallback? onStop,
    bool canStop = true,
    bool sendOnSubmit = true,
    Key fieldKey = const Key('composer-field'),
    Key sendKey = const Key('send-button'),
    String? sendTooltip,
  }) {
    final scheme = Theme.of(c).colorScheme;
    final isDark = Theme.of(c).brightness == Brightness.dark;
    final isEn = Localizations.localeOf(c).languageCode == 'en';
    final hasContent = input.text.trim().isNotEmpty || attachments.isNotEmpty;
    final expanded = inputFocus.hasFocus || hasContent || voiceListening;
    final cardBg = isDark ? const Color(0xFF22242C) : Colors.white;
    final borderCol = voiceListening
        ? const Color(0xFFEF4444).withValues(alpha: 0.55)
        : (isDark
              ? Colors.white.withValues(alpha: 0.10)
              : Colors.black.withValues(alpha: 0.08));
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
      child: onStop != null
          ? SizedBox(
              key: const ValueKey('stop-button-wrap'),
              width: 38,
              height: 38,
              child: IconButton.filled(
                key: keyed ? const Key('stop-button') : null,
                padding: EdgeInsets.zero,
                onPressed: canStop ? onStop : null,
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
                key: keyed ? sendKey : null,
                tooltip: sendTooltip,
                padding: EdgeInsets.zero,
                onPressed: canSend ? onSend : null,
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
      key: fieldKey,
      controller: input,
      focusNode: inputFocus,
      minLines: 1,
      maxLines: 6,
      textAlign: TextAlign.start,
      textInputAction: sendOnSubmit ? null : TextInputAction.newline,
      onSubmitted: sendOnSubmit ? (_) => onSend() : null,
      style: TextStyle(fontSize: 16, height: 1.4, color: scheme.onSurface),
      decoration: InputDecoration(
        hintText: voiceListening && onStop == null
            ? (isEn ? 'Listening…' : '正在聆听…')
            : hintText,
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
                                    onTap: onChooseModel,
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
                            else if (onStop == null && hasContent)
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
                            if (onStop == null && hasContent && !voiceListening)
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
}
