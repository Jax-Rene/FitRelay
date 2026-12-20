import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/exercise_catalog.dart';
import '../../models/workout_plan.dart';
import '../../models/workout_record.dart';
import '../../services/api_client.dart';
import '../../services/device_service.dart';
import '../../services/local_store.dart';
import '../../services/voice_input_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/editorial_widgets.dart';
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
  bool _finishing = false;
  bool _adjusting = false;
  bool _allowPop = false;

  WorkoutExercise get _exercise => _exercises[_exerciseIndex];

  int get _currentSetIndex => _setIndexByExercise[_exerciseIndex] ?? 1;
  double get _currentLoad =>
      _loadByExercise[_exerciseIndex] ?? _exercise.loadKg;
  int get _currentReps => _repsByExercise[_exerciseIndex] ?? _exercise.repsMin;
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
        for (var i = 0; i < _exercises.length; i++) i: _exercises[i].repsMin,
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
      _completedSetLogs.add(log);
      _selectedEffort = null;
    });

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
      backgroundColor: AppColors.panel,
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

    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => SummaryScreen(
          completedSets: _completedSets,
          durationSeconds: durationSeconds,
          completedSetsByExercise: Map.unmodifiable(_completedSetsByExercise),
          setLogs: List.unmodifiable(_completedSetLogs),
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
              CadenceProgressBar(
                value: progress > 0
                    ? progress
                    : (_exerciseIndex + (currentSet / _exercise.sets)) /
                          _exercises.length,
                activeColor: AppColors.text,
                trackColor: AppColors.line,
                height: 2.5,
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
                          style: const TextStyle(
                            color: AppColors.muted,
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
                    const SizedBox(height: 8),
                    // Compact Exercise Reference Strip
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      child: Container(
                        key: ValueKey('${_exercise.slug}_$_exerciseIndex'),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppColors.panel,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: AppColors.line),
                        ),
                        child: Row(
                          children: [
                            Hero(
                              tag: 'workout-${_exercise.slug}-$_exerciseIndex',
                              child: Container(
                                width: 72,
                                height: 72,
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: AppColors.line),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: Image.asset(
                                  exerciseImageAsset(_exercise.slug),
                                  width: 72,
                                  height: 72,
                                  fit: BoxFit.cover,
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
                                    style: const TextStyle(
                                      fontSize: 19,
                                      height: 1.2,
                                      fontWeight: FontWeight.w800,
                                      color: AppColors.text,
                                      letterSpacing: -0.4,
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
                                      style: const TextStyle(
                                        color: AppColors.accent,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        fontFeatures: AppTextStyles.tabular,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 4),
                                  Text(
                                    _exercise.cue,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: AppColors.muted,
                                      fontSize: 12,
                                      height: 1.4,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    // Set Cadence Track
                    Row(
                      children: [
                        for (var i = 0; i < _exercise.sets; i++) ...[
                          Expanded(
                            child: Container(
                              height: 5,
                              margin: EdgeInsets.only(
                                right: i == _exercise.sets - 1 ? 0 : 6,
                              ),
                              color: (i + 1) < currentSet
                                  ? AppColors.sage
                                  : (i + 1) == currentSet
                                  ? AppColors.accent
                                  : AppColors.line,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '第 $currentSet 组，共 ${_exercise.sets} 组',
                          style: const TextStyle(
                            color: AppColors.text,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                        ),
                        Text(
                          _exercise.isCardio
                              ? '${_exercise.cardioMinutes} 分钟'
                              : '目标 ${_exercise.repsMin}–${_exercise.repsMax} 次',
                          style: const TextStyle(
                            color: AppColors.muted,
                            fontSize: 12,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    // Hero Unified 2-Column Precision Instrument Deck
                    Container(
                      decoration: BoxDecoration(
                        color: AppColors.panel,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppColors.line),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        children: [
                          IntrinsicHeight(
                            child: Row(
                              children: [
                                Expanded(
                                  child: _InstrumentReadoutCell(
                                    label: '重量',
                                    value: _fmtWeight(currentLoad),
                                    unit: 'kg',
                                    badge: InkWell(
                                      onTap: _cycleWeightStep,
                                      borderRadius: BorderRadius.circular(4),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 5,
                                          vertical: 2,
                                        ),
                                        child: Text(
                                          '±${_fmtWeight(_weightStep)}',
                                          style: const TextStyle(
                                            color: AppColors.accent,
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700,
                                            fontFeatures: AppTextStyles.tabular,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const VerticalDivider(
                                  width: 1,
                                  thickness: 1,
                                  color: AppColors.line,
                                ),
                                Expanded(
                                  child: _InstrumentReadoutCell(
                                    label: _exercise.isCardio ? '时长' : '次数',
                                    value: '$currentReps',
                                    unit: _exercise.isCardio ? '分钟' : '次',
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Divider(height: 1, color: AppColors.line),
                          IntrinsicHeight(
                            child: Row(
                              children: [
                                Expanded(
                                  child: _InstrumentStepperPair(
                                    onMinus: () {
                                      setState(
                                        () => _loadByExercise[_exerciseIndex] =
                                            (currentLoad - _weightStep).clamp(
                                              0,
                                              500,
                                            ),
                                      );
                                      unawaited(_persistSession());
                                    },
                                    onPlus: () {
                                      setState(
                                        () => _loadByExercise[_exerciseIndex] =
                                            currentLoad + _weightStep,
                                      );
                                      unawaited(_persistSession());
                                    },
                                  ),
                                ),
                                const VerticalDivider(
                                  width: 1,
                                  thickness: 1,
                                  color: AppColors.line,
                                ),
                                Expanded(
                                  child: _InstrumentStepperPair(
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
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    // Inline Hairline Rest Control
                    Container(
                      decoration: const BoxDecoration(
                        border: Border.symmetric(
                          horizontal: BorderSide(color: AppColors.line),
                        ),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          const Expanded(
                            child: Text(
                              '组间休息',
                              style: TextStyle(
                                color: AppColors.muted,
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
                              minimumSize: const Size(38, 38),
                            ),
                          ),
                          SizedBox(
                            width: 58,
                            child: Text(
                              '$currentRest 秒',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 14,
                                color: AppColors.text,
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
                              minimumSize: const Size(38, 38),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    // Effort row
                    Row(
                      children: [
                        const Text(
                          '体感',
                          style: TextStyle(
                            color: AppColors.muted,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Wrap(
                            spacing: 8,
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
                    const SizedBox(height: 20),
                    FilledButton(
                      onPressed: _adjusting ? null : _completeSet,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(54),
                      ),
                      child: const Text('完成本组'),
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
                style: const TextStyle(color: AppColors.muted),
              ),
              const SizedBox(height: 12),
              ListTile(
                minTileHeight: 54,
                leading: const Icon(
                  Icons.swap_horiz_rounded,
                  color: AppColors.sage,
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
                leading: const Icon(
                  Icons.remove_circle_outline_rounded,
                  color: AppColors.accent,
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
                leading: const Icon(
                  Icons.skip_next_rounded,
                  color: AppColors.amber,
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

  void _reduceSet() {
    if (_exercise.sets <= 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('至少保留 1 组；不需要请选“结束动作”')),
      );
      return;
    }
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
        ),
      ),
    );
    if (selected == null || !mounted) return;
    final replacement = selected.replace(current);
    setState(() {
      _exercises[_exerciseIndex] = replacement;
      _setIndexByExercise[_exerciseIndex] = 1;
      _loadByExercise[_exerciseIndex] = replacement.loadKg;
      _repsByExercise[_exerciseIndex] = replacement.repsMin;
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
          _repsByExercise[i] = _exercises[i].repsMin;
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
      backgroundColor: AppColors.panel,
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
                const Text(
                  '已完成的组数不会被重置，只会调整剩下的动作。',
                  style: TextStyle(color: AppColors.muted, fontSize: 12),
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
                        backgroundColor: AppColors.panelSoft,
                        foregroundColor: AppColors.accent,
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
                      icon: const Icon(Icons.mic_none_rounded),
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
      backgroundColor: AppColors.panel,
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
                      ? AppColors.sageSoft
                      : AppColors.panelSoft,
                  foregroundColor: doneSets >= ex.sets
                      ? AppColors.sage
                      : AppColors.text,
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

class _InstrumentReadoutCell extends StatelessWidget {
  const _InstrumentReadoutCell({
    required this.label,
    required this.value,
    required this.unit,
    this.badge,
  });

  final String label;
  final String value;
  final String unit;
  final Widget? badge;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: AppColors.muted,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            ?badge,
          ],
        ),
        const SizedBox(height: 12),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                value,
                maxLines: 1,
                style: const TextStyle(
                  fontSize: 38,
                  height: 1.0,
                  fontWeight: FontWeight.w800,
                  color: AppColors.text,
                  letterSpacing: -1.2,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
              const SizedBox(width: 5),
              Text(
                unit,
                maxLines: 1,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.muted,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _InstrumentStepperPair extends StatelessWidget {
  const _InstrumentStepperPair({required this.onMinus, required this.onPlus});

  final VoidCallback onMinus;
  final VoidCallback onPlus;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 46,
    child: Row(
      children: [
        Expanded(
          child: InkWell(
            onTap: onMinus,
            child: const ColoredBox(
              color: AppColors.panelSoft,
              child: Center(
                child: Icon(Icons.remove, size: 20, color: AppColors.text),
              ),
            ),
          ),
        ),
        const VerticalDivider(width: 1, thickness: 1, color: AppColors.line),
        Expanded(
          child: InkWell(
            onTap: onPlus,
            child: const ColoredBox(
              color: AppColors.panelSoft,
              child: Center(
                child: Icon(Icons.add, size: 20, color: AppColors.text),
              ),
            ),
          ),
        ),
      ],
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
            Text(
              finished ? '休息完成' : '休息中',
              style: TextStyle(
                color: finished ? AppColors.sage : AppColors.muted,
                fontWeight: FontWeight.w700,
                fontSize: 13,
                letterSpacing: 0.4,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '$_remainingSeconds 秒',
              style: TextStyle(
                color: finished ? AppColors.sage : AppColors.text,
                fontSize: 48,
                fontWeight: FontWeight.w800,
                fontFeatures: AppTextStyles.tabular,
              ),
            ),
            const SizedBox(height: 16),
            CadenceProgressBar(
              value: progress,
              activeColor: finished ? AppColors.sage : AppColors.accent,
              trackColor: AppColors.line,
              height: 4,
            ),
            const SizedBox(height: 10),
            Text(
              finished ? '提示音已响，可以开始下一组' : '倒计时结束后会响铃提醒',
              style: const TextStyle(color: AppColors.muted, fontSize: 13),
            ),
            const SizedBox(height: 22),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: Text(finished ? '继续训练' : '跳过休息'),
            ),
          ],
        ),
      ),
    );
  }
}
