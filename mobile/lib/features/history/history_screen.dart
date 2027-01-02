import 'package:flutter/material.dart';

import '../../models/exercise_catalog.dart';
import '../../models/training_time_zone.dart';
import '../../models/workout_record.dart';
import '../../services/api_client.dart';
import '../../services/local_store.dart';
import '../../theme/app_theme.dart';
import '../../widgets/adaptive_layout.dart';
import '../../widgets/exercise_cover.dart';
import '../../widgets/interaction_widgets.dart';
import '../../widgets/motion_widgets.dart';
import '../exercise_library/exercise_library_screen.dart';
import '../summary/summary_screen.dart';
import 'history_overview.dart';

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
  TrainingTimeZone _zone = const TrainingTimeZone.system();
  int _loadSequence = 0;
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
    final sequence = ++_loadSequence;
    final results = await Future.wait([
      _store.loadRecords(),
      _store.loadCapabilities(),
      _store.loadTrainingTimeZone(),
    ]);
    if (!mounted || sequence != _loadSequence) return;
    setState(() {
      _zone = results[2] as TrainingTimeZone;
      _records = results[0] as List<WorkoutRecord>;
      if (_focusedIndex >= _records.length) {
        _focusedIndex = _records.isEmpty ? 0 : _records.length - 1;
      }
      _capabilities = results[1] as Map<String, ExerciseCapability>;
    });
  }

  Future<void> _loadCapabilities() async {
    final sequence = ++_loadSequence;
    final caps = await _store.loadCapabilities();
    final zone = await _store.loadTrainingTimeZone();
    if (!mounted || sequence != _loadSequence) return;
    setState(() {
      _zone = zone;
      _capabilities = caps;
    });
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

  void _openRecord(WorkoutRecord record) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SummaryScreen.fromRecord(
          record,
          store: _store,
          apiClient: widget.apiClient,
        ),
      ),
    );
  }

  Widget _timeline(BuildContext context, double inset) {
    final c = context.colors;
    return Padding(
      padding: EdgeInsets.fromLTRB(inset + 12, 8, inset + 20, 8),
      child: Column(
        children: [
          Row(
            children: [
              const SizedBox(width: 8),
              RollingDigitText(
                '${_focusedIndex + 1}',
                style: TextStyle(
                  color: c.text,
                  fontSize: 17,
                  fontWeight: FontWeight.w900,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
              Text(
                ' / ${_records.length} 次',
                style: TextStyle(color: c.textSecondary, fontSize: 13),
              ),
              const Spacer(),
              Text(
                '上下滑动',
                style: TextStyle(color: c.textSecondary, fontSize: 12),
              ),
            ],
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) => SnapTimelineCards(
                itemCount: _records.length,
                initialIndex: _focusedIndex,
                cardHeight: (box.maxHeight * .54).clamp(190.0, 360.0),
                onSettledIndexChanged: (index) =>
                    setState(() => _focusedIndex = index),
                nodePrimaryLabel: (i) => _zone
                    .at(_records[i].completedAt)
                    .day
                    .toString()
                    .padLeft(2, '0'),
                nodeSecondaryLabel: (i) =>
                    '${_zone.at(_records[i].completedAt).month}月',
                cardBuilder: (context, i, centered) => _buildTimelineRecordCard(
                  context,
                  _records[i],
                  isCentered: centered,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => TrainingViewport(
    singlePane: true,
    child: LayoutBuilder(
      builder: (context, box) => _page(
        context,
        ((box.maxWidth - MediaQuery.paddingOf(context).horizontal - 760) / 2)
            .clamp(0.0, double.infinity),
      ),
    ),
  );

  Widget _page(BuildContext context, double inset) {
    final sortedCaps =
        latestByCatalogSlug(
            _capabilities,
            (cap) => cap.lastPerformedAtMs,
          ).values.toList()
          ..sort((a, b) => b.lastPerformedAtMs.compareTo(a.lastPerformedAtMs));

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('训练历史'),
          actions: [
            if (_records.isNotEmpty)
              Builder(
                builder: (context) {
                  final tabs = DefaultTabController.of(context);
                  return ListenableBuilder(
                    listenable: tabs,
                    builder: (context, _) => tabs.index == 0
                        ? TextButton.icon(
                            onPressed: () =>
                                setState(() => _timelineView = !_timelineView),
                            icon: Icon(
                              _timelineView
                                  ? Icons.view_list_outlined
                                  : Icons.view_agenda_outlined,
                              size: 18,
                            ),
                            label: Text(_timelineView ? '列表' : '时间线'),
                          )
                        : const SizedBox.shrink(),
                  );
                },
              ),
          ],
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
                ? const _HistoryEmpty('完成第一次训练后，记录会出现在这里。')
                : _timelineView
                ? _timeline(context, inset)
                : ListView.separated(
                    key: const PageStorageKey('history_records'),
                    padding: EdgeInsets.fromLTRB(
                      inset + 20,
                      16,
                      inset + 20,
                      28,
                    ),
                    itemCount: _records.length + 1,
                    separatorBuilder: (_, _) => const SizedBox(height: 2),
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        return HistoryOverview(
                          zone: _zone,
                          records: _records,
                          onOpen: _openRecord,
                        );
                      }
                      return LayoutBuilder(
                        builder: (context, box) => _buildListRecordRow(
                          context,
                          _records[index - 1],
                          index - 1,
                          wide: historyUsesColumns(context, box.maxWidth),
                        ),
                      );
                    },
                  ),
            sortedCaps.isEmpty
                ? const _HistoryEmpty('记录带重量的有效组后，动作能力会自动更新。')
                : ListView.separated(
                    key: const PageStorageKey('history_capabilities'),
                    padding: EdgeInsets.fromLTRB(
                      inset + 20,
                      14,
                      inset + 20,
                      28,
                    ),
                    itemCount: sortedCaps.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 1),
                    itemBuilder: (context, index) {
                      final cap = sortedCaps[index];
                      final entry = catalogEntryForSlug(
                        catalogSlugForExercise(cap.exerciseSlug),
                      );
                      final cover = entry?.coverAsset;
                      final date = _zone.at(
                        DateTime.fromMillisecondsSinceEpoch(
                          cap.lastPerformedAtMs,
                        ),
                      );
                      final loadLabel = cap.lastLoadKg % 1 == 0
                          ? cap.lastLoadKg.toStringAsFixed(0)
                          : cap.lastLoadKg.toStringAsFixed(1);
                      final effortLabel = cap.typicalEffort != null
                          ? ' · ${cap.typicalEffort!.label}'
                          : '';

                      return InkWell(
                        onTap: entry == null
                            ? null
                            : () => Navigator.of(context).push<void>(
                                MaterialPageRoute(
                                  builder: (_) => ExerciseDetailScreen(
                                    entry: entry,
                                    store: _store,
                                    closeLabel: '返回记录',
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
                              if (cover != null) ...[
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: SizedBox.square(
                                    dimension: 56,
                                    child: ExercisePhoto(
                                      cover,
                                      cacheWidth: 200,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                              ],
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
                                        color: context.colors.textSecondary,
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
                              if (entry != null) ...[
                                const SizedBox(width: 6),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 18,
                                  color: context.colors.muted,
                                ),
                              ],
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
    final slugs = record.completedSetsByExercise.keys;
    final cover = slugs.map(exerciseCoverAsset).whereType<String>().firstOrNull;
    final muscles = slugs
        .map(muscleForExercise)
        .where((m) => m != '有氧' && m != '全身')
        .toSet();
    final note = [
      record.selfNote?.trim(),
      record.headline?.trim(),
      if (muscles.isNotEmpty) muscles.take(4).join(' · '),
    ].whereType<String>().where((text) => text.isNotEmpty).firstOrNull;
    final title = record.planTitle?.trim();
    const radius = BorderRadius.all(Radius.circular(16));
    return ClipRRect(
      borderRadius: radius,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (cover == null)
            Image.asset(
              'assets/today/cover.webp',
              fit: BoxFit.cover,
              excludeFromSemantics: true,
            )
          else
            ExercisePhoto(
              cover,
              alignment: const Alignment(0, -.32),
              cacheWidth: 960,
            ),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0x40000000),
                  Color(0x30000000),
                  Color(0xEE000000),
                  Colors.black,
                ],
                stops: [0, .2, .8, 1],
              ),
            ),
          ),
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => _openRecord(record),
              child: LayoutBuilder(
                builder: (context, box) {
                  final large = MediaQuery.textScalerOf(context).scale(14) > 18;
                  final compact = box.maxHeight < (large ? 270 : 210);
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 12, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            if (isCentered)
                              Container(
                                width: 32,
                                height: 4,
                                color: context.colors.accent,
                              ),
                            const Spacer(),
                            IconButton(
                              tooltip: '删除记录',
                              style: IconButton.styleFrom(
                                backgroundColor: Colors.black54,
                              ),
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                size: 19,
                                color: Colors.white,
                              ),
                              onPressed: () => _confirmAndDelete(record),
                            ),
                          ],
                        ),
                        Expanded(
                          child: Align(
                            alignment: Alignment.bottomLeft,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.bottomLeft,
                              child: SizedBox(
                                width: box.maxWidth - 28,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      title?.isNotEmpty == true
                                          ? title!
                                          : '训练记录',
                                      maxLines: compact ? 1 : 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 23,
                                        fontWeight: FontWeight.w900,
                                        color: Colors.white,
                                        height: 1.2,
                                        shadows: [
                                          Shadow(
                                            color: Colors.black,
                                            blurRadius: 12,
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      '${_durationLabel(record.durationSeconds)}  /  ${record.completedSets} 组',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                        fontFeatures: AppTextStyles.tabular,
                                      ),
                                    ),
                                    if (!compact && note != null) ...[
                                      const SizedBox(height: 6),
                                      Text(
                                        note,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.white70,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ],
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
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildListRecordRow(
    BuildContext context,
    WorkoutRecord record,
    int index, {
    required bool wide,
  }) {
    final completedAt = _zone.at(record.completedAt);
    final muscles = record.completedSetsByExercise.keys
        .map(muscleForExercise)
        .where((m) => m != '有氧' && m != '全身')
        .toSet();
    final c = context.colors;
    final cover = wide
        ? record.completedSetsByExercise.keys
              .map(exerciseCoverAsset)
              .whereType<String>()
              .firstOrNull
        : null;
    final subtitleParts = [
      if (wide)
        MaterialLocalizations.of(context).formatTimeOfDay(
          TimeOfDay.fromDateTime(completedAt),
          alwaysUse24HourFormat: true,
        )
      else ...[
        _durationLabel(record.durationSeconds),
        '${record.completedSets} 组',
      ],
      if (muscles.isNotEmpty) muscles.take(3).join('/'),
    ];
    final metricStyle = TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w700,
      color: c.text,
      fontFeatures: AppTextStyles.tabular,
    );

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
            onTap: () => _openRecord(record),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 14),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: context.colors.line)),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: (MediaQuery.textScalerOf(
                      context,
                    ).scale(36)).clamp(44.0, 76.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          completedAt.day.toString().padLeft(2, '0'),
                          style: TextStyle(
                            color: context.colors.text,
                            fontSize: 23,
                            fontWeight: FontWeight.w900,
                            fontStyle: FontStyle.italic,
                            height: 1.05,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                        ),
                        Text(
                          '${completedAt.month}月',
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
                  if (wide) ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(9),
                      child: SizedBox(
                        width: 76,
                        height: 56,
                        child: cover != null
                            ? ExercisePhoto(cover, cacheWidth: 240)
                            : Image.asset(
                                'assets/today/panorama.webp',
                                fit: BoxFit.cover,
                                excludeFromSemantics: true,
                              ),
                      ),
                    ),
                    const SizedBox(width: 14),
                  ],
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
                            color: context.colors.textSecondary,
                            fontSize: 12,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (wide) ...[
                    SizedBox(
                      width: 120,
                      child: Text(
                        _durationLabel(record.durationSeconds),
                        textAlign: TextAlign.end,
                        style: metricStyle,
                      ),
                    ),
                    SizedBox(
                      width: 90,
                      child: Text(
                        '${record.completedSets} 组',
                        textAlign: TextAlign.end,
                        style: metricStyle,
                      ),
                    ),
                    const SizedBox(width: 24),
                  ],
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

class _HistoryEmpty extends StatelessWidget {
  const _HistoryEmpty(this.message);
  final String message;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Image.asset(
                'assets/today/panorama.webp',
                excludeFromSemantics: true,
                fit: BoxFit.cover,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              message,
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 14,
                height: 1.5,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    ),
  );
}
