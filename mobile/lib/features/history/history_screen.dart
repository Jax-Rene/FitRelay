import 'package:flutter/material.dart';

import '../../models/exercise_catalog.dart';
import '../../models/workout_record.dart';
import '../../services/local_store.dart';
import '../../theme/app_theme.dart';
import '../../widgets/editorial_widgets.dart';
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
            indicatorColor: AppColors.accent,
            indicatorWeight: 2.5,
            labelColor: AppColors.text,
            unselectedLabelColor: AppColors.muted,
            dividerColor: AppColors.line,
            labelStyle: TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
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
                        '${record.completedSets} 组',
                        if (muscles.isNotEmpty) muscles.take(3).join('/'),
                      ];

                      return SoftCard(
                        padding: const EdgeInsets.all(14),
                        borderRadius: 18,
                        onTap: () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => SummaryScreen.fromRecord(record),
                          ),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 48,
                              height: 48,
                              decoration: BoxDecoration(
                                color: AppColors.panelSoft,
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text(
                                    '${record.completedAt.day}',
                                    style: const TextStyle(
                                      color: AppColors.text,
                                      fontSize: 18,
                                      fontWeight: FontWeight.w800,
                                      height: 1.05,
                                      fontFeatures: AppTextStyles.tabular,
                                    ),
                                  ),
                                  Text(
                                    '${record.completedAt.month}月',
                                    style: const TextStyle(
                                      color: AppColors.muted,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    record.planTitle?.trim().isNotEmpty == true
                                        ? record.planTitle!
                                        : '训练记录',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 15,
                                      color: AppColors.text,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    subtitleParts.join(' · '),
                                    style: const TextStyle(
                                      color: AppColors.muted,
                                      fontSize: 12,
                                      fontFeatures: AppTextStyles.tabular,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Icon(
                              Icons.chevron_right_rounded,
                              color: AppColors.muted,
                            ),
                          ],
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

                      return SoftCard(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 14,
                        ),
                        borderRadius: 18,
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    exerciseNameForSlug(cap.exerciseSlug),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 15,
                                      color: AppColors.text,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    '$loadLabel kg × ${cap.lastReps} 次$effortLabel · ${date.month}/${date.day}',
                                    style: const TextStyle(
                                      color: AppColors.muted,
                                      fontSize: 12,
                                      fontFeatures: AppTextStyles.tabular,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.accentSoft,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                muscleForExercise(cap.exerciseSlug),
                                style: const TextStyle(
                                  color: AppColors.accent,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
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
