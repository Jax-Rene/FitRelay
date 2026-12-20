import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../models/coach_memory.dart';
import '../../models/exercise_catalog.dart';
import '../../models/workout_record.dart';
import '../../services/api_client.dart';
import '../../services/local_store.dart';
import '../../theme/app_theme.dart';

class SummaryScreen extends StatefulWidget {
  const SummaryScreen({
    super.key,
    required this.completedSets,
    required this.durationSeconds,
    this.completedSetsByExercise = const {},
    this.completedAt,
    this.saveRecord = true,
    this.reviewOnly = false,
    this.setLogs = const [],
    this.planTitle,
    this.cardioMinutes = 0,
    this.endedEarly = false,
    this.savedHeadline,
    this.savedFactualMessage,
    this.store,
  });

  final int completedSets;
  final int durationSeconds;
  final Map<String, int> completedSetsByExercise;
  final DateTime? completedAt;
  final bool saveRecord;
  final bool reviewOnly;
  final List<CompletedSetLog> setLogs;
  final String? planTitle;
  final int cardioMinutes;
  final bool endedEarly;
  final String? savedHeadline;
  final String? savedFactualMessage;
  final FitRelayStore? store;

  factory SummaryScreen.fromRecord(WorkoutRecord record) => SummaryScreen(
    completedSets: record.completedSets,
    durationSeconds: record.durationSeconds,
    completedSetsByExercise: record.completedSetsByExercise,
    completedAt: record.completedAt,
    saveRecord: false,
    reviewOnly: true,
    setLogs: record.setLogs,
    planTitle: record.planTitle,
    cardioMinutes: record.cardioMinutes,
    endedEarly: record.endedEarly,
    savedHeadline: record.headline,
    savedFactualMessage: record.factualMessage,
  );

  @override
  State<SummaryScreen> createState() => _SummaryScreenState();
}

class _SummaryScreenState extends State<SummaryScreen> {
  late final FitRelayStore _store = widget.store ?? FitRelayStore();
  late String _headline;
  late String _factualMessage;
  String? _recordId;
  List<CoachMemory> _memoryCandidates = const [];

  @override
  void initState() {
    super.initState();
    _headline = widget.savedHeadline?.trim().isNotEmpty == true
        ? widget.savedHeadline!
        : _localHeadline();
    _factualMessage = widget.savedFactualMessage?.trim().isNotEmpty == true
        ? widget.savedFactualMessage!
        : '本次实际完成 ${widget.completedSets} 个有效组。';
    if (widget.saveRecord) {
      unawaited(_persistAndSummarize());
    }
  }

