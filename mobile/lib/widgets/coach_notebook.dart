import 'package:flutter/material.dart';

import '../models/coach_memory.dart';
import '../services/coach_learning.dart';
import '../theme/app_theme.dart';

/// Shared by "我的" and Kimo's chat. Keep the source and the evidence visible
/// so inferred patterns cannot be confused with instructions to the coach.
class CoachNotebook extends StatelessWidget {
  const CoachNotebook({
    super.key,
    required this.memories,
    required this.insights,
    required this.onHide,
    required this.onDelete,
    this.onEdit,
  });

  final List<CoachMemory> memories;
  final CoachInsights insights;
  final ValueChanged<String?> onHide;
  final ValueChanged<CoachMemory> onDelete;
  final ValueChanged<CoachMemory>? onEdit;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final chat = memories.where((m) => m.source == 'chat');
    final other = memories.where((m) => m.source != 'chat');
    final conversations = insights.items.where((i) => i.fromChat);
    final patterns = insights.items.where((i) => !i.fromChat);

    Widget heading(String title) => Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 5),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 15,
          height: 1.35,
          fontWeight: FontWeight.w800,
          color: c.text,
        ),
      ),
    );

    Widget hint(String copy) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Text(
        copy,
        style: TextStyle(color: c.textSecondary, fontSize: 13, height: 1.55),
      ),
    );

    Widget item(String label, String text, List<Widget> controls) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: c.accent,
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  text,
                  style: TextStyle(color: c.text, fontSize: 14, height: 1.5),
                ),
              ],
            ),
          ),
          ...controls,
        ],
      ),
    );

    Widget memory(CoachMemory m) {
      final source = switch (m.source) {
        'onboarding' => '初始设置',
        'workout_effort' || 'summary_ai' => '训练回顾',
        'chat' => m.updatedAtMs > m.createdAtMs ? '对话更新' : '来自对话',
        _ => '手动记录',
      };
      return item('${m.type.label} · $source', m.content, [
        if (onEdit != null)
          IconButton(
            tooltip: '编辑记忆',
            onPressed: () => onEdit!(m),
            icon: Icon(Icons.edit_outlined, size: 18, color: c.muted),
          ),
        IconButton(
          tooltip: onEdit == null ? '忘记这条' : '删除记忆',
          onPressed: () => onDelete(m),
          icon: Icon(
            onEdit == null ? Icons.close_rounded : Icons.delete_outline_rounded,
            size: 19,
            color: c.muted,
          ),
        ),
      ]);
    }

    Widget observation(CoachInsight i) => item(i.label, i.content, [
      IconButton(
        key: ValueKey('hide_insight_${i.id}'),
        tooltip: i.fromChat ? '隐藏这条总结' : '隐藏这类洞察',
        onPressed: () => onHide(i.id),
        icon: Icon(Icons.visibility_off_outlined, size: 18, color: c.muted),
      ),
    ]);

    return Column(
      key: const ValueKey('coach_notebook'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        heading('聊天总结'),
        if (chat.isEmpty && conversations.isEmpty)
          hint('和 Kimo 聊聊平时怎么练，长期偏好会自动记在这里。')
        else ...[
          for (final m in chat) memory(m),
          for (final i in conversations) observation(i),
        ],
        const SizedBox(height: 8),
        Divider(height: 1, color: c.line),
        heading('训练洞察'),
        if (patterns.isEmpty && !insights.hasHidden)
          hint('近 6 周内有 3 天完成训练后，这里会根据记录总结规律。')
        else
          for (final i in patterns) observation(i),
        if (insights.hasHidden)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => onHide(null),
              child: const Text('恢复已隐藏的洞察'),
            ),
          ),
        if (other.isNotEmpty) ...[
          const SizedBox(height: 8),
          Divider(height: 1, color: c.line),
          heading('已确认的记忆'),
          for (final m in other) memory(m),
        ],
      ],
    );
  }
}
