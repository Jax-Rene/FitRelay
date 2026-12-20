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
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                    itemCount: widget.records.length,
                    separatorBuilder: (_, _) =>
                        const Divider(height: 1, color: AppColors.line),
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
                      final month = '${record.completedAt.month}'.padLeft(
                        2,
                        '0',
                      );
                      final day = '${record.completedAt.day}'.padLeft(2, '0');

                      return InkWell(
                        onTap: () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => SummaryScreen.fromRecord(record),
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          child: IntrinsicHeight(
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 48,
                                  child: Text(
                                    '$month/$day',
                                    style: const TextStyle(
                                      color: AppColors.text,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w800,
                                      fontFeatures: AppTextStyles.tabular,
                                    ),
                                  ),
                                ),
                                const VerticalDivider(
                                  width: 20,
                                  thickness: 1,
                                  color: AppColors.line,
                                ),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        record.planTitle?.trim().isNotEmpty ==
                                                true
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
                                const Text(
                                  '→',
                                  style: TextStyle(
                                    color: AppColors.muted,
                                    fontSize: 15,
                                  ),
                                ),
                              ],
                            ),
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
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                    itemCount: sortedCaps.length,
                    separatorBuilder: (_, _) =>
                        const Divider(height: 1, color: AppColors.line),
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

                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 14),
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
                            Text(
                              muscleForExercise(cap.exerciseSlug),
                              style: const TextStyle(
                                color: AppColors.accent,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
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
