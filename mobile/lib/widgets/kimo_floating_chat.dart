import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/coach_chat.dart';
import '../models/coach_memory.dart';
import '../services/api_client.dart';
import '../services/local_store.dart';
import '../services/voice_input_service.dart';
import '../theme/app_theme.dart';
import 'coach_companion.dart';
import 'voice_hold_button.dart';
import 'voice_record_sheet.dart';

/// Draggable floating Kimo bubble overlay mounted above authenticated routes.
class KimoFloatingOverlay extends StatefulWidget {
  const KimoFloatingOverlay({
    super.key,
    required this.child,
    required this.visible,
    required this.navigatorKey,
    required this.store,
    required this.apiClient,
  });

  final Widget child;
  final bool visible;
  final GlobalKey<NavigatorState> navigatorKey;
  final FitRelayStore store;
  final ApiClient apiClient;

  @override
  State<KimoFloatingOverlay> createState() => _KimoFloatingOverlayState();
}

class _KimoFloatingOverlayState extends State<KimoFloatingOverlay> {
  static const double _bubbleSize = 58;
  static const double _edgePadding = 12;
  static const double _topMargin = 84;
  static const double _bottomMargin = 112;

  bool _dockedRight = true;
  double _yFraction = 0.62;
  Offset? _dragPosition;
  bool _chatOpen = false;
  int _triggerKey = 0;
  int _memoryCount = 0;
  CoachMood _mood = CoachMood.wave;

  @override
  void initState() {
    super.initState();
    FitRelayStore.revision.addListener(_refreshMeta);
    _refreshMeta();
  }

  @override
  void dispose() {
    FitRelayStore.revision.removeListener(_refreshMeta);
    super.dispose();
  }

  Future<void> _refreshMeta() async {
    final memories = await widget.store.loadMemories();
    if (!mounted) return;
    setState(() => _memoryCount = memories.length);
  }

