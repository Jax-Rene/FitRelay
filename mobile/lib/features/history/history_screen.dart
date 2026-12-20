import 'package:flutter/material.dart';

import '../../models/exercise_catalog.dart';
import '../../models/workout_record.dart';
import '../../services/local_store.dart';
import '../../theme/app_theme.dart';
import '../summary/summary_screen.dart';

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key, required this.records, this.store});

  final List<WorkoutRecord> records;
  final FitRelayStore? store;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  late final FitRelayStore _store = widget.store ?? FitRelayStore();
  Map<String, ExerciseCapability> _capabilities = const {};

  @override
  void initState() {
    super.initState();
    _loadCapabilities();
  }

  Future<void> _loadCapabilities() async {
    final caps = await _store.loadCapabilities();
    if (!mounted) return;
    setState(() => _capabilities = caps);
  }

  @override
  Widget build(BuildContext context) {
    final sortedCaps = _capabilities.values.toList()
      ..sort((a, b) => b.lastPerformedAtMs.compareTo(a.lastPerformedAtMs));

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('训练历史'),
          bottom: const TabBar(
            indicatorColor: AppColors.text,
            labelColor: AppColors.text,
            unselectedLabelColor: AppColors.muted,
            dividerColor: AppColors.line,
            tabs: [
              Tab(text: '训练记录'),
              Tab(text: '动作能力'),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            widget.records.isEmpty
                ? const Center(
                    child: Text(
                      '完成第一次训练后，记录会出现在这里。',
                      style: TextStyle(color: AppColors.muted),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
                    itemCount: widget.records.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      final record = widget.records[index];
                      final muscles = record.completedSetsByExercise.keys
                          .map(muscleForExercise)
                          .where((m) => m != '有氧' && m != '全身')
                          .toSet();
                      final subtitleParts = [
                        _durationLabel(record.durationSeconds),
                        '${record.completedSets} 个有效组',
                        if (muscles.isNotEmpty) muscles.take(3).join('/'),
                      ];
                      return ListTile(
                        tileColor: AppColors.panel,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                          side: const BorderSide(color: AppColors.line),
                        ),
                        leading: CircleAvatar(
                          backgroundColor: AppColors.panelSoft,
                          foregroundColor: AppColors.text,
                          child: Text(
                            '${record.completedAt.day}',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontFeatures: AppTextStyles.tabular,
                            ),
                          ),
                        ),
                        title: Text(
                          record.planTitle?.trim().isNotEmpty == true
                              ? '${record.completedAt.month}/${record.completedAt.day} · ${record.planTitle}'
                              : '${record.completedAt.month} 月 ${record.completedAt.day} 日训练',
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                        subtitle: Text(subtitleParts.join(' · ')),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => SummaryScreen.fromRecord(record),
                          ),
                        ),
                      );
                    },
                  ),
            sortedCaps.isEmpty
                ? const Center(
                    child: Text(
                      '记录带重量的有效组后，动作能力会自动更新。',
                      style: TextStyle(color: AppColors.muted),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
                    itemCount: sortedCaps.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      final cap = sortedCaps[index];
                      final date = DateTime.fromMillisecondsSinceEpoch(
                        cap.lastPerformedAtMs,
                      );
                      final loadLabel = cap.lastLoadKg % 1 == 0
                          ? cap.lastLoadKg.toStringAsFixed(0)
                          : cap.lastLoadKg.toStringAsFixed(1);
                      final effortLabel = cap.typicalEffort != null
                          ? ' · ${cap.typicalEffort!.label}'
                          : '';
                      return ListTile(
                        tileColor: AppColors.panel,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                          side: const BorderSide(color: AppColors.line),
                        ),
                        title: Text(
                          exerciseNameForSlug(cap.exerciseSlug),
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                        subtitle: Text(
                          '$loadLabel kg × ${cap.lastReps} 次$effortLabel · ${date.month} 月 ${date.day} 日',
                        ),
                        trailing: Text(
                          muscleForExercise(cap.exerciseSlug),
                          style: const TextStyle(
                            color: AppColors.accent,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      );
                    },
                  ),
          ],
        ),
      ),
    );
  }
}

String _durationLabel(int seconds) {
  if (seconds < 60) return '不足 1 分钟';
  return '${seconds ~/ 60} 分钟';
}
