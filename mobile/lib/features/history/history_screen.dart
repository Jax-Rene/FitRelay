import 'package:flutter/material.dart';

import '../../models/exercise_catalog.dart';
import '../../models/workout_record.dart';
import '../../services/local_store.dart';
import '../../theme/app_theme.dart';
import '../../widgets/motion_widgets.dart';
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
  late List<WorkoutRecord> _records = List.of(widget.records);
  Map<String, ExerciseCapability> _capabilities = const {};

  @override
  void initState() {
    super.initState();
    FitRelayStore.revision.addListener(_onStoreChanged);
    _loadCapabilities();
  }

  @override
  void dispose() {
    FitRelayStore.revision.removeListener(_onStoreChanged);
    super.dispose();
  }

  void _onStoreChanged() {
    if (!mounted) return;
    _reloadFromStore();
  }

  Future<void> _reloadFromStore() async {
    final results = await Future.wait([
      _store.loadRecords(),
      _store.loadCapabilities(),
    ]);
    if (!mounted) return;
    setState(() {
      _records = results[0] as List<WorkoutRecord>;
      _capabilities = results[1] as Map<String, ExerciseCapability>;
    });
  }

  Future<void> _loadCapabilities() async {
    final caps = await _store.loadCapabilities();
    if (!mounted) return;
    setState(() => _capabilities = caps);
  }

  Future<bool> _showDeleteConfirmDialog() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除这条训练记录？'),
        content: const Text('删除后将同步移除对应的动作能力统计，操作不可撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(
              '删除',
              style: TextStyle(color: context.colors.danger),
            ),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _performDelete(WorkoutRecord record) async {
    await _store.deleteRecord(record.id);
    if (!mounted) return;
    setState(() {
      _records = _records.where((item) => item.id != record.id).toList();
    });
    await _loadCapabilities();
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('已删除训练记录')));
  }

  Future<void> _confirmAndDelete(WorkoutRecord record) async {
    final confirmed = await _showDeleteConfirmDialog();
    if (!confirmed || !mounted) return;
    await _performDelete(record);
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
          bottom: TabBar(
            indicatorColor: context.colors.accent,
            indicatorWeight: 2.5,
            labelColor: context.colors.text,
            unselectedLabelColor: context.colors.muted,
            dividerColor: context.colors.line,
            labelStyle: TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
            tabs: [
              Tab(text: '训练记录'),
              Tab(text: '动作能力'),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _records.isEmpty
                ? Center(
                    child: Text(
                      '完成第一次训练后，记录会出现在这里。',
                      style: TextStyle(color: context.colors.muted),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
                    itemCount: _records.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      final record = _records[index];
                      final muscles = record.completedSetsByExercise.keys
                          .map(muscleForExercise)
                          .where((m) => m != '有氧' && m != '全身')
                          .toSet();
                      final subtitleParts = [
                        _durationLabel(record.durationSeconds),
                        '${record.completedSets} 组',
                        if (muscles.isNotEmpty) muscles.take(3).join('/'),
                      ];

                      return StaggeredEntrance(
                        index: index,
                        child: Dismissible(
                          key: ValueKey(record.id),
                          direction: DismissDirection.endToStart,
                          background: Container(
                            alignment: Alignment.centerRight,
                            padding: const EdgeInsets.symmetric(horizontal: 22),
                            color: context.colors.danger,
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.delete_outline_rounded,
                                  color: Colors.white,
                                  size: 20,
                                ),
                                SizedBox(width: 6),
                                Text(
                                  '删除',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 14,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          confirmDismiss: (_) => _showDeleteConfirmDialog(),
                          onDismissed: (_) => _performDelete(record),
                          child: TactilePress(
                            haptic: true,
                            child: InkWell(
                              onTap: () => Navigator.of(context).push<void>(
                                MaterialPageRoute(
                                  builder: (_) => SummaryScreen.fromRecord(
                                    record,
                                    store: _store,
                                  ),
                                ),
                              ),
                              child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            decoration: BoxDecoration(
                              border: Border(
                                bottom: BorderSide(color: context.colors.line),
                              ),
                            ),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 44,
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Text(
                                        '${record.completedAt.day}',
                                        style: TextStyle(
                                          color: context.colors.text,
                                          fontSize: 20,
                                          fontWeight: FontWeight.w800,
                                          height: 1.05,
                                          fontFeatures: AppTextStyles.tabular,
                                        ),
                                      ),
                                      Text(
                                        '${record.completedAt.month}月',
                                        style: TextStyle(
                                          color: context.colors.muted,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      record.planTitle?.trim().isNotEmpty ==
                                              true
                                          ? record.planTitle!
                                          : '训练记录',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 15,
                                        color: context.colors.text,
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      subtitleParts.join(' · '),
                                      style: TextStyle(
                                        color: context.colors.muted,
                                        fontSize: 12,
                                        fontFeatures: AppTextStyles.tabular,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: '删除记录',
                                icon: Icon(
                                  Icons.delete_outline_rounded,
                                  size: 19,
                                  color: context.colors.muted,
                                ),
                                  onPressed: () => _confirmAndDelete(record),
                                ),
                              ],
                            ),
                          ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
            sortedCaps.isEmpty
                ? Center(
                    child: Text(
                      '记录带重量的有效组后，动作能力会自动更新。',
                      style: TextStyle(color: context.colors.muted),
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

                      return StaggeredEntrance(
                        index: index,
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(color: context.colors.line),
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    exerciseNameForSlug(cap.exerciseSlug),
                                    style: TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 15,
                                      color: context.colors.text,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    '$loadLabel kg × ${cap.lastReps} 次$effortLabel · ${date.month}/${date.day}',
                                    style: TextStyle(
                                      color: context.colors.muted,
                                      fontSize: 12,
                                      fontFeatures: AppTextStyles.tabular,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Text(
                              muscleForExercise(cap.exerciseSlug),
                              style: TextStyle(
                                color: context.colors.accent,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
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