  Future<void> _persistAndSummarize() async {
    if (widget.completedSets <= 0 || widget.durationSeconds <= 0) return;
    final completedAt = widget.completedAt ?? DateTime.now();
    final recordId = 'workout_${completedAt.millisecondsSinceEpoch}';
    _recordId = recordId;

    // Load previous capabilities BEFORE overwriting with today's logs so
    // comparisons are strictly grounded in real prior data.
    final prevCapabilities = await _store.loadCapabilities();
    final comparableHistory = FitRelayStore.buildComparableHistory(
      widget.setLogs,
      prevCapabilities,
    );

    final record = WorkoutRecord(
      id: recordId,
      completedAt: completedAt,
      durationSeconds: widget.durationSeconds,
      completedSets: widget.completedSets,
      completedSetsByExercise: widget.completedSetsByExercise,
      planTitle: widget.planTitle,
      cardioMinutes: widget.cardioMinutes,
      endedEarly: widget.endedEarly,
      headline: _headline,
      factualMessage: _factualMessage,
      setLogs: widget.setLogs,
    );
    await _store.saveWorkoutAndDeriveStats(record);
    await _store.clearActiveSession();

    final inferredCandidates = _inferMemoryCandidates(widget.setLogs);
    if (mounted &&
        (comparableHistory.isNotEmpty || inferredCandidates.isNotEmpty)) {
      setState(() {
        if (comparableHistory.isNotEmpty) {
          _factualMessage = comparableHistory.first['fact'] ?? _factualMessage;
        }
        _memoryCandidates = inferredCandidates;
      });
    }

    final muscleSets = _muscleSets(widget.completedSetsByExercise);
    final coverage = muscleSets.map(
      (muscle, sets) => MapEntry(muscle, (sets * 28).clamp(1, 100).toDouble()),
    );
    final data = await ApiClient(store: _store).createSummary(
      seconds: widget.durationSeconds,
      completedSets: widget.completedSets,
      muscleCoverage: coverage,
      cardioMinutes: widget.cardioMinutes,
      comparableHistory: comparableHistory,
    );
    if (!mounted) return;
    final nextHeadline = (data['headline'] as String?) ?? _headline;
    final nextFact = (data['factual_message'] as String?) ?? _factualMessage;
    final remoteCandidates =
        ((data['memory_candidates'] as List<dynamic>?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map((raw) {
              final now = DateTime.now().millisecondsSinceEpoch;
              return CoachMemory(
                id: 'cand_${now}_${raw['content'].hashCode}',
                type: MemoryType.fromCode(raw['memory_type'] as String?),
                content: (raw['content'] as String?) ?? '',
                source: 'summary_ai',
                confidence:
                    ((raw['confidence'] as num?)?.toDouble() ?? 0.7).clamp(0, 1),
                status: 'candidate',
                createdAtMs: now,
                updatedAtMs: now,
              );
            })
            .where((m) => m.content.isNotEmpty)
            .toList();

    setState(() {
      _headline = nextHeadline;
      _factualMessage = nextFact;
      if (remoteCandidates.isNotEmpty) {
        _memoryCandidates = [..._memoryCandidates, ...remoteCandidates];
      }
    });
    if (_recordId != null) {
      await _store.updateRecordSummary(
        recordId: _recordId!,
        headline: nextHeadline,
        factualMessage: nextFact,
      );
    }
  }

  List<CoachMemory> _inferMemoryCandidates(List<CompletedSetLog> logs) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final heavyByExercise = <String, int>{};
    for (final log in logs) {
      if (log.effort == SetEffort.heavy) {
        heavyByExercise.update(
          log.exerciseName,
          (c) => c + 1,
          ifAbsent: () => 1,
        );
      }
    }
    return heavyByExercise.entries
        .where((e) => e.value >= 2)
        .take(2)
        .map(
          (e) => CoachMemory(
            id: 'cand_heavy_${now}_${e.key.hashCode}',
            type: MemoryType.preference,
            content: '${e.key}近期偏重，下次建议小幅下调参考重量',
            source: 'workout_effort',
            confidence: 0.75,
            status: 'candidate',
            createdAtMs: now,
            updatedAtMs: now,
          ),
        )
        .toList();
  }

  String _localHeadline() {
    if (widget.completedSets <= 0) return '今天先到这里。';
    if (widget.endedEarly) {
      return '提前完成 ${widget.completedSets} 个有效组，已全部记录。';
    }
    return '完成 ${widget.completedSets} 个有效组，训练已记录。';
  }

  @override
  Widget build(BuildContext context) {
    final hasCompletedWork = widget.completedSets > 0;
    final muscleSets = _muscleSets(widget.completedSetsByExercise);
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(22, 30, 22, 18),
                children: [
                  if (widget.reviewOnly) ...[
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.arrow_back_rounded),
                        label: const Text('训练记录'),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      width: 48,
                      height: 48,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: AppColors.sageSoft,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: AppColors.sageBorder),
                      ),
                      child: const Icon(
                        Icons.check_rounded,
                        color: AppColors.sage,
                        size: 26,
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    widget.endedEarly ? '已为你保存' : '今天完成了',
                    style: const TextStyle(
                      color: AppColors.sage,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.3,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    hasCompletedWork ? _headline : '今天先到这里，没有虚构完成数据。',
                    style: Theme.of(context).textTheme.displaySmall,
                  ),
                  const SizedBox(height: 24),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 16,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.panel,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AppColors.line),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        _Stat(
                          widget.durationSeconds < 60
                              ? '<1'
                              : '${widget.durationSeconds ~/ 60}',
                          '分钟',
                        ),
                        _Stat('${widget.completedSets}', '有效组'),
                        _Stat('${widget.completedSetsByExercise.length}', '动作'),
                        _Stat('${muscleSets.length}', '肌群'),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: AppColors.panelSoft,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AppColors.line),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '本次记录',
                          style: TextStyle(
                            color: AppColors.muted,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.5,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          hasCompletedWork
                              ? _factualMessage
                              : '本次没有完成有效组，因此不会写入训练记录。',
                          style: const TextStyle(
                            color: AppColors.text,
                            fontSize: 15,
                            height: 1.55,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_memoryCandidates.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    ..._memoryCandidates.map(
                      (candidate) => Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: AppColors.panel,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: AppColors.line),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.lightbulb_outline_rounded,
                                color: AppColors.lime,
                                size: 20,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  candidate.content,
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                              TextButton(
                                onPressed: () => setState(() {
                                  _memoryCandidates = _memoryCandidates
                                      .where((m) => m.id != candidate.id)
                                      .toList();
                                }),
                                child: const Text(
                                  '忽略',
                                  style: TextStyle(color: AppColors.muted),
                                ),
                              ),
                              TextButton(
                                onPressed: () async {
                                  await _store.saveMemory(
                                    candidate.copyWith(status: 'confirmed'),
                                  );
                                  if (!mounted) return;
                                  setState(() {
                                    _memoryCandidates = _memoryCandidates
                                        .where((m) => m.id != candidate.id)
                                        .toList();
                                  });
                                },
                                child: const Text('记住'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),
                  Text(
                    hasCompletedWork
                        ? '训练记录已优先保存在本机；教练总结会在后台更新，不会阻塞返回首页。'
                        : '总结只统计真实完成的动作和组数。',
                    style: const TextStyle(color: AppColors.muted, height: 1.6),
                  ),
                  const SizedBox(height: 18),
                  if (muscleSets.isNotEmpty)
                    _BodyCoverage(muscleSets: muscleSets)
                  else if (hasCompletedWork)
                    const Text(
                      '本次缺少动作明细，不生成肌群覆盖估算。',
                      style: TextStyle(color: AppColors.muted),
                    ),
                  if (widget.setLogs.isNotEmpty) ...[
                    const SizedBox(height: 18),
                    _SetLogSection(logs: widget.setLogs),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 8, 22, 18),
              child: FilledButton(
                onPressed: widget.reviewOnly
                    ? () => Navigator.pop(context)
                    : () => Navigator.of(
                        context,
                      ).popUntil((route) => route.isFirst),
                child: Text(widget.reviewOnly ? '返回' : '完成，回到首页'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Map<String, int> _muscleSets(Map<String, int> exerciseSets) {
  final result = <String, int>{};
  for (final entry in exerciseSets.entries) {
    if (entry.value <= 0) continue;
    final muscle = muscleForExercise(entry.key);
    if (muscle == '有氧' || muscle == '全身') continue;
    result.update(
      muscle,
      (sets) => sets + entry.value,
      ifAbsent: () => entry.value,
    );
  }
  return result;
}

class _SetLogSection extends StatelessWidget {
  const _SetLogSection({required this.logs});

  final List<CompletedSetLog> logs;

  @override
  Widget build(BuildContext context) {
    final grouped = <String, List<CompletedSetLog>>{};
    for (final log in logs) {
      final key = log.exerciseName.isNotEmpty
          ? log.exerciseName
          : exerciseNameForSlug(log.exerciseSlug);
      grouped.putIfAbsent(key, () => []).add(log);
    }
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.panel,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '组数明细',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 10),
          ...grouped.entries.map(
            (entry) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.key,
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: entry.value.map((log) {
                      final load = log.loadKg % 1 == 0
                          ? log.loadKg.toStringAsFixed(0)
                          : log.loadKg.toStringAsFixed(1);
                      final effort = log.effort != null
                          ? ' · ${log.effort!.label}'
                          : '';
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.panelSoft,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '$load kg × ${log.reps}$effort',
                          style: const TextStyle(
                            color: AppColors.muted,
                            fontSize: 11,
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BodyCoverage extends StatelessWidget {
  const _BodyCoverage({required this.muscleSets});

  final Map<String, int> muscleSets;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: AppColors.panel,
      border: Border.all(color: AppColors.line),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Column(
      children: [
        const Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              '肌群覆盖',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: AppColors.text,
              ),
            ),
            Text(
              '颜色越深，刺激越多',
              style: TextStyle(color: AppColors.muted, fontSize: 11),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: _BodyFigure(front: true, muscles: muscleSets.keys.toSet()),
            ),
            Expanded(
              child: _BodyFigure(
                front: false,
                muscles: muscleSets.keys.toSet(),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                children: muscleSets.entries.map((entry) {
                  final percentage = (entry.value * 28).clamp(1, 100);
                  return _CoverageRow(
                    entry.key,
                    '$percentage%',
                    percentage / 100,
                  );
                }).toList(),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

class _BodyFigure extends StatelessWidget {
  const _BodyFigure({required this.front, required this.muscles});
  final bool front;
  final Set<String> muscles;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      SizedBox(
        height: 145,
        child: Stack(
          fit: StackFit.expand,
          children: [
            SvgPicture.asset(
              front
                  ? 'assets/muscles/body_front.svg'
                  : 'assets/muscles/body_back.svg',
              colorFilter: const ColorFilter.mode(
                Color(0xFFC8C8C0),
                BlendMode.srcIn,
              ),
            ),
            ...(front
                    ? [
                        if (muscles.contains('腿部')) 'front_legs.svg',
                        if (muscles.contains('胸部')) 'front_chest.svg',
                        if (muscles.contains('核心')) 'front_core.svg',
                      ]
                    : [
                        if (muscles.contains('背部')) 'back_back.svg',
                        if (muscles.contains('腿部')) 'back_legs.svg',
                      ])
                .map(
                  (asset) => Opacity(
                    opacity: asset.contains('core')
                        ? .45
                        : asset.contains('chest')
                        ? .72
                        : .95,
                    child: SvgPicture.asset(
                      'assets/muscles/$asset',
                      colorFilter: const ColorFilter.mode(
                        AppColors.accent,
                        BlendMode.srcIn,
                      ),
                    ),
                  ),
                ),
          ],
        ),
      ),
      Text(
        front ? '正面' : '背面',
        style: const TextStyle(color: AppColors.muted, fontSize: 10),
      ),
    ],
  );
}

class _CoverageRow extends StatelessWidget {
  const _CoverageRow(this.label, this.value, this.opacity);
  final String label;
  final String value;
  final double opacity;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      children: [
        Opacity(
          opacity: opacity,
          child: Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: AppColors.accent,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
        ),
        const SizedBox(width: 7),
        Expanded(
          child: Text(
            label,
            style: const TextStyle(color: AppColors.muted, fontSize: 11),
          ),
        ),
        Text(
          value,
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
        ),
      ],
    ),
  );
}

class _Stat extends StatelessWidget {
  const _Stat(this.value, this.label);
  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(
          value,
          style: const TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w800,
            color: AppColors.text,
            fontFeatures: AppTextStyles.tabular,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: const TextStyle(color: AppColors.muted, fontSize: 12),
        ),
      ],
    );
  }
}
