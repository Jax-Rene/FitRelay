import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/coach_memory.dart';
import '../../models/course_pack.dart';
import '../../models/exercise_catalog.dart';
import '../../models/workout_plan.dart';
import '../../models/set_timer.dart';
import '../../models/workout_record.dart';
import '../../services/account_preferences.dart';
import '../../services/api_client.dart';
import '../../services/local_store.dart';
import '../../theme/app_theme.dart';
import '../../widgets/coach_companion.dart';
import '../../widgets/editorial_widgets.dart';
import '../../widgets/instrument_widgets.dart';
import '../../widgets/motion_widgets.dart';
import '../../widgets/muscle_body_map.dart';
import '../course_packs/course_packs_screen.dart';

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
    this.performedExercises = const [],
    this.planTitle,
    this.cardioMinutes = 0,
    this.endedEarly = false,
    this.savedHeadline,
    this.savedFactualMessage,
    this.savedMoodTag,
    this.savedSelfNote,
    this.savedCoachComment,
    this.recordId,
    this.store,
    this.apiClient,
  });

  final int completedSets;
  final int durationSeconds;
  final Map<String, int> completedSetsByExercise;
  final DateTime? completedAt;
  final bool saveRecord;
  final bool reviewOnly;
  final List<CompletedSetLog> setLogs;
  final List<WorkoutExercise> performedExercises;
  final String? planTitle;
  final int cardioMinutes;
  final bool endedEarly;
  final String? savedHeadline;
  final String? savedFactualMessage;
  final String? savedMoodTag;
  final String? savedSelfNote;
  final String? savedCoachComment;
  final String? recordId;
  final FitRelayStore? store;
  final ApiClient? apiClient;

  factory SummaryScreen.fromRecord(
    WorkoutRecord record, {
    FitRelayStore? store,
    ApiClient? apiClient,
  }) => SummaryScreen(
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
    savedMoodTag: record.moodTag,
    savedSelfNote: record.selfNote,
    savedCoachComment: record.coachComment,
    recordId: record.id,
    store: store,
    apiClient: apiClient,
  );

  @override
  State<SummaryScreen> createState() => _SummaryScreenState();
}

class _SummaryScreenState extends State<SummaryScreen> {
  late final FitRelayStore _store = widget.store ?? FitRelayStore();
  late final ApiClient _apiClient =
      widget.apiClient ?? ApiClient(store: _store);
  late final int _sessionEpoch;
  late String _headline;
  late String _factualMessage;
  late String _coachComment;
  String? _selectedMoodTag;
  String? _selfNote;
  bool _commentLoading = false;
  bool _initialCommentPending = false;
  int _commentSeq = 0;
  String? _recordId;
  bool _savedAsPack = false;
  DateTime? _reviewDate;
  List<CoachMemory> _memoryCandidates = const [];
  List<({String name, double loadKg, String effort, double diffKg})>
  _prHighlights = const [];
  List<String> _nextPlanHints = const [];

  bool get _isStaleSession => _sessionEpoch != AccountPreferences.currentEpoch;

  @override
  void initState() {
    super.initState();
    _sessionEpoch = AccountPreferences.currentEpoch;
    _recordId = widget.recordId;
    final completedAt = widget.completedAt;
    if (widget.reviewOnly && completedAt != null) {
      unawaited(
        _store.loadTrainingTimeZone().then((zone) {
          if (mounted && !_isStaleSession) {
            setState(() => _reviewDate = zone.at(completedAt));
          }
        }),
      );
    }
    _selectedMoodTag = widget.savedMoodTag;
    _selfNote = widget.savedSelfNote;
    _headline = widget.savedHeadline?.trim().isNotEmpty == true
        ? widget.savedHeadline!
        : _localHeadline();
    _factualMessage = widget.savedFactualMessage?.trim().isNotEmpty == true
        ? widget.savedFactualMessage!
        : '本次实际完成 ${widget.completedSets} 个有效组。';
    _coachComment = widget.savedCoachComment?.trim().isNotEmpty == true
        ? widget.savedCoachComment!
        : buildLocalCoachComment(
            completedSets: widget.completedSets,
            moodTag: _selectedMoodTag,
            selfNote: _selfNote,
          );
    _initialCommentPending =
        widget.saveRecord &&
        widget.completedSets > 0 &&
        _store.hasRemoteSync &&
        (widget.savedCoachComment?.trim().isEmpty ?? true);
    if (widget.saveRecord) {
      unawaited(_persistAndSummarize());
    } else {
      unawaited(_buildNextPlanHints());
    }
  }

  Future<void> _buildNextPlanHints() async {
    if (_isStaleSession) return;
    final profile = await _store.loadProfile();
    if (!mounted || _isStaleSession) return;
    final hints = <String>[];
    final seenSlugs = <String>{};
    for (final log in widget.setLogs.reversed) {
      if (log.loadKg <= 0 || !seenSlugs.add(log.exerciseSlug)) continue;
      final name = exerciseDisplayName(
        log.exerciseSlug,
        fallbackName: log.exerciseName,
      );
      final w = log.loadKg % 1 == 0
          ? log.loadKg.toStringAsFixed(0)
          : log.loadKg.toStringAsFixed(1);
      if (log.effort == SetEffort.heavy) {
        hints.add('$name 本次偏重，下次先稳住 $w kg 或小幅下调');
      } else {
        hints.add('$name 下次起始重量：$w kg');
      }
      if (hints.length >= 2) break;
    }
    if (profile.limitation != '暂无' && profile.limitation.isNotEmpty) {
      hints.add('已记录需留意的部位：${profile.limitation}');
    }
    if (hints.isNotEmpty) {
      setState(() => _nextPlanHints = hints);
    }
  }

