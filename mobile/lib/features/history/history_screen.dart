import 'package:flutter/material.dart';

import '../../models/exercise_catalog.dart';
import '../../models/workout_record.dart';
import '../../services/api_client.dart';
import '../../services/local_store.dart';
import '../../theme/app_theme.dart';
import '../../widgets/interaction_widgets.dart';
import '../../widgets/motion_widgets.dart';
import '../exercise_library/exercise_library_screen.dart';
import '../summary/summary_screen.dart';

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({
    super.key,
    this.records = const [],
    this.store,
    this.apiClient,
  });

  final List<WorkoutRecord> records;
  final FitRelayStore? store;
  final ApiClient? apiClient;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  late final FitRelayStore _store = widget.store ?? FitRelayStore();
  late List<WorkoutRecord> _records = List.of(widget.records);
  Map<String, ExerciseCapability> _capabilities = const {};
  bool _timelineView = false;
  int _focusedIndex = 0;

  @override
  void initState() {
    super.initState();
    FitRelayStore.revision.addListener(_onStoreChanged);
    if (widget.records.isEmpty) {
      _reloadFromStore();
    } else {
      _loadCapabilities();
    }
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
            child: Text('删除', style: TextStyle(color: context.colors.danger)),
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
      if (_focusedIndex >= _records.length) {
        _focusedIndex = _records.isEmpty ? 0 : _records.length - 1;
      }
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
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => _page(
      context,
      ((box.maxWidth - MediaQuery.paddingOf(context).horizontal - 760) / 2)
          .clamp(0.0, double.infinity),
    ),
  );

  Widget _page(BuildContext context, double inset) {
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
                : Column(
                    children: [
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          inset + 20,
                          10,
                          inset + 16,
                          4,
                        ),
                        child: Row(
                          children: [
                            RollingDigitText(
                              '${_focusedIndex + 1}',
                              style: TextStyle(
                                color: context.colors.accent,
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                                fontFeatures: AppTextStyles.tabular,
                              ),
                            ),
                            Text(
                              ' / ${_records.length} 次 · ${_timelineView ? '上下滑动吸附' : '列表视图'}',
                              style: TextStyle(
                                color: context.colors.muted,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                fontFeatures: AppTextStyles.tabular,
                              ),
                            ),
                            const Spacer(),
                            TextButton.icon(
                              onPressed: () => setState(
                                () => _timelineView = !_timelineView,
                              ),
                              style: TextButton.styleFrom(
                                foregroundColor: context.colors.text,
                                minimumSize: const Size(0, 34),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                ),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              icon: Icon(
                                _timelineView
                                    ? Icons.view_list_rounded
                                    : Icons.timeline_rounded,
                                size: 17,
                              ),
                              label: Text(
                                _timelineView ? '列表' : '时间线',
                                style: const TextStyle(fontSize: 12.5),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: _timelineView
                            ? Padding(
                                padding: EdgeInsets.fromLTRB(
                                  inset + 10,
                                  4,
                                  inset + 20,
                                  12,
                                ),
                                child: SnapTimelineCards(
                                  itemCount: _records.length,
                                  cardHeight: 154,
                                  onSettledIndexChanged: (index) =>
                                      setState(() => _focusedIndex = index),
                                  nodePrimaryLabel: (index) =>
                                      '${_records[index].completedAt.day}',
                                  nodeSecondaryLabel: (index) =>
                                      '${_records[index].completedAt.month}月',
                                  cardBuilder: (context, index, isCentered) {
                                    final record = _records[index];
                                    return _buildTimelineRecordCard(
                                      context,
                                      record,
                                      isCentered: isCentered,
                                    );
                                  },
                                ),
                              )
                            : ListView.separated(
                                padding: EdgeInsets.fromLTRB(
                                  inset + 20,
                                  10,
                                  inset + 20,
                                  28,
                                ),
                                itemCount: _records.length,
                                separatorBuilder: (_, _) =>
                                    const SizedBox(height: 10),
                                itemBuilder: (context, index) {
                                  final record = _records[index];
                                  return _buildListRecordRow(
                                    context,
                                    record,
                                    index,
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
            sortedCaps.isEmpty
                ? Center(
                    child: Text(
                      '记录带重量的有效组后，动作能力会自动更新。',
                      style: TextStyle(color: context.colors.muted),
                    ),
                  )
                : ListView.separated(
                    padding: EdgeInsets.fromLTRB(
                      inset + 20,
                      14,
                      inset + 20,
                      28,
                    ),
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

                      return InkWell(
                        onTap: () {
                          final entry = catalogEntryForSlug(cap.exerciseSlug);
                          if (entry == null) return;
                          Navigator.of(context).push<void>(
                            MaterialPageRoute(
                              builder: (_) => ExerciseDetailScreen(
                                entry: entry,
                                store: _store,
                                closeLabel: '返回记录',
                              ),
                            ),
                          );
                        },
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
                              const SizedBox(width: 6),
                              Icon(
                                Icons.chevron_right_rounded,
                                size: 18,
                                color: context.colors.muted,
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
  if (seconds < 60) return '$seconds 秒';
  final m = seconds ~/ 60;
  final s = seconds % 60;
  if (m < 10 && s > 0) return '$m 分 $s 秒';
  return '$m 分钟';
}

extension _HistoryScreenCards on _HistoryScreenState {
  Widget _buildTimelineRecordCard(
    BuildContext context,
    WorkoutRecord record, {
    required bool isCentered,
  }) {
    final c = context.colors;
    final muscles = record.completedSetsByExercise.keys
        .map(muscleForExercise)
        .where((m) => m != '有氧' && m != '全身')
        .toSet();
    final noteSnippet = record.selfNote?.trim().isNotEmpty == true
        ? record.selfNote!.trim()
        : record.headline?.trim().isNotEmpty == true
        ? record.headline!.trim()
        : muscles.isNotEmpty
        ? '覆盖：${muscles.take(4).join(' · ')}'
        : '点击查看本次训练复盘';

    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.panel,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isCentered ? c.accent.withValues(alpha: 0.6) : c.line,
          width: isCentered ? 1.3 : 0.9,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => SummaryScreen.fromRecord(
                record,
                store: _store,
                apiClient: widget.apiClient,
              ),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        record.planTitle?.trim().isNotEmpty == true
                            ? record.planTitle!
                            : '训练记录',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: c.text,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '删除记录',
                      constraints: const BoxConstraints(
                        minWidth: 36,
                        minHeight: 36,
                      ),
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        size: 18,
                        color: c.muted,
                      ),
                      onPressed: () => _confirmAndDelete(record),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    _RecordChip(
                      label: _durationLabel(record.durationSeconds),
                      color: c.accent,
                      bg: c.accentSoft,
                    ),
                    _RecordChip(
                      label: '${record.completedSets} 组',
                      color: c.text,
                      bg: c.panelSoft,
                    ),
                    if (muscles.isNotEmpty)
                      _RecordChip(
                        label: muscles.take(2).join('/'),
                        color: c.sage,
                        bg: c.sageSoft,
                      ),
                  ],
                ),
                const Spacer(),
                Text(
                  noteSnippet,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: c.muted, fontSize: 12, height: 1.35),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildListRecordRow(
    BuildContext context,
    WorkoutRecord record,
    int index,
  ) {
    final muscles = record.completedSetsByExercise.keys
        .map(muscleForExercise)
        .where((m) => m != '有氧' && m != '全身')
        .toSet();
    final subtitleParts = [
      _durationLabel(record.durationSeconds),
      '${record.completedSets} 组',
      if (muscles.isNotEmpty) muscles.take(3).join('/'),
    ];

    final onDanger = AppColors.contrastingOn(context.colors.danger);

    return StaggeredEntrance(
      index: index,
      child: Dismissible(
        key: ValueKey(record.id),
        direction: DismissDirection.endToStart,
        background: Container(
          alignment: Alignment.centerRight,
          padding: const EdgeInsets.symmetric(horizontal: 22),
          color: context.colors.danger,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.delete_outline_rounded, color: onDanger, size: 20),
              const SizedBox(width: 6),
              Text(
                '删除',
                style: TextStyle(
                  color: onDanger,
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
                  apiClient: widget.apiClient,
                ),
              ),
            ),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 14),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: context.colors.line)),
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
                          record.planTitle?.trim().isNotEmpty == true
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
  }
}

class _RecordChip extends StatelessWidget {
  const _RecordChip({
    required this.label,
    required this.color,
    required this.bg,
  });

  final String label;
  final Color color;
  final Color bg;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(5),
    ),
    child: Text(
      label,
      style: TextStyle(
        color: color,
        fontSize: 11,
        fontWeight: FontWeight.w700,
        fontFeatures: AppTextStyles.tabular,
      ),
    ),
  );
}