  Future<void> _openChat() async {
    if (_chatOpen) return;
    final navContext = widget.navigatorKey.currentContext;
    if (navContext == null || !navContext.mounted) return;
    HapticFeedback.selectionClick();
    setState(() {
      _chatOpen = true;
      _mood = CoachMood.cheer;
    });
    try {
      await showKimoChatSheet(
        navContext,
        store: widget.store,
        apiClient: widget.apiClient,
      );
    } finally {
      if (mounted) {
        setState(() {
          _chatOpen = false;
          _mood = CoachMood.wave;
          _triggerKey++;
        });
        unawaited(_refreshMeta());
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final showBubble = widget.visible && !_chatOpen;
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;
        final safePad = MediaQuery.paddingOf(context);
        final minY = safePad.top + _topMargin;
        final maxY = math.max(minY + 1, h - safePad.bottom - _bottomMargin - _bubbleSize);
        final dockedX = _dockedRight
            ? math.max(_edgePadding, w - _bubbleSize - _edgePadding)
            : _edgePadding;
        final dockedY = minY + (maxY - minY) * _yFraction.clamp(0.0, 1.0);

        final currentX = _dragPosition?.dx ?? dockedX;
        final currentY = _dragPosition?.dy ?? dockedY;
        final isDragging = _dragPosition != null;

        return Stack(
          children: [
            widget.child,
            if (showBubble)
              AnimatedPositioned(
                duration: isDragging
                    ? Duration.zero
                    : const Duration(milliseconds: 240),
                curve: Curves.easeOutCubic,
                left: currentX,
                top: currentY,
                child: GestureDetector(
                  key: const ValueKey('kimo_floating_bubble'),
                  onPanStart: (_) {
                    setState(() {
                      _dragPosition = Offset(dockedX, dockedY);
                    });
                  },
                  onPanUpdate: (details) {
                    setState(() {
                      final base = _dragPosition ?? Offset(dockedX, dockedY);
                      final nx = (base.dx + details.delta.dx).clamp(
                        _edgePadding,
                        math.max(_edgePadding, w - _bubbleSize - _edgePadding),
                      );
                      final ny = (base.dy + details.delta.dy)
                          .clamp(minY, maxY)
                          .toDouble();
                      _dragPosition = Offset(nx.toDouble(), ny);
                    });
                  },
                  onPanEnd: (_) {
                    final pos = _dragPosition ?? Offset(dockedX, dockedY);
                    final centerX = pos.dx + _bubbleSize / 2;
                    setState(() {
                      _dockedRight = centerX >= w / 2;
                      _yFraction = ((pos.dy - minY) / (maxY - minY)).clamp(0.0, 1.0);
                      _dragPosition = null;
                      _triggerKey++;
                    });
                  },
                  onTap: _openChat,
                  child: _KimoBubbleWidget(
                    mood: _mood,
                    triggerKey: _triggerKey,
                    memoryCount: _memoryCount,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _KimoBubbleWidget extends StatelessWidget {
  const _KimoBubbleWidget({
    required this.mood,
    required this.triggerKey,
    required this.memoryCount,
  });

  final CoachMood mood;
  final int triggerKey;
  final int memoryCount;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      container: true,
      explicitChildNodes: false,
      excludeSemantics: true,
      label: memoryCount > 0 ? '打开 Kimo 教练对话，已记住 $memoryCount 条偏好' : '打开 Kimo 教练对话',
      button: true,
      child: Material(
        color: Colors.transparent,
        child: SizedBox(
          width: 58,
          height: 64,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.topCenter,
            children: [
              Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  color: c.panel,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: c.accent.withValues(alpha: c.isDark ? 0.55 : 0.38),
                    width: 1.5,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: c.text.withValues(alpha: c.isDark ? 0.36 : 0.14),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                alignment: Alignment.center,
                child: CoachCompanionAvatar(
                  mood: mood,
                  size: 46,
                  triggerKey: triggerKey,
                ),
              ),
              Positioned(
                bottom: 0,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(
                    color: c.accent,
                    borderRadius: BorderRadius.circular(999),
                    boxShadow: [
                      BoxShadow(
                        color: c.accent.withValues(alpha: 0.28),
                        blurRadius: 4,
                        offset: const Offset(0, 1),
                      ),
                    ],
                  ),
                  child: const Text(
                    'Kimo',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 9.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.2,
                      height: 1.15,
                    ),
                  ),
                ),
              ),
              if (memoryCount > 0)
                Positioned(
                  top: -2,
                  right: 0,
                  child: Container(
                    constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    decoration: BoxDecoration(
                      color: c.sage,
                      shape: memoryCount < 10
                          ? BoxShape.circle
                          : BoxShape.rectangle,
                      borderRadius:
                          memoryCount < 10 ? null : BorderRadius.circular(999),
                      border: Border.all(color: c.panel, width: 1.5),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      memoryCount > 99 ? '99+' : '$memoryCount',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                        height: 1,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Opens the interactive persistent Kimo chat sheet.
Future<void> showKimoChatSheet(
  BuildContext context, {
  required FitRelayStore store,
  ApiClient? apiClient,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    showDragHandle: false, // The sheet draws its own handle inside the surface.
    builder: (_) => _KimoChatSheet(
      store: store,
      apiClient: apiClient ?? ApiClient(store: store),
    ),
  );
}

class _KimoChatSheet extends StatefulWidget {
  const _KimoChatSheet({required this.store, required this.apiClient});

  final FitRelayStore store;
  final ApiClient apiClient;

  @override
  State<_KimoChatSheet> createState() => _KimoChatSheetState();
}

class _KimoChatSheetState extends State<_KimoChatSheet> {
  static const _starterChips = [
    '帮我记住我不喜欢硬拉',
    '右肩热身需要久一点',
    '今天有点累还适合练吗？',
    '你记得我的哪些事？',
  ];

  final TextEditingController _inputController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  List<CoachChatMessage> _messages = const [];
  List<CoachMemory> _memories = const [];
  CoachMood _currentMood = CoachMood.wave;
  int _avatarTrigger = 0;
  bool _sending = false;
  bool _loadingInitial = true;

  @override
  void initState() {
    super.initState();
    _loadInitial();
  }

  @override
  void dispose() {
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadInitial() async {
    final results = await Future.wait([
      widget.store.loadChatMessages(),
      widget.store.loadMemories(),
    ]);
    if (!mounted) return;
    final msgs = results[0] as List<CoachChatMessage>;
    final mems = results[1] as List<CoachMemory>;
    setState(() {
      _messages = msgs;
      _memories = mems;
      if (msgs.isNotEmpty) {
        final lastAssistant = msgs.lastWhere(
          (m) => !m.isUser,
          orElse: () => msgs.last,
        );
        if (!lastAssistant.isUser) {
          _currentMood = lastAssistant.mood;
        }
      }
      _loadingInitial = false;
    });
    _scrollToBottom(jump: true);

    // Best-effort pull from cloud so sessions stay synced across devices.
    unawaited(_syncRemoteQuietly());
  }

  Future<void> _syncRemoteQuietly() async {
    final ok = await widget.store.syncCoachDataWithRemote();
    if (!ok || !mounted) return;
    final msgs = await widget.store.loadChatMessages();
    final mems = await widget.store.loadMemories();
    if (!mounted) return;
    setState(() {
      _messages = msgs;
      _memories = mems;
    });
    _scrollToBottom(jump: true);
  }

  void _scrollToBottom({bool jump = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final target = _scrollController.position.maxScrollExtent;
      if (jump) {
        _scrollController.jumpTo(target);
      } else {
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  Future<Map<String, dynamic>> _buildContext() async {
    final profile = await widget.store.loadProfile();
    final records = await widget.store.loadRecords();
    final recent = records.take(3).map((r) {
      return {
        'title': r.planTitle ?? '训练',
        'completed_sets': r.completedSets,
        if (r.moodTag != null) 'mood_tag': r.moodTag,
        if (r.selfNote != null && r.selfNote!.trim().isNotEmpty)
          'self_note': r.selfNote,
      };
    }).toList();
    return {
      'local_hour': DateTime.now().hour,
      'experience': profile.experience,
      'limitation': profile.limitation,
      'environment': profile.defaultEnvironment,
      if (recent.isNotEmpty) 'recent_workouts': recent,
    };
  }

  Future<void> _send([String? presetText]) async {
    final text = (presetText ?? _inputController.text).trim();
    if (text.isEmpty || _sending) return;
    if (presetText == null) {
      _inputController.clear();
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final userMsgId = 'msg_u_$now';
    final optimisticUser = CoachChatMessage(
      id: userMsgId,
      role: 'user',
      content: text,
      createdAtMs: now,
    );
    setState(() {
      _sending = true;
      _messages = [..._messages, optimisticUser];
      _currentMood = CoachMood.ready;
      _avatarTrigger++;
    });
    _scrollToBottom();

    try {
      final ctx = await _buildContext();
      final result = await widget.apiClient.sendCoachChat(
        message: text,
        clientMessageId: userMsgId,
        context: ctx,
        clientMemories: _memories,
      );

      await widget.store.appendChatMessages([
        result.userMessage,
        result.assistantMessage,
      ]);
      for (final mem in result.newMemories) {
        await widget.store.saveMemory(mem);
      }
      if (result.source == 'ai' || result.source == 'deterministic_fallback') {
        await widget.store.mergeMemoriesFromServer(result.memories);
      }
      final latestMemories = await widget.store.loadMemories();
      final latestMessages = await widget.store.loadChatMessages();
      if (!mounted) return;
      setState(() {
        _messages = latestMessages;
        _memories = latestMemories;
        _currentMood = result.assistantMessage.mood;
        _avatarTrigger++;
      });
      _scrollToBottom();
    } finally {
      if (mounted) {
        setState(() => _sending = false);
      }
    }
  }

  Future<void> _openVoiceInput() async {
    final text = await showVoiceRecordSheet(
      context,
      apiClient: widget.apiClient,
      prompt: '跟 Kimo 说说你的想法',
    );
    if (!mounted || text == null || text.trim().isEmpty) return;
    await _send(text.trim());
  }

  Future<void> _confirmClearChat() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空当前对话记录？'),
        content: const Text('聊天记录会被清空，但 Kimo 记住的长期记忆会继续保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空对话'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await widget.store.clearChatMessages();
    if (!mounted) return;
    setState(() {
      _messages = const [];
      _currentMood = CoachMood.wave;
      _avatarTrigger++;
    });
  }

  Future<void> _openMemorySheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _KimoMemorySheet(store: widget.store),
    );
    if (!mounted) return;
    final mems = await widget.store.loadMemories();
    if (!mounted) return;
    setState(() => _memories = mems);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final media = MediaQuery.of(context);
    final sheetHeight = math.min(media.size.height * 0.84, 700.0);

    return Padding(
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: Container(
        height: sheetHeight,
        decoration: BoxDecoration(
          color: c.background,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(top: BorderSide(color: c.lineStrong, width: 1)),
        ),
        child: Column(
          children: [
            const SizedBox(height: 8),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: c.lineStrong,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 8),
              child: Row(
                children: [
                  if (_messages.isNotEmpty) ...[
                    CoachCompanionAvatar(
                      mood: _currentMood,
                      size: 42,
                      triggerKey: _avatarTrigger,
                      onTap: () => setState(() => _avatarTrigger++),
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Kimo',
                          style: TextStyle(
                            color: c.text,
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          '会记住你习惯的随练 AI 教练',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: c.muted, fontSize: 11.5),
                        ),
                      ],
                    ),
                  ),
                  InkWell(
                    key: const ValueKey('kimo_memory_pill'),
                    onTap: _openMemorySheet,
                    borderRadius: BorderRadius.circular(999),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: c.sageSoft,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: c.sage.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.auto_awesome_rounded,
                            size: 13,
                            color: c.sage,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '记忆 ${_memories.length}',
                            style: TextStyle(
                              color: c.sage,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              fontFeatures: AppTextStyles.tabular,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_messages.isNotEmpty)
                    IconButton(
                      tooltip: '清空对话',
                      onPressed: _confirmClearChat,
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        size: 20,
                        color: c.muted,
                      ),
                    ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close_rounded, color: c.muted),
                  ),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: HandDrawnDivider(height: 6),
            ),
            Expanded(
              child: _loadingInitial
                  ? const SizedBox.shrink()
                  : _messages.isEmpty
                  ? _buildEmptyState(c)
                  : ListView.builder(
                      controller: _scrollController,
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                      itemCount: _messages.length + (_sending ? 1 : 0),
                      itemBuilder: (context, index) {
                        if (index >= _messages.length) {
                          return Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Row(
                              children: [
                                const CoachCompanionAvatar(
                                  mood: CoachMood.ready,
                                  size: 26,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  'Kimo 正在想…',
                                  style: TextStyle(
                                    color: c.muted,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ],
                            ),
                          );
                        }
                        final msg = _messages[index];
                        return _ChatMessageRow(
                          message: msg,
                          onMemoryTap: _openMemorySheet,
                        );
                      },
                    ),
            ),
            Container(
              decoration: BoxDecoration(
                color: c.panel,
                border: Border(top: BorderSide(color: c.line)),
              ),
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: SafeArea(
                top: false,
                child: Row(
                  children: [
                    HoldToTalkVoiceButton(
                      apiClient: widget.apiClient,
                      voiceService: const MethodChannelVoiceInputService(),
                      enabled: !_sending,
                      prompt: '跟 Kimo 说说你想调整的训练或偏好',
                      onTapFallback: _sending ? null : _openVoiceInput,
                      onTranscript: (text) {
                        final cleaned = text.trim();
                        if (!mounted || cleaned.isEmpty) return;
                        _inputController.text = cleaned;
                        _inputController.selection = TextSelection.collapsed(
                          offset: cleaned.length,
                        );
                      },
                      child: Tooltip(
                        message: '按住语音输入，上滑取消',
                        child: Container(
                          width: 42,
                          height: 42,
                          margin: const EdgeInsets.only(right: 6),
                          decoration: BoxDecoration(
                            color: c.panelSoft,
                            shape: BoxShape.circle,
                            border: Border.all(color: c.line),
                          ),
                          child: Icon(
                            Icons.mic_rounded,
                            size: 20,
                            color: _sending ? c.muted : c.accent,
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: TextField(
                        key: const ValueKey('kimo_chat_input'),
                        controller: _inputController,
                        textInputAction: TextInputAction.send,
                        minLines: 1,
                        maxLines: 3,
                        onSubmitted: (_) => _send(),
                        decoration: InputDecoration(
                          hintText: '跟 Kimo 聊聊训练、偏好或状态…',
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          filled: true,
                          fillColor: c.background,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(20),
                            borderSide: BorderSide(color: c.line),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(20),
                            borderSide: BorderSide(color: c.line),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 42,
                      height: 42,
                      child: IconButton.filled(
                        key: const ValueKey('kimo_chat_send'),
                        onPressed: _sending ? null : () => _send(),
                        style: IconButton.styleFrom(
                          backgroundColor: c.accent,
                          foregroundColor: Colors.white,
                        ),
                        icon: const Icon(Icons.arrow_upward_rounded, size: 20),
                      ),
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

  Widget _buildEmptyState(AppPalette c) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(22, 26, 22, 20),
      child: Column(
        children: [
          CoachCompanionAvatar(
            size: 96,
            semanticLabel: '和 Kimo 打招呼',
            triggerKey: _avatarTrigger,
            onTap: () => setState(() => _avatarTrigger++),
          ),
          const SizedBox(height: 14),
          Text(
            '嗨，我是 Kimo！',
            style: TextStyle(
              color: c.text,
              fontSize: 18,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '随时找我聊训练、动作替换或身体状态。\n你告诉我的习惯和偏好，我都会认真记住。',
            textAlign: TextAlign.center,
            style: TextStyle(color: c.muted, fontSize: 13, height: 1.5),
          ),
          const SizedBox(height: 20),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: _starterChips.map((chip) {
              return ActionChip(
                label: Text(
                  chip,
                  style: TextStyle(
                    color: c.text,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                backgroundColor: c.panel,
                side: BorderSide(color: c.lineStrong),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
                onPressed: () => _send(chip),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }
}

class _ChatMessageRow extends StatelessWidget {
  const _ChatMessageRow({required this.message, required this.onMemoryTap});

  final CoachChatMessage message;
  final VoidCallback onMemoryTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    if (message.isUser) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 12, left: 48),
        child: Align(
          alignment: Alignment.centerRight,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: c.accentSoft,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(16),
                topRight: Radius.circular(4),
                bottomLeft: Radius.circular(16),
                bottomRight: Radius.circular(16),
              ),
              border: Border.all(
                color: c.accent.withValues(alpha: 0.25),
              ),
            ),
            child: Text(
              message.content,
              style: TextStyle(
                color: c.text,
                fontSize: 13.5,
                height: 1.45,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 14, right: 20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CoachCompanionAvatar(mood: message.mood, size: 30),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                HandDrawnSpeechCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 10,
                  ),
                  child: Text(
                    message.content,
                    style: TextStyle(
                      color: c.text,
                      fontSize: 13.5,
                      height: 1.48,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (message.extractedMemories.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: message.extractedMemories.map((mem) {
                      return InkWell(
                        onTap: onMemoryTap,
                        borderRadius: BorderRadius.circular(999),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3.5,
                          ),
                          decoration: BoxDecoration(
                            color: c.sageSoft,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: c.sage.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Text(
                            '✦ Kimo 记住了：${mem.content}',
                            style: TextStyle(
                              color: c.sage,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _KimoMemorySheet extends StatefulWidget {
  const _KimoMemorySheet({required this.store});

  final FitRelayStore store;

  @override
  State<_KimoMemorySheet> createState() => _KimoMemorySheetState();
}

class _KimoMemorySheetState extends State<_KimoMemorySheet> {
  final TextEditingController _controller = TextEditingController();
  MemoryType _selectedType = MemoryType.preference;
  List<CoachMemory> _memories = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final items = await widget.store.loadMemories();
    if (!mounted) return;
    setState(() {
      _memories = items;
      _loading = false;
    });
  }

  Future<void> _addMemory() async {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final memory = CoachMemory(
      id: 'mem_user_$now',
      type: _selectedType,
      content: text,
      source: 'user',
      confidence: 1.0,
      status: 'confirmed',
      createdAtMs: now,
      updatedAtMs: now,
    );
    _controller.clear();
    await widget.store.saveMemory(memory);
    await _load();
  }

  Future<void> _deleteMemory(String id) async {
    await widget.store.deleteMemory(id);
    await _load();
  }

  String _sourceLabel(String source) => switch (source) {
    'chat' => '对话记住',
    'onboarding' => '初始设置',
    _ => '手动添加',
  };

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final media = MediaQuery.of(context);
    final height = math.min(media.size.height * 0.72, 560.0);

    return Padding(
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: Container(
        height: height,
        decoration: BoxDecoration(
          color: c.background,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(top: BorderSide(color: c.lineStrong)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 8),
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: c.lineStrong,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 10, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Kimo 的记忆',
                          style: TextStyle(
                            color: c.text,
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Kimo 会在对话和排课时自动参考这些信息',
                          style: TextStyle(color: c.muted, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭记忆',
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close_rounded, color: c.muted),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 8),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  MemoryType.preference,
                  MemoryType.constraint,
                  MemoryType.habit,
                ].map((type) {
                  final selected = _selectedType == type;
                  return ChoiceChip(
                    label: Text(
                      type.label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: selected ? Colors.white : c.text,
                      ),
                    ),
                    selected: selected,
                    selectedColor: c.accent,
                    backgroundColor: c.panel,
                    onSelected: (_) => setState(() => _selectedType = type),
                  );
                }).toList(),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('kimo_memory_input'),
                      controller: _controller,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _addMemory(),
                      decoration: InputDecoration(
                        hintText: '例如：我不喜欢波比跳 / 左膝蹲深要小心',
                        isDense: true,
                        filled: true,
                        fillColor: c.panel,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const ValueKey('kimo_memory_add'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 42),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                    ),
                    onPressed: _addMemory,
                    child: const Text('记住'),
                  ),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 20),
              child: HandDrawnDivider(height: 6),
            ),
            Expanded(
              child: _loading
                  ? const SizedBox.shrink()
                  : _memories.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          '还没有记住任何事。\n在聊天里告诉 Kimo，或在上方直接添加吧。',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: c.muted, fontSize: 13),
                        ),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(20, 10, 12, 20),
                      itemCount: _memories.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: c.line),
                      itemBuilder: (context, index) {
                        final mem = _memories[index];
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2.5,
                                ),
                                decoration: BoxDecoration(
                                  color: mem.type == MemoryType.constraint
                                      ? c.accentSoft
                                      : c.sageSoft,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  mem.type.label,
                                  style: TextStyle(
                                    color: mem.type == MemoryType.constraint
                                        ? c.accent
                                        : c.sage,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      mem.content,
                                      style: TextStyle(
                                        color: c.text,
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      _sourceLabel(mem.source),
                                      style: TextStyle(
                                        color: c.muted,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: '忘记这条',
                                onPressed: () => _deleteMemory(mem.id),
                                icon: Icon(
                                  Icons.close_rounded,
                                  size: 18,
                                  color: c.muted,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
