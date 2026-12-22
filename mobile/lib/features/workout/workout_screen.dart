import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/coach_memory.dart';
import '../../models/exercise_catalog.dart';
import '../../models/exercise_preset.dart';
import '../../models/workout_plan.dart';
import '../../models/workout_record.dart';
import '../../services/api_client.dart';
import '../../services/device_service.dart';
import '../../services/local_planner.dart';
import '../../services/local_store.dart';
import '../../services/voice_input_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/editorial_widgets.dart';
import '../../widgets/motion_widgets.dart';
import '../../widgets/voice_record_sheet.dart';
import '../exercise_library/exercise_library_screen.dart';
import '../summary/summary_screen.dart';

class WorkoutScreen extends StatefulWidget {
  const WorkoutScreen({
    super.key,
    required this.plan,
    this.resumeSession,
    this.store,
    this.apiClient,
    this.voiceInputService,
  });

  final WorkoutPlan plan;
  final ActiveWorkoutSession? resumeSession;
  final FitRelayStore? store;
  final ApiClient? apiClient;
  final VoiceInputService? voiceInputService;

  @override
  State<WorkoutScreen> createState() => _WorkoutScreenState();
}

class _WorkoutScreenState extends State<WorkoutScreen> {
  late final FitRelayStore _store = widget.store ?? FitRelayStore();
  late final ApiClient _apiClient =
      widget.apiClient ?? ApiClient(store: _store);
  late final VoiceInputService _voiceInputService =
      widget.voiceInputService ?? const MethodChannelVoiceInputService();

  late String _sessionId;
  late String _planTitle;
  late List<WorkoutExercise> _exercises;
  late int _exerciseIndex;
  late Map<int, int> _setIndexByExercise;
  late Map<int, double> _loadByExercise;
  late Map<int, int> _repsByExercise;
  late Map<int, int> _restByExercise;
  late List<CompletedSetLog> _completedSetLogs;
  late Set<int> _skippedIndices;
  late final DateTime _startedAt;
  Map<String, ExerciseCapability> _capabilities = const {};

  SetEffort? _selectedEffort;
  double _weightStep = 5.0;
  int? _restEndsAtMs;
  Timer? _elapsedTimer;
  int _elapsedSeconds = 0;
  int _setBurstCount = 0;
  bool _finishing = false;
  bool _adjusting = false;
  bool _allowPop = false;

  WorkoutExercise get _exercise => _exercises[_exerciseIndex];

  int get _currentSetIndex => _setIndexByExercise[_exerciseIndex] ?? 1;
  double get _currentLoad =>
      _loadByExercise[_exerciseIndex] ?? _exercise.loadKg;
  int get _currentReps =>
      _repsByExercise[_exerciseIndex] ?? _exercise.initialReps;
  int get _currentRest =>
      _restByExercise[_exerciseIndex] ?? _exercise.restSeconds;

  int get _completedSets => _completedSetLogs.length;

  Map<String, int> get _completedSetsByExercise {
    final map = <String, int>{};
    for (final log in _completedSetLogs) {
      map.update(log.exerciseSlug, (count) => count + 1, ifAbsent: () => 1);
    }
    return map;
  }