  Future<void> _persistAndSummarize() async {
    if (widget.completedSets <= 0 ||
        widget.durationSeconds <= 0 ||
        _isStaleSession) {
      return;
    }
    final completedAt = widget.completedAt ?? DateTime.now();
    final recordId = 'workout_${completedAt.millisecondsSinceEpoch}';
    _recordId = recordId;

    final prevCapabilities = await _store.loadCapabilities();
    // Do not drop persistence on !mounted while still in the same account.
    if (_isStaleSession) return;
    final comparableHistory = FitRelayStore.buildComparableHistory(
      widget.setLogs,
      prevCapabilities,
    );

    // Detect real PRs beaten in this session compared to prior recorded best.
    final prs =
        <({String name, double loadKg, String effort, double diffKg})>[];
    final bestBySlug = <String, CompletedSetLog>{};
    for (final log in widget.setLogs) {
      if (log.loadKg <= 0) continue;
      final existing = bestBySlug[log.exerciseSlug];
      if (existing == null || log.loadKg > existing.loadKg) {
        bestBySlug[log.exerciseSlug] = log;
      }
    }
    for (final entry in bestBySlug.entries) {
      final prev = prevCapabilities[entry.key];
      if (prev != null &&
          prev.lastLoadKg > 0 &&
          entry.value.loadKg > prev.lastLoadKg) {
        prs.add((
          name: exerciseDisplayName(
            entry.key,
            fallbackName: entry.value.exerciseName,
          ),
          loadKg: entry.value.loadKg,
          effort: (entry.value.durationSeconds ?? 0) > 0
              ? '· ${formatSetDuration(entry.value.durationSeconds!)}'
              : '× ${entry.value.reps}',
          diffKg: entry.value.loadKg - prev.lastLoadKg,
        ));
      }
    }
    if (mounted && prs.isNotEmpty) {
      setState(() => _prHighlights = prs);
    }
    if (mounted) {
      unawaited(_buildNextPlanHints());
    }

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
    if (_isStaleSession) return;
    await _store.clearActiveSession();
    if (!mounted || _isStaleSession) return;

    final inferredCandidates = _inferMemoryCandidates(widget.setLogs);
    if (comparableHistory.isNotEmpty || inferredCandidates.isNotEmpty) {
      setState(() {
        if (comparableHistory.isNotEmpty) {
          _factualMessage = comparableHistory.first['fact'] ?? _factualMessage;
        }
        _memoryCandidates = inferredCandidates;
      });
    }

    final muscleSets = _muscleSets(widget.completedSetsByExercise);
    final coverage = muscleSets.map(
      (muscle, sets) => MapEntry(muscle, _coveragePercent(sets).toDouble()),
    );
    Map<String, dynamic> data;
    try {
      data = await _apiClient
          .createSummary(
            seconds: widget.durationSeconds,
            completedSets: widget.completedSets,
            muscleCoverage: coverage,
            cardioMinutes: widget.cardioMinutes,
            comparableHistory: comparableHistory,
            moodTag: _selectedMoodTag,
            selfNote: _selfNote,
            planTitle: widget.planTitle,
          )
          .timeout(const Duration(seconds: 4));
    } catch (_) {
      data = const <String, dynamic>{};
    }
    if (!mounted || _isStaleSession) return;
    final nextHeadline = (data['headline'] as String?) ?? _headline;
    final nextFact = (data['factual_message'] as String?) ?? _factualMessage;
    final nextComment =
        (data['coach_comment'] as String?)?.trim().isNotEmpty == true
        ? (data['coach_comment'] as String).trim()
        : buildLocalCoachComment(
            completedSets: widget.completedSets,
            moodTag: _selectedMoodTag,
            selfNote: _selfNote,
          );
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
                confidence: ((raw['confidence'] as num?)?.toDouble() ?? 0.7)
                    .clamp(0, 1),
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
      _coachComment = nextComment;
      _initialCommentPending = false;
      _commentSeq++;
      if (remoteCandidates.isNotEmpty) {
        _memoryCandidates = [..._memoryCandidates, ...remoteCandidates];
      }
    });
    if (_recordId != null && !_isStaleSession) {
      await _store.updateRecordSummary(
        recordId: _recordId!,
        headline: nextHeadline,
        factualMessage: nextFact,
        moodTag: _selectedMoodTag,
        selfNote: _selfNote,
        coachComment: nextComment,
      );
    }
  }

  Future<void> _onSelectMoodSticker(WorkoutMoodSticker sticker) async {
    if (_isStaleSession) return;
    setState(() {
      _selectedMoodTag = sticker.code;
      _coachComment = buildLocalCoachComment(
        completedSets: widget.completedSets,
        moodTag: sticker.code,
        selfNote: _selfNote,
      );
      _commentSeq++;
    });
    await _persistReflectionAndRefreshComment();
  }

  Future<void> _openSelfNoteSheet() async {
    if (_isStaleSession) return;
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.colors.panel,
      builder: (_) => _SelfNoteSheet(initialNote: _selfNote ?? ''),
    );
    if (result == null || !mounted || _isStaleSession) return;
    final trimmed = result.trim();
    setState(() {
      _selfNote = trimmed;
      _coachComment = buildLocalCoachComment(
        completedSets: widget.completedSets,
        moodTag: _selectedMoodTag,
        selfNote: trimmed,
      );
      _commentSeq++;
    });
    await _persistReflectionAndRefreshComment();
  }

  Future<void> _persistReflectionAndRefreshComment() async {
    if (_isStaleSession) return;
    final recordId = _recordId;
    if (recordId != null) {
      await _store.updateRecordSummary(
        recordId: recordId,
        moodTag: _selectedMoodTag,
        selfNote: _selfNote,
        coachComment: _coachComment,
      );
      if (_isStaleSession) return;
    }
    await _store.clearCachedCoachGreeting();
    if (!mounted ||
        _isStaleSession ||
        !_store.hasRemoteSync ||
        widget.completedSets <= 0) {
      return;
    }

    setState(() => _commentLoading = true);
    try {
      final muscleSets = _muscleSets(widget.completedSetsByExercise);
      final coverage = muscleSets.map(
        (muscle, sets) => MapEntry(muscle, _coveragePercent(sets).toDouble()),
      );
      final data = await _apiClient.createSummary(
        seconds: widget.durationSeconds,
        completedSets: widget.completedSets,
        muscleCoverage: coverage,
        cardioMinutes: widget.cardioMinutes,
        moodTag: _selectedMoodTag,
        selfNote: _selfNote,
        planTitle: widget.planTitle,
      );
      if (!mounted || _isStaleSession) return;
      final nextComment = (data['coach_comment'] as String?)?.trim();
      if (nextComment != null && nextComment.isNotEmpty) {
        setState(() {
          _coachComment = nextComment;
          _commentSeq++;
        });
        if (recordId != null && !_isStaleSession) {
          await _store.updateRecordSummary(
            recordId: recordId,
            coachComment: nextComment,
          );
        }
      }
    } finally {
      if (mounted && !_isStaleSession) {
        setState(() => _commentLoading = false);
      }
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

  Future<void> _confirmAndDeleteRecord() async {
    final id = widget.recordId;
    if (id == null || _isStaleSession) return;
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
    if (confirmed != true || !mounted || _isStaleSession) return;
    await _store.deleteRecord(id);
    if (!mounted || _isStaleSession) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('已删除训练记录')));
    Navigator.of(context).pop(true);
  }

  Future<void> _saveAsCoursePack() async {
    if (_isStaleSession) return;
    final presets = await _store.loadExercisePresets();
    if (!mounted || _isStaleSession) return;
    final capabilities = await _store.loadCapabilities();
    if (!mounted || _isStaleSession) return;
    final exercises = deriveExercisesForCoursePack(
      performedExercises: widget.performedExercises,
      setLogs: widget.setLogs,
      completedSetsByExercise: widget.completedSetsByExercise,
      presets: presets,
      capabilities: capabilities,
    );
    if (exercises.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('当前训练缺少动作明细，无法保存为课程包'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    final saved = await showSaveCoursePackSheet(
      context,
      store: _store,
      exercises: exercises,
      suggestedName: widget.planTitle,
    );
    if (saved == null || !mounted || _isStaleSession) return;
    setState(() => _savedAsPack = true);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          _store.lastMutationSynced
              ? '已保存课程包「${saved.name}」并同步云端'
              : '已保存课程包「${saved.name}」，下次可在首页快速开练',
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _closeSummary() {
    if (_isStaleSession) return;
    if (widget.reviewOnly) {
      Navigator.pop(context);
    } else {
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
  }

  @override
  Widget build(BuildContext context) {
    final date = _reviewDate;
    final hasCompletedWork = widget.completedSets > 0;
    final muscleSets = _muscleSets(widget.completedSetsByExercise);
    final performedSlugs = _performedExerciseSlugs(
      widget.completedSetsByExercise,
      widget.setLogs,
    );
    final timedWork = _timedWorkSummary(widget.setLogs);
    final showTimedFourthMetric =
        hasCompletedWork && muscleSets.isEmpty && timedWork.totalSeconds > 0;
    final showTimedWorkNote =
        hasCompletedWork && muscleSets.isNotEmpty && timedWork.totalSeconds > 0;
    final hasUntimedWork =
        widget.completedSets > timedWork.timedSets ||
        widget.setLogs.any((log) => (log.durationSeconds ?? 0) <= 0);

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
                children: [
                  if (widget.reviewOnly) ...[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        TextButton.icon(
                          onPressed: _closeSummary,
                          style: TextButton.styleFrom(
                            padding: EdgeInsets.zero,
                            minimumSize: const Size(0, 36),
                          ),
                          icon: const Icon(Icons.arrow_back_rounded, size: 18),
                          label: const Text('训练记录'),
                        ),
                        if (widget.recordId != null)
                          TextButton.icon(
                            onPressed: _confirmAndDeleteRecord,
                            style: TextButton.styleFrom(
                              foregroundColor: context.colors.danger,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                              minimumSize: const Size(0, 36),
                            ),
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              size: 18,
                            ),
                            label: const Text('删除'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                  ],
                  // Flat Editorial Completion Header
                  StaggeredEntrance(
                    index: 0,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (widget.reviewOnly && date != null)
                          Row(
                            children: [
                              Container(
                                width: 4,
                                height: 15,
                                color: context.colors.accent,
                              ),
                              const SizedBox(width: 9),
                              Expanded(
                                child: Text(
                                  [
                                    '${date.year} 年 ${date.month} 月 ${date.day} 日',
                                    if (widget.planTitle?.trim().isNotEmpty ==
                                        true)
                                      widget.planTitle!.trim(),
                                    if (widget.endedEarly) '提前结束',
                                  ].join('  /  '),
                                  style: TextStyle(
                                    color: context.colors.textSecondary,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    fontFeatures: AppTextStyles.tabular,
                                  ),
                                ),
                              ),
                            ],
                          )
                        else
                          Row(
                            children: [
                              CompletionSparkBurst(
                                playOnMount:
                                    !widget.reviewOnly && hasCompletedWork,
                                size: 42,
                                color: context.colors.sage,
                                secondaryColor: context.colors.accent,
                                child: Icon(
                                  hasCompletedWork
                                      ? Icons.check_circle_rounded
                                      : Icons.pause_circle_outline_rounded,
                                  color: hasCompletedWork
                                      ? context.colors.sage
                                      : context.colors.muted,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                widget.endedEarly ? '已为你保存' : '今天完成了',
                                style: TextStyle(
                                  color: hasCompletedWork
                                      ? context.colors.sage
                                      : context.colors.muted,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        const SizedBox(height: 8),
                        SmoothReveal(
                          child: Text(
                            hasCompletedWork ? _headline : '今天先到这里，还没有记录组数。',
                            key: ValueKey(_headline),
                            style: TextStyle(
                              color: context.colors.text,
                              fontSize: 24,
                              height: 1.25,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  // Flat 4-Column Hairline Metric Strip with exact wall and timed durations.
                  HairlineMetricStrip(
                    items: [
                      (
                        value: _formatSummaryDurationValue(
                          widget.durationSeconds,
                        ),
                        label: '总用时',
                      ),
                      (value: '${widget.completedSets}', label: '有效组'),
                      (value: '${performedSlugs.length}', label: '动作'),
                      if (showTimedFourthMetric)
                        (
                          value: _formatSummaryDurationValue(
                            timedWork.totalSeconds,
                          ),
                          label: '运动计时',
                        )
                      else
                        (value: '${muscleSets.length}', label: '肌群'),
                    ],
                    valueColors: [null, context.colors.accent, null, null],
                    valueFontSize: 22,
                    verticalPadding: 12,
                    animateValues: false,
                  ),
                  if (showTimedWorkNote) ...[
                    const SizedBox(height: 10),
                    Row(
                      key: const ValueKey('summary_timed_work_note'),
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Icon(
                            Icons.timer_outlined,
                            size: 14,
                            color: context.colors.muted,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            hasUntimedWork
                                ? '其中计时训练累计 ${formatSetDuration(timedWork.totalSeconds)}'
                                : '计时训练累计 ${formatSetDuration(timedWork.totalSeconds)}',
                            style: TextStyle(
                              color: context.colors.muted,
                              fontSize: 12,
                              height: 1.4,
                              fontWeight: FontWeight.w600,
                              fontFeatures: AppTextStyles.tabular,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (_prHighlights.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    for (final pr in _prHighlights.take(2))
                      Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: context.colors.accentSoft,
                          borderRadius: BorderRadius.circular(AppRadius.md),
                          border: Border.all(
                            color: context.colors.accent.withValues(alpha: 0.4),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.emoji_events_rounded,
                              color: context.colors.accent,
                              size: 20,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '新纪录 · ${pr.name} ${pr.loadKg % 1 == 0 ? pr.loadKg.toStringAsFixed(0) : pr.loadKg.toStringAsFixed(1)} kg ${pr.effort}',
                                    style: TextStyle(
                                      color: context.colors.text,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      fontFeatures: AppTextStyles.tabular,
                                    ),
                                  ),
                                  Text(
                                    '比上次多 ${pr.diffKg % 1 == 0 ? pr.diffKg.toStringAsFixed(0) : pr.diffKg.toStringAsFixed(1)} kg',
                                    style: TextStyle(
                                      color: context.colors.accent,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      fontFeatures: AppTextStyles.tabular,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                  const SizedBox(height: 18),
                  // Editorial Review Note
                  StaggeredEntrance(
                    index: 2,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '本次复盘',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: context.colors.muted,
                          ),
                        ),
                        const SizedBox(height: 6),
                        SmoothReveal(
                          child: Text(
                            hasCompletedWork
                                ? _factualMessage
                                : '本次没有完成有效组，因此不会写入训练记录。',
                            key: ValueKey(_factualMessage),
                            style: TextStyle(
                              color: context.colors.text,
                              fontSize: 15,
                              height: 1.55,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (hasCompletedWork) ...[
                    const SizedBox(height: 18),
                    StaggeredEntrance(
                      index: 2,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          CoachCompanionAvatar(
                            mood: _selectedMoodTag == 'tough'
                                ? CoachMood.rest
                                : CoachMood.proud,
                            size: 46,
                            triggerKey: _commentSeq,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: HandDrawnSpeechCard(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Text(
                                        'Kimo 点评',
                                        style: TextStyle(
                                          color: context.colors.accent,
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                      if (_commentLoading) ...[
                                        const SizedBox(width: 6),
                                        Text(
                                          'Kimo 正在写点评…',
                                          style: TextStyle(
                                            color: context.colors.muted,
                                            fontSize: 10.5,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  if (_initialCommentPending)
                                    Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Container(
                                          height: 12,
                                          width: double.infinity,
                                          decoration: BoxDecoration(
                                            color: context.colors.panelSoft,
                                            borderRadius: BorderRadius.circular(
                                              6,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 6),
                                        Container(
                                          height: 12,
                                          width: 160,
                                          decoration: BoxDecoration(
                                            color: context.colors.panelSoft,
                                            borderRadius: BorderRadius.circular(
                                              6,
                                            ),
                                          ),
                                        ),
                                      ],
                                    )
                                  else
                                    SmoothReveal(
                                      child: Text(
                                        _coachComment,
                                        key: ValueKey(_coachComment),
                                        style: TextStyle(
                                          color: context.colors.text,
                                          fontSize: 13.5,
                                          height: 1.5,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      widget.reviewOnly ? '本次状态贴纸' : '今日状态贴纸',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: context.colors.muted,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: WorkoutMoodSticker.values.map((sticker) {
                        final selected =
                            _selectedMoodTag == sticker.code ||
                            _selectedMoodTag == sticker.label;
                        return TactilePress(
                          haptic: true,
                          child: ChoiceChip(
                            avatar: HandDrawnMoodIcon(
                              sticker: sticker,
                              size: 15,
                              color: selected
                                  ? context.colors.accent
                                  : context.colors.muted,
                            ),
                            label: Text(sticker.label),
                            selected: selected,
                            onSelected: (_) => _onSelectMoodSticker(sticker),
                          ),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 14),
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: _openSelfNoteSheet,
                      child: HandDrawnSpeechCard(
                        showTail: false,
                        backgroundColor: context.colors.panelSoft,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 13,
                          vertical: 11,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.edit_note_rounded,
                              size: 19,
                              color: context.colors.accent,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                (_selfNote?.trim().isNotEmpty ?? false)
                                    ? _selfNote!.trim()
                                    : '给下次自己留张小纸条（比如：右肩有点紧，下次多热身）',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: (_selfNote?.trim().isNotEmpty ?? false)
                                      ? context.colors.text
                                      : context.colors.muted,
                                  height: 1.4,
                                ),
                              ),
                            ),
                            Icon(
                              Icons.chevron_right_rounded,
                              size: 18,
                              color: context.colors.muted,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  if (hasCompletedWork && muscleSets.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    StaggeredEntrance(
                      index: 2,
                      child: _SummaryMuscleChamber(
                        muscleSets: muscleSets,
                        reviewOnly: widget.reviewOnly,
                      ),
                    ),
                  ],
                  SmoothReveal(
                    child: _memoryCandidates.isNotEmpty
                        ? Padding(
                            key: ValueKey(
                              'cands_${_memoryCandidates.map((e) => e.id).join('_')}',
                            ),
                            padding: const EdgeInsets.only(top: 14),
                            child: Column(
                              children: [
                                Divider(height: 1, color: context.colors.line),
                                for (
                                  var i = 0;
                                  i < _memoryCandidates.length;
                                  i++
                                ) ...[
                                  if (i > 0)
                                    Divider(
                                      height: 1,
                                      color: context.colors.line,
                                    ),
                                  _MemoryCandidateRow(
                                    candidate: _memoryCandidates[i],
                                    onIgnore: () {
                                      if (_isStaleSession) return;
                                      setState(() {
                                        _memoryCandidates = _memoryCandidates
                                            .where(
                                              (m) =>
                                                  m.id !=
                                                  _memoryCandidates[i].id,
                                            )
                                            .toList();
                                      });
                                    },
                                    onConfirm: () async {
                                      if (_isStaleSession) return;
                                      final cand = _memoryCandidates[i];
                                      await _store.saveMemory(
                                        cand.copyWith(status: 'confirmed'),
                                      );
                                      if (!mounted || _isStaleSession) return;
                                      setState(() {
                                        _memoryCandidates = _memoryCandidates
                                            .where((m) => m.id != cand.id)
                                            .toList();
                                      });
                                    },
                                  ),
                                ],
                                Divider(height: 1, color: context.colors.line),
                              ],
                            ),
                          )
                        : const SizedBox.shrink(key: ValueKey('no_cands')),
                  ),
                  if (_nextPlanHints.isNotEmpty && hasCompletedWork) ...[
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: context.colors.panel,
                        borderRadius: BorderRadius.circular(AppRadius.lg),
                        border: Border.all(color: context.colors.line),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '下次我会这样调整',
                            style: TextStyle(
                              color: context.colors.text,
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          for (final hint in _nextPlanHints)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 3),
                              child: Text(
                                '· $hint',
                                style: TextStyle(
                                  color: context.colors.textSecondary,
                                  fontSize: 13,
                                  height: 1.45,
                                  fontFeatures: AppTextStyles.tabular,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                  if (muscleSets.isNotEmpty &&
                      (!widget.reviewOnly || !hasCompletedWork)) ...[
                    const SizedBox(height: 22),
                    StaggeredEntrance(
                      index: 3,
                      child: _BodyCoverage(muscleSets: muscleSets),
                    ),
                  ] else if (muscleSets.isEmpty && hasCompletedWork) ...[
                    const SizedBox(height: 22),
                    StaggeredEntrance(
                      index: 3,
                      child: Text(
                        _emptyMuscleCoverageNotice(
                          performedSlugs: performedSlugs,
                          setLogs: widget.setLogs,
                        ),
                        style: TextStyle(color: context.colors.muted),
                      ),
                    ),
                  ],
                  if (widget.setLogs.isNotEmpty) ...[
                    const SizedBox(height: 22),
                    StaggeredEntrance(
                      index: 4,
                      child: _SetLogSection(logs: widget.setLogs),
                    ),
                  ],
                ],
              ),
            ),
            Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: context.colors.panel,
                boxShadow: [
                  BoxShadow(
                    color: context.colors.barShadowColor,
                    blurRadius: 16,
                    offset: const Offset(0, -4),
                  ),
                ],
              ),
              child: SafeArea(
                top: false,
                left: false,
                right: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                  child: _buildFooterActions(
                    context,
                    hasCompletedWork &&
                        (widget.performedExercises.isNotEmpty ||
                            widget.setLogs.isNotEmpty ||
                            widget.completedSetsByExercise.isNotEmpty),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFooterActions(BuildContext context, bool showSavePackAction) {
    final primaryLabel = widget.reviewOnly ? '返回' : '完成，回到首页';

    Widget buildPrimaryButton({required bool expandWidth}) => TactilePress(
      haptic: true,
      child: FilledButton(
        onPressed: _closeSummary,
        style: FilledButton.styleFrom(
          backgroundColor: context.colors.accent,
          foregroundColor: context.colors.onAccent,
          minimumSize: Size(expandWidth ? double.infinity : 0, 52),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        ),
        child: Text(primaryLabel, textAlign: TextAlign.center),
      ),
    );

    if (!showSavePackAction) {
      return buildPrimaryButton(expandWidth: true);
    }

    final secondaryLabel = _savedAsPack ? '已存课程包 ✓' : '存为课程包';
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = 10.0;
        const horizontalPadding = 14.0;
        // Account for horizontal padding plus border and font-metric slack so
        // both labels stay intact without ellipsis in single-row mode.
        const chromeWidth = horizontalPadding * 2 + 8.0;
        final theme = Theme.of(context);
        final baseStyle = DefaultTextStyle.of(
          context,
        ).style.merge(theme.textTheme.labelLarge);
        final secondaryStyle = baseStyle.merge(
          theme.outlinedButtonTheme.style?.textStyle?.resolve(
            const <WidgetState>{},
          ),
        );
        final primaryStyle = baseStyle.merge(
          theme.filledButtonTheme.style?.textStyle?.resolve(
            const <WidgetState>{},
          ),
        );
        final secondaryMin =
            AppTextStyles.singleLineWidth(
              context,
              secondaryLabel,
              secondaryStyle,
            ).ceilToDouble() +
            chromeWidth;
        final primaryMin =
            AppTextStyles.singleLineWidth(
              context,
              primaryLabel,
              primaryStyle,
            ).ceilToDouble() +
            chromeWidth;
        final availableWidth = constraints.maxWidth;
        final fitsSingleRow =
            !availableWidth.isFinite ||
            secondaryMin + gap + primaryMin <= availableWidth;

        Widget buildSecondaryButton({required bool expandWidth}) =>
            OutlinedButton(
              onPressed: _saveAsCoursePack,
              style: OutlinedButton.styleFrom(
                minimumSize: Size(expandWidth ? double.infinity : 0, 52),
                padding: const EdgeInsets.symmetric(
                  horizontal: horizontalPadding,
                  vertical: 12,
                ),
              ),
              child: Text(secondaryLabel, textAlign: TextAlign.center),
            );

        if (!fitsSingleRow) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              buildPrimaryButton(expandWidth: true),
              const SizedBox(height: 10),
              buildSecondaryButton(expandWidth: true),
            ],
          );
        }

        final extra = availableWidth.isFinite
            ? (availableWidth - gap - secondaryMin - primaryMin).clamp(
                0.0,
                double.infinity,
              )
            : 0.0;
        final secondaryWidth = (secondaryMin + extra * 0.35).floorToDouble();

        return Row(
          children: [
            SizedBox(
              width: secondaryWidth,
              child: buildSecondaryButton(expandWidth: availableWidth.isFinite),
            ),
            const SizedBox(width: gap),
            Expanded(
              child: buildPrimaryButton(expandWidth: availableWidth.isFinite),
            ),
          ],
        );
      },
    );
  }
}

class _MemoryCandidateRow extends StatelessWidget {
  const _MemoryCandidateRow({
    required this.candidate,
    required this.onIgnore,
    required this.onConfirm,
  });

  final CoachMemory candidate;
  final VoidCallback onIgnore;
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Row(
      children: [
        Icon(
          Icons.lightbulb_outline_rounded,
          size: 16,
          color: context.colors.accent,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            candidate.content,
            style: TextStyle(fontSize: 13, color: context.colors.text),
          ),
        ),
        TextButton(
          onPressed: onIgnore,
          style: TextButton.styleFrom(
            minimumSize: const Size(44, 34),
            foregroundColor: context.colors.muted,
          ),
          child: const Text('忽略', style: TextStyle(fontSize: 12)),
        ),
        TextButton(
          onPressed: onConfirm,
          style: TextButton.styleFrom(
            minimumSize: const Size(44, 34),
            foregroundColor: context.colors.accent,
          ),
          child: const Text('记住', style: TextStyle(fontSize: 12)),
        ),
      ],
    ),
  );
}

String _formatSummaryDurationValue(int seconds) {
  final clamped = seconds < 0 ? 0 : seconds;
  if (clamped < 60) return '$clamped秒';
  final m = clamped ~/ 60;
  final s = clamped % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}

Set<String> _performedExerciseSlugs(
  Map<String, int> completedSetsByExercise,
  List<CompletedSetLog> setLogs,
) => {
  for (final entry in completedSetsByExercise.entries)
    if (entry.value > 0 && entry.key.trim().isNotEmpty) entry.key,
  for (final log in setLogs)
    if (log.exerciseSlug.trim().isNotEmpty) log.exerciseSlug,
};

// Accumulate only explicit positive logged durations; never invent from wall time or cardioMinutes.
({int totalSeconds, int timedSets}) _timedWorkSummary(
  List<CompletedSetLog> logs,
) {
  var totalSeconds = 0;
  var timedSets = 0;
  for (final log in logs) {
    final seconds = log.durationSeconds;
    if (seconds != null && seconds > 0) {
      totalSeconds += seconds;
      timedSets++;
    }
  }
  return (totalSeconds: totalSeconds, timedSets: timedSets);
}

String _emptyMuscleCoverageNotice({
  required Set<String> performedSlugs,
  required List<CompletedSetLog> setLogs,
}) {
  if (performedSlugs.isEmpty && setLogs.isEmpty) {
    return '本次缺少动作明细，不生成肌群覆盖估算。';
  }
  final allCardio =
      performedSlugs.isNotEmpty &&
      performedSlugs.every(
        (slug) => isCardioExercise(slug) || muscleForExercise(slug) == '有氧',
      );
  if (allCardio) {
    if (setLogs.any((log) => (log.durationSeconds ?? 0) > 0)) {
      return '总用时包含暂停和休息，运动计时只累计已记录的组。';
    }
    return '本次为有氧训练，不统计单个肌群。';
  }
  return '本次动作未区分具体肌群。';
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
    final entries = grouped.entries.toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const EditorialSectionHeader(title: '组数明细'),
        const SizedBox(height: 8),
        Divider(height: 1, color: context.colors.line),
        for (var i = 0; i < entries.length; i++) ...[
          if (i > 0) Divider(height: 1, color: context.colors.line),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entries[i].key,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                    color: context.colors.text,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  children: entries[i].value.map((log) {
                    final load = log.loadKg % 1 == 0
                        ? log.loadKg.toStringAsFixed(0)
                        : log.loadKg.toStringAsFixed(1);
                    final effort = log.effort != null
                        ? ' · ${log.effort!.label}'
                        : '';
                    final seconds =
                        log.durationSeconds ??
                        (isCardioExercise(log.exerciseSlug)
                            ? log.reps * 60
                            : null);
                    return Text(
                      seconds != null && seconds > 0
                          ? log.loadKg > 0
                                ? '$load kg · ${formatSetDuration(seconds)}$effort'
                                : '${formatSetDuration(seconds)}$effort'
                          : log.loadKg == 0
                          ? '${log.reps} 次$effort'
                          : '$load kg × ${log.reps}$effort',
                      style: TextStyle(
                        color: context.colors.muted,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        fontFeatures: AppTextStyles.tabular,
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
        ],
        Divider(height: 1, color: context.colors.line),
      ],
    );
  }
}

class _SelfNoteSheet extends StatefulWidget {
  const _SelfNoteSheet({required this.initialNote});

  final String initialNote;

  @override
  State<_SelfNoteSheet> createState() => _SelfNoteSheetState();
}

class _SelfNoteSheetState extends State<_SelfNoteSheet> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialNote,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
    child: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '给下次自己的小纸条',
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w800,
                color: context.colors.text,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '下次开练前，Kimo 会顺口提醒你',
              style: TextStyle(color: context.colors.muted, fontSize: 12.5),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _controller,
              autofocus: true,
              maxLines: 3,
              maxLength: 80,
              decoration: const InputDecoration(hintText: '例如：右肩有点紧，下次热身久一点'),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
                const Spacer(),
                FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                  ),
                  onPressed: () =>
                      Navigator.pop(context, _controller.text.trim()),
                  child: const Text('贴好纸条'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

int _coveragePercent(int sets) => (sets * 28).clamp(1, 100);

/// The saved record combines the set counts, coverage and interactive muscle
/// map. Only the separate, just-completed workout screen plays the scan.
class _ReviewCoverage extends StatelessWidget {
  const _ReviewCoverage({
    required this.entries,
    required this.selected,
    required this.detail,
    required this.onSelect,
  });

  final List<MapEntry<String, int>> entries;
  final String selected;
  final String detail;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final activeRegions = MuscleRegions.regionsForSummaryMuscle(selected);
    final otherRegions = {
      for (final entry in entries)
        if (entry.key != selected)
          ...MuscleRegions.regionsForSummaryMuscle(entry.key),
    };
    final figures = Row(
      children: [
        for (final front in [true, false])
          Expanded(
            child: MuscleBodyFigure(
              front: front,
              primaryRegions: activeRegions,
              secondaryRegions: otherRegions,
              height: 168,
            ),
          ),
      ],
    );
    final muscles = Column(
      children: [
        for (final entry in entries)
          Semantics(
            selected: entry.key == selected,
            button: true,
            child: InkWell(
              onTap: () => onSelect(entry.key),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: _CoverageRow(
                  '${entry.key}  ${entry.value} 组',
                  '${_coveragePercent(entry.value)}%',
                  _coveragePercent(entry.value) / 100,
                  selected: entry.key == selected,
                ),
              ),
            ),
          ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const EditorialSectionHeader(title: '肌群覆盖', meta: '点选部位查看'),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, box) {
            if (box.maxWidth < 440 ||
                MediaQuery.textScalerOf(context).scale(14) > 19) {
              return Column(
                children: [figures, const SizedBox(height: 6), muscles],
              );
            }
            return Row(
              children: [
                Expanded(child: figures),
                const SizedBox(width: 24),
                Expanded(child: muscles),
              ],
            );
          },
        ),
        const SizedBox(height: 6),
        Text(
          detail,
          style: TextStyle(
            color: c.textSecondary,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

class _BodyCoverage extends StatelessWidget {
  const _BodyCoverage({required this.muscleSets});

  final Map<String, int> muscleSets;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const EditorialSectionHeader(title: '肌群覆盖', meta: '颜色越深刺激越多'),
      const SizedBox(height: 10),
      Container(
        padding: const EdgeInsets.symmetric(vertical: 16),
        decoration: BoxDecoration(
          border: Border.symmetric(
            horizontal: BorderSide(color: context.colors.line),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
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
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: muscleSets.entries.map((entry) {
                  final percentage = _coveragePercent(entry.value);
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
      ),
    ],
  );
}

class _BodyFigure extends StatelessWidget {
  const _BodyFigure({required this.front, required this.muscles});
  final bool front;
  final Set<String> muscles;

  @override
  Widget build(BuildContext context) {
    final regions = <String>{
      for (final muscle in muscles)
        ...MuscleRegions.regionsForSummaryMuscle(muscle),
    };
    return MuscleBodyFigure(front: front, primaryRegions: regions, height: 146);
  }
}

class _CoverageRow extends StatelessWidget {
  const _CoverageRow(this.label, this.value, this.ratio, {this.selected});
  final bool? selected;
  final String label;
  final String value;
  final double ratio;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: selected == null ? 12 : 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: TextStyle(
                color: context.colors.text,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            Text(
              value,
              style: TextStyle(
                color: context.colors.muted,
                fontSize: 11,
                fontWeight: FontWeight.w700,
                fontFeatures: AppTextStyles.tabular,
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        CadenceProgressBar(
          value: ratio,
          activeColor: selected == false
              ? context.colors.textSecondary
              : context.colors.accent.withValues(
                  alpha: (0.45 + ratio * 0.55).clamp(0.45, 1.0),
                ),
          trackColor: context.colors.backgroundRaised,
          height: 6,
        ),
      ],
    ),
  );
}

class _SummaryMuscleChamber extends StatefulWidget {
  const _SummaryMuscleChamber({
    required this.muscleSets,
    required this.reviewOnly,
  });

  final Map<String, int> muscleSets;
  final bool reviewOnly;

  @override
  State<_SummaryMuscleChamber> createState() => _SummaryMuscleChamberState();
}

class _SummaryMuscleChamberState extends State<_SummaryMuscleChamber> {
  String? _selectedMuscle;

  String _recoveryEtaFor(String muscle) => switch (muscle) {
    '腿部' => '72h',
    '核心' => '24h',
    '二头' || '三头' || '前臂' => '36h',
    _ => '48h',
  };

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final entries = widget.muscleSets.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    if (entries.isEmpty) return const SizedBox.shrink();

    final maxSets = entries.first.value;
    final primaryRegions = <String>{};
    final secondaryRegions = <String>{};

    for (final entry in entries) {
      final regions = MuscleRegions.regionsForSummaryMuscle(entry.key);
      if (entry.value >= (maxSets * 0.55).ceil()) {
        primaryRegions.addAll(regions);
      } else {
        secondaryRegions.addAll(regions);
      }
    }
    secondaryRegions.removeAll(primaryRegions);

    final activeMuscle =
        (_selectedMuscle != null &&
            widget.muscleSets.containsKey(_selectedMuscle))
        ? _selectedMuscle!
        : entries.first.key;
    final activeSets = widget.muscleSets[activeMuscle] ?? 0;
    final activeIsPrimary = activeSets >= (maxSets * 0.55).ceil();

    if (widget.reviewOnly) {
      return _ReviewCoverage(
        entries: entries,
        selected: activeMuscle,
        detail:
            '$activeMuscle · ${activeIsPrimary ? '主刺激' : '协同刺激'}   /   预计 ${_recoveryEtaFor(activeMuscle)} 恢复',
        onSelect: (muscle) {
          AppHaptics.selection();
          setState(() => _selectedMuscle = muscle);
        },
      );
    }

    return InstrumentModule(
      key: const ValueKey('summary_muscle_chamber'),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 4,
            children: [
              Text(
                'MUSCLE MAP · 今日刺激',
                style: TextStyle(
                  color: c.muted,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.0,
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: c.accent,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '主练',
                    style: TextStyle(
                      color: c.text,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: c.accent.withValues(alpha: 0.4),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '协同',
                    style: TextStyle(
                      color: c.muted,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
            decoration: BoxDecoration(
              color: c.isDark ? const Color(0xFF050505) : c.panelSoft,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.line),
            ),
            child: Stack(
              children: [
                Positioned(
                  top: 0,
                  left: 4,
                  child: Text(
                    '+ FRONT',
                    style: TextStyle(
                      color: c.muted.withValues(alpha: 0.55),
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.8,
                    ),
                  ),
                ),
                Positioned(
                  top: 0,
                  right: 4,
                  child: Text(
                    'BACK +',
                    style: TextStyle(
                      color: c.muted.withValues(alpha: 0.55),
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.8,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Row(
                    children: [
                      Expanded(
                        child: Center(
                          child: MuscleBodyFigure(
                            front: true,
                            primaryRegions: primaryRegions,
                            secondaryRegions: secondaryRegions,
                            height: 184,
                            showCaption: false,
                          ),
                        ),
                      ),
                      Container(width: 1, height: 150, color: c.line),
                      Expanded(
                        child: Center(
                          child: MuscleBodyFigure(
                            front: false,
                            primaryRegions: primaryRegions,
                            secondaryRegions: secondaryRegions,
                            height: 184,
                            showCaption: false,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const Positioned.fill(child: InstrumentScanBeam()),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: entries.map((entry) {
              final selected = entry.key == activeMuscle;
              final isPri = entry.value >= (maxSets * 0.55).ceil();
              return GestureDetector(
                onTap: () {
                  AppHaptics.selection();
                  setState(() => _selectedMuscle = entry.key);
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: selected
                        ? (isPri ? c.accent : c.panelSoft)
                        : c.panelSoft,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: selected
                          ? (isPri ? c.accent : c.lineStrong)
                          : c.line,
                    ),
                  ),
                  child: Text(
                    '${entry.key} ${entry.value}组',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: selected || isPri
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: selected
                          ? (isPri ? c.onAccent : c.text)
                          : isPri
                          ? c.accent
                          : c.textSecondary,
                      fontFeatures: AppTextStyles.tabular,
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 10),
          Divider(height: 1, color: c.line),
          const SizedBox(height: 8),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: activeIsPrimary
                          ? c.accent
                          : c.accent.withValues(alpha: 0.45),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '$activeMuscle · ${activeIsPrimary ? '主刺激' : '协同刺激'}',
                    style: TextStyle(
                      color: c.textSecondary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              Text(
                '$activeSets 组 · 预计 ${_recoveryEtaFor(activeMuscle)} 恢复',
                style: TextStyle(
                  color: c.text,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