  @override
  void initState() {
    super.initState();
    unawaited(DeviceService.setWakelock(true));
    final resume = widget.resumeSession;
    if (resume != null && resume.plan.exercises.isNotEmpty) {
      _sessionId = resume.sessionId;
      _planTitle = resume.plan.title;
      _exercises = [...resume.plan.exercises];
      _exerciseIndex = resume.currentExerciseIndex.clamp(
        0,
        _exercises.length - 1,
      );
      _setIndexByExercise = Map<int, int>.from(resume.perExerciseSetIndex);
      _loadByExercise = Map<int, double>.from(resume.perExerciseLoadKg);
      _repsByExercise = Map<int, int>.from(resume.perExerciseReps);
      _restByExercise = Map<int, int>.from(resume.perExerciseRestSeconds);
      _completedSetLogs = [...resume.completedSetLogs];
      _skippedIndices = resume.skippedExerciseIndices.toSet();
      _startedAt = DateTime.fromMillisecondsSinceEpoch(resume.startedAtMs);
      _restEndsAtMs = resume.restEndsAtMs;
    } else {
      _sessionId = 'sess_${DateTime.now().millisecondsSinceEpoch}';
      _planTitle = widget.plan.title;
      _exercises = [...widget.plan.exercises];
      _exerciseIndex = 0;
      _setIndexByExercise = {
        for (var i = 0; i < _exercises.length; i++) i: 1,
      };
      _loadByExercise = {
        for (var i = 0; i < _exercises.length; i++) i: _exercises[i].loadKg,
      };
      _repsByExercise = {
        for (var i = 0; i < _exercises.length; i++)
          i: _exercises[i].initialReps,
      };
      _restByExercise = {
        for (var i = 0; i < _exercises.length; i++)
          i: _exercises[i].restSeconds,
      };
      _completedSetLogs = [];
      _skippedIndices = {};
      _startedAt = DateTime.now();
    }
    _weightStep = _currentLoad < 20 ? 2.5 : 5.0;
    _elapsedSeconds = DateTime.now().difference(_startedAt).inSeconds;
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        _elapsedSeconds = DateTime.now().difference(_startedAt).inSeconds;
      });
    });
    unawaited(_loadCapabilities());
    unawaited(_persistSession());

    if (_restEndsAtMs != null) {
      final remaining =
          ((_restEndsAtMs! - DateTime.now().millisecondsSinceEpoch) / 1000)
              .ceil();
      if (remaining > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _showRest(seconds: remaining, endsAtMs: _restEndsAtMs);
          }
        });
      } else {
        _restEndsAtMs = null;
      }
    }
  }

  Future<void> _loadCapabilities() async {
    final caps = await _store.loadCapabilities();
    if (!mounted) return;
    setState(() => _capabilities = caps);
  }

  Future<void> _persistSession() {
    if (_finishing) return Future.value();
    return _store.saveActiveSession(
      ActiveWorkoutSession(
        sessionId: _sessionId,
        plan: widget.plan.copyWith(title: _planTitle, exercises: _exercises),
        startedAtMs: _startedAt.millisecondsSinceEpoch,
        currentExerciseIndex: _exerciseIndex,
        perExerciseSetIndex: _setIndexByExercise,
        perExerciseLoadKg: _loadByExercise,
        perExerciseReps: _repsByExercise,
        perExerciseRestSeconds: _restByExercise,
        completedSetLogs: _completedSetLogs,
        skippedExerciseIndices: _skippedIndices.toList(),
        restEndsAtMs: _restEndsAtMs,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  @override
  void dispose() {
    _elapsedTimer?.cancel();
    unawaited(DeviceService.setWakelock(false));
    super.dispose();
  }

  void _completeSet() {
    HapticFeedback.mediumImpact();
    final setIndex = _currentSetIndex;
    final restSec = _currentRest;
    final log = CompletedSetLog(
      exerciseSlug: _exercise.slug,
      exerciseName: _exercise.name,
      setIndex: setIndex,
      loadKg: _currentLoad,
      reps: _currentReps,
      effort: _selectedEffort,
      completedAtMs: DateTime.now().millisecondsSinceEpoch,
    );

    setState(() {
      _setBurstCount++;
      _completedSetLogs.add(log);
      _selectedEffort = null;
    });
    if (!_exercise.isCardio && _currentLoad > 0) {
      unawaited(
        _store.saveExercisePreset(
          slug: _exercise.slug,
          loadKg: _currentLoad,
        ),
      );
    }

    if (setIndex < _exercise.sets) {
      final endsAt = DateTime.now().millisecondsSinceEpoch + restSec * 1000;
      setState(() {
        _setIndexByExercise[_exerciseIndex] = setIndex + 1;
        _restEndsAtMs = restSec > 0 ? endsAt : null;
      });
      unawaited(_persistSession());
      if (restSec > 0) {
        _showRest(seconds: restSec, endsAtMs: endsAt);
      }
    } else if (_exerciseIndex < _exercises.length - 1) {
      setState(() {
        _exerciseIndex++;
        _restEndsAtMs = null;
        _weightStep = _currentLoad < 20 ? 2.5 : 5.0;
      });
      unawaited(_persistSession());
    } else {
      _finish(endedEarly: false);
    }
  }

  void _showRest({required int seconds, int? endsAtMs}) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.colors.panel,
      builder: (context) => _RestCountdownSheet(
        seconds: seconds,
        restEndsAtMs: endsAtMs,
        totalSeconds: seconds,
      ),
    ).whenComplete(() {
      if (!mounted) return;
      _restEndsAtMs = null;
      unawaited(_persistSession());
    });
  }

  void _finish({bool endedEarly = false}) {
    if (_completedSets == 0 || _finishing) return;
    _finishing = true;
    _elapsedTimer?.cancel();
    unawaited(_store.clearActiveSession());
    final durationSeconds = DateTime.now()
        .difference(_startedAt)
        .inSeconds
        .clamp(1, 24 * 60 * 60);
    final cardioMinutes = _exercises
        .where(
          (ex) =>
              ex.isCardio &&
              _completedSetLogs.any((log) => log.exerciseSlug == ex.slug),
        )
        .fold<int>(0, (sum, ex) => sum + ex.cardioMinutes);
    final setsBySlug = _completedSetsByExercise;
    final performedExercises = <WorkoutExercise>[];
    for (var i = 0; i < _exercises.length; i++) {
      final ex = _exercises[i];
      final logs = _completedSetLogs
          .where((log) => log.exerciseSlug == ex.slug)
          .toList();
      if (logs.isEmpty && (setsBySlug[ex.slug] ?? 0) <= 0) continue;
      final weightedLogs = logs.where((l) => l.loadKg > 0);
      final finalLoad = ex.isCardio
          ? 0.0
          : (weightedLogs.isNotEmpty
                ? weightedLogs.last.loadKg
                : (_loadByExercise[i] ?? ex.loadKg));
      final finalSets = ex.isCardio
          ? 1
          : (logs.length > ex.sets ? logs.length : ex.sets).clamp(1, 8);
      final finalRest = _restByExercise[i] ?? ex.restSeconds;
      performedExercises.add(
        ex.copyWith(
          itemId: 'item_${performedExercises.length + 1}',
          sets: finalSets,
          loadKg: finalLoad,
          loadBasis: finalLoad > 0 ? 'user_input' : ex.loadBasis,
          restSeconds: finalRest,
        ),
      );
    }

    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => SummaryScreen(
          completedSets: _completedSets,
          durationSeconds: durationSeconds,
          completedSetsByExercise: Map.unmodifiable(setsBySlug),
          setLogs: List.unmodifiable(_completedSetLogs),
          performedExercises: List.unmodifiable(performedExercises),
          planTitle: _planTitle,
          cardioMinutes: cardioMinutes,
          endedEarly: endedEarly,
          store: _store,
        ),
      ),
    );
  }

  Future<void> _requestFinish() async {
    if (_completedSets > 0) {
      final hasRemaining = _exercises.indexed.any((entry) {
        final done = _completedSetLogs
            .where((log) => log.exerciseSlug == entry.$2.slug)
            .length;
        return done < entry.$2.sets && !_skippedIndices.contains(entry.$1);
      });
      _finish(endedEarly: hasRemaining);
      return;
    }
    final abandon = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('还没有完成任何一组'),
        content: const Text('现在结束不会保存训练记录。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('继续训练'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('放弃训练'),
          ),
        ],
      ),
    );
    if (abandon == true && mounted) {
      _finishing = true;
      await _store.clearActiveSession();
      if (!mounted) return;
      setState(() => _allowPop = true);
      Navigator.of(context).pop();
    }
  }

  void _cycleWeightStep() {
    setState(() {
      _weightStep = _weightStep == 5.0
          ? 2.5
          : _weightStep == 2.5
          ? 1.0
          : 5.0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final totalSets = _exercises.fold<int>(0, (sum, item) => sum + item.sets);
    final progress = totalSets <= 0
        ? 0.0
        : (_completedSets / totalSets).clamp(0.0, 1.0);
    final capability = _capabilities[_exercise.slug];
    final currentSet = _currentSetIndex;
    final currentLoad = _currentLoad;
    final currentReps = _currentReps;
    final currentRest = _currentRest;

    return PopScope(
      canPop: _allowPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _requestFinish();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            '训练中 · ${_formatElapsed(_elapsedSeconds)}',
            style: const TextStyle(
              fontFeatures: AppTextStyles.tabular,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          actions: [
            TextButton(onPressed: _requestFinish, child: const Text('结束')),
          ],
        ),
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: CadenceProgressBar(
                  value: progress > 0
                      ? progress
                      : (_exerciseIndex + (currentSet / _exercise.sets)) /
                            _exercises.length,
                  activeColor: context.colors.accent,
                  trackColor: context.colors.backgroundRaised,
                  height: 6,
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '动作 ${_exerciseIndex + 1} / ${_exercises.length}',
                          style: TextStyle(
                            color: context.colors.muted,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                        ),
                        TextButton(
                          onPressed: _showExerciseList,
                          style: TextButton.styleFrom(
                            minimumSize: const Size(0, 34),
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: const Text(
                            '全部动作 ≡',
                            style: TextStyle(fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    // Flat Exercise Header
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 260),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      transitionBuilder: (child, animation) => FadeTransition(
                        opacity: animation,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: const Offset(0.06, 0),
                            end: Offset.zero,
                          ).animate(animation),
                          child: child,
                        ),
                      ),
                      child: Padding(
                        key: ValueKey('${_exercise.slug}_$_exerciseIndex'),
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          children: [
                            Hero(
                              tag: 'workout-${_exercise.slug}-$_exerciseIndex',
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: Container(
                                  width: 64,
                                  height: 64,
                                  color: Colors.white,
                                  child: Image.asset(
                                    exerciseImageAsset(_exercise.slug),
                                    width: 64,
                                    height: 64,
                                    fit: BoxFit.cover,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _exercise.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 19,
                                      height: 1.2,
                                      fontWeight: FontWeight.w800,
                                      color: context.colors.text,
                                      letterSpacing: -0.3,
                                    ),
                                  ),
                                  if (capability != null &&
                                      capability.lastLoadKg > 0) ...[
                                    const SizedBox(height: 3),
                                    Text(
                                      '上次 ${_fmtWeight(capability.lastLoadKg)} kg × ${capability.lastReps} 次'
                                      '${capability.typicalEffort != null ? ' · ${capability.typicalEffort!.label}' : ''}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: context.colors.accent,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        fontFeatures: AppTextStyles.tabular,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 3),
                                  Text(
                                    _exercise.cue,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: context.colors.muted,
                                      fontSize: 12,
                                      height: 1.35,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    // Crisp Hairline Set Progress Segments
                    Row(
                      children: [
                        for (var i = 0; i < _exercise.sets; i++) ...[
                          Expanded(
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 280),
                              curve: Curves.easeOutCubic,
                              height: 3,
                              margin: EdgeInsets.only(
                                right: i == _exercise.sets - 1 ? 0 : 6,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(1.5),
                                color: (i + 1) < currentSet
                                    ? context.colors.sage
                                    : (i + 1) == currentSet
                                    ? context.colors.accent
                                    : context.colors.backgroundRaised,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        CompletionSparkBurst(
                          triggerKey: _setBurstCount,
                          size: 34,
                          color: context.colors.sage,
                          secondaryColor: context.colors.accent,
                          child: AnimatedValueText(
                            '第 $currentSet 组，共 ${_exercise.sets} 组',
                            style: TextStyle(
                              color: context.colors.text,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              fontFeatures: AppTextStyles.tabular,
                            ),
                          ),
                        ),
                        Text(
                          _exercise.isCardio
                              ? '${_exercise.cardioMinutes} 分钟'
                              : '目标 ${_exercise.repsLabel}',
                          style: TextStyle(
                            color: context.colors.muted,
                            fontSize: 12,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    // Flat 2-Column Hairline Metric Strip
                    Container(
                      decoration: BoxDecoration(
                        border: Border.symmetric(
                          horizontal: BorderSide(color: context.colors.line),
                        ),
                      ),
                      child: IntrinsicHeight(
                        child: Row(
                          children: [
                            Expanded(
                              child: _StepperMetricCard(
                                label: '重量',
                                value: _fmtWeight(currentLoad),
                                unit: 'kg',
                                badge: InkWell(
                                  onTap: _cycleWeightStep,
                                  borderRadius: BorderRadius.circular(6),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      border: Border.all(
                                        color: context.colors.accent.withValues(
                                          alpha: 0.5,
                                        ),
                                      ),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      '±${_fmtWeight(_weightStep)}',
                                      style: TextStyle(
                                        color: context.colors.accent,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        fontFeatures: AppTextStyles.tabular,
                                      ),
                                    ),
                                  ),
                                ),
                                onMinus: () {
                                  final nextLoad = (currentLoad - _weightStep)
                                      .clamp(0.0, 500.0)
                                      .toDouble();
                                  setState(
                                    () => _loadByExercise[_exerciseIndex] =
                                        nextLoad,
                                  );
                                  if (nextLoad != currentLoad &&
                                      !_exercise.isCardio) {
                                    unawaited(
                                      _store.saveExercisePreset(
                                        slug: _exercise.slug,
                                        loadKg: nextLoad,
                                      ),
                                    );
                                  }
                                  unawaited(_persistSession());
                                },
                                onPlus: () {
                                  final nextLoad = (currentLoad + _weightStep)
                                      .clamp(0.0, 500.0)
                                      .toDouble();
                                  setState(
                                    () => _loadByExercise[_exerciseIndex] =
                                        nextLoad,
                                  );
                                  if (nextLoad != currentLoad &&
                                      !_exercise.isCardio) {
                                    unawaited(
                                      _store.saveExercisePreset(
                                        slug: _exercise.slug,
                                        loadKg: nextLoad,
                                      ),
                                    );
                                  }
                                  unawaited(_persistSession());
                                },
                              ),
                            ),
                            Container(width: 1, color: context.colors.line),
                            Expanded(
                              child: _StepperMetricCard(
                                label: _exercise.isCardio ? '时长' : '次数',
                                value: '$currentReps',
                                unit: _exercise.isCardio ? '分钟' : '次',
                                onMinus: () {
                                  setState(
                                    () => _repsByExercise[_exerciseIndex] =
                                        (currentReps - 1).clamp(0, 180),
                                  );
                                  unawaited(_persistSession());
                                },
                                onPlus: () {
                                  setState(
                                    () => _repsByExercise[_exerciseIndex] =
                                        currentReps + 1,
                                  );
                                  unawaited(_persistSession());
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    // Flat Rest Row
                    Container(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(color: context.colors.line),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.timer_outlined,
                            size: 16,
                            color: context.colors.muted,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '组间休息',
                              style: TextStyle(
                                color: context.colors.text,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: () {
                              setState(
                                () => _restByExercise[_exerciseIndex] =
                                    (currentRest - 15).clamp(15, 300),
                              );
                              unawaited(_persistSession());
                            },
                            tooltip: '减少休息 15 秒',
                            icon: const Icon(Icons.remove, size: 18),
                            style: IconButton.styleFrom(
                              minimumSize: const Size(36, 36),
                            ),
                          ),
                          SizedBox(
                            width: 56,
                            child: AnimatedValueText(
                              '$currentRest 秒',
                              textAlign: TextAlign.center,
                              slideOffset: 4.0,
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 14,
                                color: context.colors.text,
                                fontFeatures: AppTextStyles.tabular,
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: () {
                              setState(
                                () => _restByExercise[_exerciseIndex] =
                                    (currentRest + 15).clamp(15, 300),
                              );
                              unawaited(_persistSession());
                            },
                            tooltip: '增加休息 15 秒',
                            icon: const Icon(Icons.add, size: 18),
                            style: IconButton.styleFrom(
                              minimumSize: const Size(36, 36),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    // Effort row
                    Row(
                      children: [
                        Text(
                          '体感',
                          style: TextStyle(
                            color: context.colors.muted,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: SetEffort.values.map((effort) {
                              return ChoiceChip(
                                label: Text(
                                  effort.label,
                                  style: const TextStyle(fontSize: 12),
                                ),
                                visualDensity: VisualDensity.compact,
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                                selected: _selectedEffort == effort,
                                onSelected: (selected) => setState(
                                  () => _selectedEffort = selected
                                      ? effort
                                      : null,
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    TactilePress(
                      haptic: true,
                      enabled: !_adjusting,
                      pressedScale: 0.97,
                      child: FilledButton(
                        onPressed: _adjusting ? null : _completeSet,
                        style: FilledButton.styleFrom(
                          backgroundColor: context.colors.accent,
                          foregroundColor: Colors.white,
                          minimumSize: const Size.fromHeight(54),
                        ),
                        child: const Text('完成本组'),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _adjusting ? null : _showExerciseActions,
                            child: const Text(
                              '调整本动作',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _adjusting ? null : _showCoach,
                            child: Text(
                              _adjusting ? '重排中…' : '临时调整',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showExerciseActions() {
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '调整本动作',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              Text(
                _exercise.name,
                style: TextStyle(color: context.colors.muted),
              ),
              const SizedBox(height: 12),
              ListTile(
                minTileHeight: 54,
                leading: Icon(
                  Icons.swap_horiz_rounded,
                  color: context.colors.sage,
                ),
                title: const Text('替换动作'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _replaceCurrentExercise();
                },
              ),
              ListTile(
                minTileHeight: 54,
                leading: Icon(
                  Icons.add_circle_outline_rounded,
                  color: context.colors.sage,
                ),
                title: const Text('增加一组'),
                subtitle: Text('当前目标 ${_exercise.sets} 组'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _increaseSet();
                },
              ),
              ListTile(
                minTileHeight: 54,
                leading: Icon(
                  Icons.remove_circle_outline_rounded,
                  color: context.colors.accent,
                ),
                title: const Text('减少一组'),
                subtitle: Text('当前目标 ${_exercise.sets} 组'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _reduceSet();
                },
              ),
              ListTile(
                minTileHeight: 54,
                leading: Icon(
                  Icons.block_rounded,
                  color: context.colors.danger,
                ),
                title: const Text('不喜欢此动作'),
                subtitle: const Text('以后不再规划，并替换当前动作'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  Navigator.pop(sheetContext);
                  unawaited(_dislikeCurrentExercise());
                },
              ),
              ListTile(
                minTileHeight: 54,
                leading: Icon(
                  Icons.skip_next_rounded,
                  color: context.colors.amber,
                ),
                title: const Text('结束动作'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _endExercise();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _increaseSet() {
    if (_exercise.sets >= 8) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('单动作最多设置 8 组')),
      );
      return;
    }
    final updatedSets = _exercise.sets + 1;
    setState(() {
      _exercises[_exerciseIndex] = _exercise.copyWith(sets: updatedSets);
    });
    if (!_exercise.isCardio) {
      unawaited(
        _store.saveExercisePreset(
          slug: _exercise.slug,
          sets: updatedSets,
        ),
      );
    }
    unawaited(_persistSession());
  }

  void _reduceSet() {
    if (_exercise.sets <= 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('至少保留 1 组；不需要请选“结束动作”')),
      );
      return;
    }
    final targetSlug = _exercise.slug;
    final targetIsCardio = _exercise.isCardio;
    final updatedSets = _exercise.sets - 1;
    setState(() {
      _exercises[_exerciseIndex] = _exercise.copyWith(sets: updatedSets);
      if (_currentSetIndex > updatedSets) {
        if (_exerciseIndex < _exercises.length - 1) {
          _exerciseIndex++;
          _weightStep = _currentLoad < 20 ? 2.5 : 5.0;
        } else {
          _setIndexByExercise[_exerciseIndex] = updatedSets;
        }
      }
    });
    if (!targetIsCardio) {
      unawaited(
        _store.saveExercisePreset(
          slug: targetSlug,
          sets: updatedSets,
        ),
      );
    }
    unawaited(_persistSession());
  }

  void _endExercise() {
    setState(() => _skippedIndices.add(_exerciseIndex));
    if (_exerciseIndex < _exercises.length - 1) {
      setState(() {
        _exerciseIndex++;
        _restEndsAtMs = null;
        _weightStep = _currentLoad < 20 ? 2.5 : 5.0;
      });
      unawaited(_persistSession());
    } else {
      _requestFinish();
    }
  }

  Future<void> _replaceCurrentExercise() async {
    final current = _exercise;
    final selected = await Navigator.of(context).push<ExerciseCatalogEntry>(
      MaterialPageRoute(
        builder: (_) => ExerciseLibraryScreen(
          initialMuscle: muscleForExercise(current.slug),
          currentSlug: current.slug,
          selectionMode: true,
          store: _store,
        ),
      ),
    );
    if (selected == null || !mounted) return;
    final presets = await _store.loadExercisePresets();
    if (!mounted) return;
    unawaited(_store.recordExerciseChoice(selected.slug));
    final replacement = buildExerciseFromCatalog(
      selected,
      preset: presets[selected.slug],
      capability: _capabilities[selected.slug],
      fallbackSets: current.isCardio ? defaultStrengthSets : current.sets,
      itemId: current.itemId,
    );
    setState(() {
      _exercises[_exerciseIndex] = replacement;
      _setIndexByExercise[_exerciseIndex] = 1;
      _loadByExercise[_exerciseIndex] = replacement.loadKg;
      _repsByExercise[_exerciseIndex] = replacement.initialReps;
      _restByExercise[_exerciseIndex] = replacement.restSeconds;
      _weightStep = replacement.loadKg < 20 ? 2.5 : 5.0;
    });
    unawaited(_persistSession());
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('当前动作已换成${replacement.name}'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _dislikeCurrentExercise() async {
    final current = _exercise;
    final prefs = await _store.setDislikedExercise(current.slug, true);
    final profile = await _store.loadProfile();
    final memories = await _store.confirmedMemories();
    final presets = await _store.loadExercisePresets();
    final constraints = <String>{
      if (profile.limitation != '暂无' && profile.limitation.isNotEmpty)
        profile.limitation,
      ...memories
          .where((m) => m.type == MemoryType.constraint)
          .map((m) => m.content),
    };
    final exclude = {
      ..._exercises.map((e) => e.slug),
      ...prefs.dislikedSlugs,
    };
    final replacement = const LocalWorkoutPlanner().pickReplacementExercise(
      current: current,
      excludeSlugs: exclude,
      frequentSlugs: prefs.frequentSlugs,
      constraints: constraints,
      capabilities: _capabilities,
      exercisePresets: presets,
    );
    if (!mounted) return;
    if (replacement != null) {
      setState(() {
        _exercises[_exerciseIndex] = replacement;
        _setIndexByExercise[_exerciseIndex] = 1;
        _loadByExercise[_exerciseIndex] = replacement.loadKg;
        _repsByExercise[_exerciseIndex] = replacement.initialReps;
        _restByExercise[_exerciseIndex] = replacement.restSeconds;
        _weightStep = replacement.loadKg < 20 ? 2.5 : 5.0;
      });
      unawaited(_persistSession());
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已屏蔽${current.name}，后续不再规划，已换为${replacement.name}'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已屏蔽${current.name}，后续不再为你规划'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      _endExercise();
    }
  }

  Future<void> _applyLiveAdjustment({
    required String type,
    int? remainingMinutes,
    String? avoidArea,
    String? rawText,
  }) async {
    setState(() => _adjusting = true);
    final completedIndices = <int>{};
    final completedItemIds = <String>[];
    for (var i = 0; i < _exercises.length; i++) {
      final ex = _exercises[i];
      final doneCount = _completedSetLogs
          .where((log) => log.exerciseSlug == ex.slug)
          .length;
      if (doneCount >= ex.sets) {
        completedIndices.add(i);
        if (ex.itemId != null) completedItemIds.add(ex.itemId!);
      }
    }

    final currentPlan = widget.plan.copyWith(
      title: _planTitle,
      exercises: _exercises,
    );
    final adjusted = await _apiClient.adjustPlan(
      currentPlan,
      type: type,
      remainingMinutes: remainingMinutes,
      avoidArea: avoidArea,
      targetItemId: _exercise.itemId,
      rawText: rawText,
      completedItemIds: completedItemIds,
      completedExerciseIndices: completedIndices,
    );
    if (!mounted) return;
    setState(() {
      _planTitle = adjusted.title;
      _exercises = [...adjusted.exercises];
      if (_exerciseIndex >= _exercises.length) {
        _exerciseIndex = (_exercises.length - 1).clamp(0, _exercises.length);
      }
      for (var i = 0; i < _exercises.length; i++) {
        _setIndexByExercise.putIfAbsent(i, () => 1);
        if (!completedIndices.contains(i)) {
          _loadByExercise[i] = _exercises[i].loadKg;
          _repsByExercise[i] = _exercises[i].initialReps;
          _restByExercise[i] = _exercises[i].restSeconds;
        }
      }
      _adjusting = false;
    });
    unawaited(_persistSession());
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(adjusted.coachMessage),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _showCoach() async {
    final textController = TextEditingController();
    final result = await showModalBottomSheet<(String, int?, String?, String?)>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.colors.panel,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
        ),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 12, 22, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '调整剩余训练',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 6),
                Text(
                  '已完成的组数不会被重置，只会调整剩下的动作。',
                  style: TextStyle(color: context.colors.muted, fontSize: 12),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ActionChip(
                      label: const Text('器械被占了'),
                      onPressed: () => Navigator.pop(sheetContext, (
                        'replace_exercise',
                        null,
                        null,
                        '${_exercise.name}被占了，换一个同类动作',
                      )),
                    ),
                    ActionChip(
                      label: const Text('这组太重'),
                      onPressed: () => Navigator.pop(sheetContext, (
                        'reduce_intensity',
                        null,
                        null,
                        '这组太重了，降低一点重量和组数',
                      )),
                    ),
                    ActionChip(
                      label: const Text('只剩 15 分钟'),
                      onPressed: () => Navigator.pop(sheetContext, (
                        'shorten',
                        15,
                        null,
                        '临时只剩 15 分钟',
                      )),
                    ),
                    ActionChip(
                      label: const Text('腰部不舒服'),
                      onPressed: () => Navigator.pop(sheetContext, (
                        'avoid_area',
                        null,
                        '腰',
                        '腰部不舒服，避开加重腰部负担的动作',
                      )),
                    ),
                    ActionChip(
                      label: const Text('肩膀不舒服'),
                      onPressed: () => Navigator.pop(sheetContext, (
                        'avoid_area',
                        null,
                        '肩',
                        '肩膀不舒服，剩下别练肩',
                      )),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: textController,
                        decoration: const InputDecoration(
                          hintText: '或输入其他现场变化…',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      tooltip: '语音输入',
                      style: IconButton.styleFrom(
                        backgroundColor: context.colors.accentSoft,
                        foregroundColor: context.colors.accent,
                      ),
                      onPressed: () async {
                        final transcript = await showVoiceRecordSheet(
                          sheetContext,
                          apiClient: _apiClient,
                          voiceService: _voiceInputService,
                          prompt: '说说你想怎么调整剩余训练',
                        );
                        if (transcript != null && transcript.trim().isNotEmpty) {
                          textController.text = transcript.trim();
                        }
                      },
                      icon: const Icon(Icons.mic_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () {
                    final text = textController.text.trim();
                    if (text.isEmpty) {
                      Navigator.pop(sheetContext);
                      return;
                    }
                    Navigator.pop(sheetContext, ('free_text', null, null, text));
                  },
                  child: const Text('立即重排剩余训练'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    textController.dispose();
    if (result == null || !mounted) return;
    await _applyLiveAdjustment(
      type: result.$1,
      remainingMinutes: result.$2,
      avoidArea: result.$3,
      rawText: result.$4,
    );
  }

  void _showExerciseList() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.colors.panel,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(18),
          children: [
            const Text(
              '全部动作',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 12),
            ..._exercises.indexed.map((entry) {
              final idx = entry.$1;
              final ex = entry.$2;
              final doneSets = _completedSetLogs
                  .where((log) => log.exerciseSlug == ex.slug)
                  .length;
              final savedLoad = _loadByExercise[idx] ?? ex.loadKg;
              return ListTile(
                selected: idx == _exerciseIndex,
                leading: CircleAvatar(
                  backgroundColor: doneSets >= ex.sets
                      ? context.colors.sageSoft
                      : context.colors.panelSoft,
                  foregroundColor: doneSets >= ex.sets
                      ? context.colors.sage
                      : context.colors.text,
                  child: Text(doneSets >= ex.sets ? '✓' : '${idx + 1}'),
                ),
                title: Text(ex.name),
                subtitle: Text(
                  '已完成 $doneSets / ${ex.sets} 组 · ${_fmtWeight(savedLoad)} kg',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  setState(() {
                    _exerciseIndex = idx;
                    _selectedEffort = null;
                    _weightStep = _currentLoad < 20 ? 2.5 : 5.0;
                  });
                  unawaited(_persistSession());
                  Navigator.pop(context);
                },
              );
            }),
          ],
        ),
      ),
    );
  }
}

class _StepperMetricCard extends StatelessWidget {
  const _StepperMetricCard({
    required this.label,
    required this.value,
    required this.unit,
    required this.onMinus,
    required this.onPlus,
    this.badge,
  });

  final String label;
  final String value;
  final String unit;
  final VoidCallback onMinus;
  final VoidCallback onPlus;
  final Widget? badge;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 14, 12, 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.colors.muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            ?badge,
          ],
        ),
        const SizedBox(height: 10),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              AnimatedValueText(
                value,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 38,
                  height: 1.0,
                  fontWeight: FontWeight.w800,
                  color: context.colors.text,
                  letterSpacing: -1.2,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                unit,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: context.colors.muted,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _CircleStepButton(icon: Icons.remove_rounded, onTap: onMinus),
            _CircleStepButton(icon: Icons.add_rounded, onTap: onPlus),
          ],
        ),
      ],
    ),
  );
}

class _CircleStepButton extends StatelessWidget {
  const _CircleStepButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => TactilePress(
    haptic: true,
    pressedScale: 0.9,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: context.colors.panelSoft,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: context.colors.line),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            width: 44,
            height: 40,
            child: Icon(icon, size: 19, color: context.colors.text),
          ),
        ),
      ),
    ),
  );
}

String _fmtWeight(double value) =>
    value % 1 == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);

String _formatElapsed(int seconds) {
  final minutes = seconds ~/ 60;
  final remaining = seconds % 60;
  return '${minutes.toString().padLeft(2, '0')}:${remaining.toString().padLeft(2, '0')}';
}

class _RestCountdownSheet extends StatefulWidget {
  const _RestCountdownSheet({
    required this.seconds,
    this.restEndsAtMs,
    this.totalSeconds,
  });

  final int seconds;
  final int? restEndsAtMs;
  final int? totalSeconds;

  @override
  State<_RestCountdownSheet> createState() => _RestCountdownSheetState();
}

class _RestCountdownSheetState extends State<_RestCountdownSheet>
    with WidgetsBindingObserver {
  static const _soundChannel = MethodChannel(
    'ai.suilian.suilian_ai/rest_timer',
  );

  Timer? _timer;
  late int _remainingSeconds;
  bool _soundPlayed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _remainingSeconds = widget.seconds;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || widget.restEndsAtMs == null) {
      return;
    }
    final remaining =
        ((widget.restEndsAtMs! - DateTime.now().millisecondsSinceEpoch) / 1000)
            .ceil()
            .clamp(0, 600);
    if (!mounted) return;
    if (remaining <= 0) {
      _complete();
    } else {
      setState(() => _remainingSeconds = remaining);
    }
  }

  void _tick() {
    if (_remainingSeconds <= 1) {
      _complete();
      return;
    }
    setState(() => _remainingSeconds--);
  }

  void _complete() {
    _timer?.cancel();
    setState(() => _remainingSeconds = 0);
    if (!_soundPlayed) {
      _soundPlayed = true;
      unawaited(_playCompletionSound());
    }
  }

  Future<void> _playCompletionSound() async {
    try {
      await _soundChannel.invokeMethod<void>('playCompletionSound');
    } on MissingPluginException {
      await SystemSound.play(SystemSoundType.click);
    } on PlatformException {
      await SystemSound.play(SystemSoundType.click);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final finished = _remainingSeconds == 0;
    final total = (widget.totalSeconds ?? widget.seconds).clamp(1, 600);
    final progress = (1 - _remainingSeconds / total).clamp(0.0, 1.0);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 12, 24, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CompletionSparkBurst(
              triggerKey: finished ? 1 : 0,
              size: 36,
              color: context.colors.sage,
              secondaryColor: context.colors.accent,
              child: Text(
                finished ? '休息完成' : '休息中',
                style: TextStyle(
                  color: finished ? context.colors.sage : context.colors.muted,
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
            ),
            const SizedBox(height: 10),
            AnimatedValueText(
              '$_remainingSeconds 秒',
              slideOffset: 5.0,
              duration: const Duration(milliseconds: 160),
              style: TextStyle(
                color: finished ? context.colors.sage : context.colors.text,
                fontSize: 48,
                fontWeight: FontWeight.w800,
                fontFeatures: AppTextStyles.tabular,
              ),
            ),
            const SizedBox(height: 16),
            CadenceProgressBar(
              value: progress,
              activeColor: finished ? context.colors.sage : context.colors.accent,
              trackColor: context.colors.backgroundRaised,
              height: 6,
            ),
            const SizedBox(height: 10),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              child: Text(
                finished ? '提示音已响，可以开始下一组' : '倒计时结束后会响铃提醒',
                key: ValueKey(finished),
                style: TextStyle(color: context.colors.muted, fontSize: 13),
              ),
            ),
            const SizedBox(height: 22),
            TactilePress(
              haptic: true,
              child: FilledButton(
                onPressed: () => Navigator.pop(context),
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  child: Text(
                    finished ? '继续训练' : '跳过休息',
                    key: ValueKey(finished),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
