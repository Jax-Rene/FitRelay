import 'dart:async';
import 'dart:math' as math;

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
import '../../widgets/coach_companion.dart';
import '../../widgets/interaction_widgets.dart';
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
  String? _coachReaction;
  CoachMood _coachReactionMood = CoachMood.cheer;
  int _coachReactionSeq = 0;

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

  (String, CoachMood) _buildSetReaction({
    required WorkoutExercise exercise,
    required int setIndex,
    required double loadKg,
    required SetEffort? effort,
    required ExerciseCapability? capability,
  }) {
    final isLastSet = setIndex >= exercise.sets;
    final prBeat = capability != null &&
        capability.lastLoadKg > 0 &&
        loadKg > capability.lastLoadKg;
    if (prBeat) {
      final diff = loadKg - capability.lastLoadKg;
      final diffText = diff % 1 == 0
          ? diff.toStringAsFixed(0)
          : diff.toStringAsFixed(1);
      return ('比上次涨了 $diffText kg，状态真在线！', CoachMood.proud);
    }
    if (isLastSet) {
      return ('最后一组顶住了！换口气准备下一个动作。', CoachMood.proud);
    }
    if (effort == SetEffort.heavy) {
      return ('这组确实吃力，歇透一点，不行就减 2.5 kg。', CoachMood.rest);
    }
    if (effort == SetEffort.easy) {
      return ('看起来挺轻松的，下组想试试加点重量吗？', CoachMood.ready);
    }
    if (setIndex == 1) {
      return ('开局很稳，抖抖手臂准备第二组。', CoachMood.cheer);
    }
    return ('节奏刚好，继续保持这个控制感！', CoachMood.cheer);
  }

  void _completeSet() {
    HapticFeedback.mediumImpact();
    final setIndex = _currentSetIndex;
    final restSec = _currentRest;
    final effort = _selectedEffort;
    final prevCap = _capabilities[_exercise.slug];
    final reaction = _buildSetReaction(
      exercise: _exercise,
      setIndex: setIndex,
      loadKg: _currentLoad,
      effort: effort,
      capability: prevCap,
    );
    final log = CompletedSetLog(
      exerciseSlug: _exercise.slug,
      exerciseName: _exercise.name,
      setIndex: setIndex,
      loadKg: _currentLoad,
      reps: _currentReps,
      effort: effort,
      completedAtMs: DateTime.now().millisecondsSinceEpoch,
    );

    setState(() {
      _setBurstCount++;
      _completedSetLogs.add(log);
      _selectedEffort = null;
      _coachReaction = reaction.$1;
      _coachReactionMood = reaction.$2;
      _coachReactionSeq++;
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

  void _updateExerciseRestSeconds(int nextRest) {
    final clamped = nextRest.clamp(15, 300);
    setState(() {
      _restByExercise[_exerciseIndex] = clamped;
      _exercises[_exerciseIndex] = _exercise.copyWith(restSeconds: clamped);
    });
    unawaited(_persistSession());
    if (!_exercise.isCardio) {
      unawaited(
        _store.saveExercisePreset(
          slug: _exercise.slug,
          restSeconds: clamped,
        ),
      );
    }
  }

  void _showRestDurationPicker() {
    var selectedRest = _currentRest;
    const wheelOptions = <int>[15, 30, 45, 60, 75, 90, 105, 120, 135, 150, 180, 210, 240];
    const quickOptions = <int>[30, 45, 60, 90, 120, 150, 180];
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.colors.panel,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      '组间休息时长',
                      style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w800,
                        color: context.colors.text,
                      ),
                    ),
                    const Spacer(),
                    RollingDigitText(
                      '$selectedRest',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: context.colors.accent,
                        fontFeatures: AppTextStyles.tabular,
                      ),
                    ),
                    const SizedBox(width: 3),
                    Text(
                      '秒',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: context.colors.accent,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '轻划滚轮带惯性选时长，会自动记住「${_exercise.name}」的偏好',
                  style: TextStyle(color: context.colors.muted, fontSize: 12.5),
                ),
                const SizedBox(height: 16),
                InertiaWheelPicker(
                  values: wheelOptions,
                  selectedValue: selectedRest,
                  unitLabel: '秒',
                  height: 76,
                  itemExtent: 58,
                  onChanged: (value) =>
                      setSheetState(() => selectedRest = value),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: quickOptions.map((candidate) {
                    return ChoiceChip(
                      label: Text('$candidate秒'),
                      selected: selectedRest == candidate,
                      onSelected: (_) =>
                          setSheetState(() => selectedRest = candidate),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: () {
                    Navigator.pop(sheetContext);
                    _updateExerciseRestSeconds(selectedRest);
                  },
                  style: FilledButton.styleFrom(
                    backgroundColor: context.colors.accent,
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('确定'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showRest({required int seconds, int? endsAtMs}) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.colors.panel,
      isScrollControlled: true,
      builder: (context) => _RestCountdownSheet(
        seconds: seconds,
        restEndsAtMs: endsAtMs,
        totalSeconds: seconds,
        store: _store,
        onRestSecondsChanged: _updateExerciseRestSeconds,
        onRestEndsAtChanged: (int nextEndsAtMs) {
          _restEndsAtMs = nextEndsAtMs;
          unawaited(_persistSession());
        },
      ),
    ).whenComplete(() {
      if (!mounted) return;
      _restEndsAtMs = null;
      unawaited(_persistSession());
    });
  }

  void _openCurrentExerciseDetail() {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ExerciseDetailScreen(
          entry: resolveExerciseDetailEntry(_exercise),
          store: _store,
          closeLabel: '返回训练',
        ),
      ),
    );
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

  Color _headerAmbientColor(AppPalette c, double progress) {
    final p = progress.clamp(0.0, 1.0);
    if (p <= 0.0) return c.background;
    if (p < 0.5) {
      return Color.lerp(c.background, c.accentSoft, 0.35 + p * 0.5)!;
    }
    if (p < 1.0) {
      return Color.lerp(c.accentSoft, c.sageSoft, (p - 0.5) * 1.4)!;
    }
    return Color.lerp(c.background, c.sageSoft, 0.82)!;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final totalSets = _exercises.fold<int>(0, (sum, item) => sum + item.sets);
    final progress = totalSets <= 0
        ? 0.0
        : (_completedSets / totalSets).clamp(0.0, 1.0);
    final ambientColor = _headerAmbientColor(c, progress);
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
        appBar: PreferredSize(
          preferredSize: const Size.fromHeight(kToolbarHeight),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 380),
            curve: Curves.easeOutCubic,
            color: ambientColor,
            child: AppBar(
              backgroundColor: Colors.transparent,
              elevation: 0,
              scrolledUnderElevation: 0,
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
          ),
        ),
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              _WorkoutLinkedHeader(
                key: const ValueKey('workout_linked_header'),
                ambientColor: ambientColor,
                progress: progress,
                completedSets: _completedSets,
                totalSets: totalSets,
                exerciseIndex: _exerciseIndex,
                exerciseCount: _exercises.length,
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 6, 20, 18),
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
                    const SizedBox(height: 2),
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
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          children: [
                            Hero(
                              tag: 'workout-${_exercise.slug}-$_exerciseIndex',
                              child: Semantics(
                                button: true,
                                label: '查看${_exercise.name}动作详情',
                                child: Tooltip(
                                  message: '查看${_exercise.name}动作详情',
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(6),
                                    child: SizedBox(
                                      width: 64,
                                      height: 64,
                                      child: Stack(
                                        fit: StackFit.expand,
                                        children: [
                                          ColoredBox(
                                            color: Colors.white,
                                            child: Image.asset(
                                              exerciseImageAsset(
                                                _exercise.slug,
                                              ),
                                              width: 64,
                                              height: 64,
                                              fit: BoxFit.cover,
                                            ),
                                          ),
                                          Positioned.fill(
                                            child: Material(
                                              type: MaterialType.transparency,
                                              child: InkWell(
                                                onTap:
                                                    _openCurrentExerciseDetail,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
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
                    if (_coachReaction != null) ...[
                      const SizedBox(height: 8),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 240),
                        child: Row(
                          key: ValueKey(_coachReactionSeq),
                          children: [
                            CoachCompanionAvatar(
                              mood: _coachReactionMood,
                              size: 36,
                              triggerKey: _coachReactionSeq,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: HandDrawnSpeechCard(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 7,
                                ),
                                child: Text(
                                  _coachReaction!,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: context.colors.text,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    height: 1.35,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    // Interactive linked set checklist pills (tap active set to check off)
                    _InteractiveSetChecklist(
                      totalSets: _exercise.sets,
                      currentSet: currentSet,
                      enabled: !_adjusting,
                      onCheckCurrent: _completeSet,
                    ),
                    const SizedBox(height: 6),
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
                    const SizedBox(height: 8),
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
                            onPressed: () =>
                                _updateExerciseRestSeconds(currentRest - 15),
                            tooltip: '减少休息 15 秒',
                            icon: const Icon(Icons.remove, size: 18),
                            style: IconButton.styleFrom(
                              minimumSize: const Size(36, 36),
                            ),
                          ),
                          Tooltip(
                            message: '选择组间休息时长',
                            child: InkWell(
                              borderRadius: BorderRadius.circular(6),
                              onTap: _showRestDurationPicker,
                              child: SizedBox(
                                width: 62,
                                height: 34,
                                child: Center(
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
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: () =>
                                _updateExerciseRestSeconds(currentRest + 15),
                            tooltip: '增加休息 15 秒',
                            icon: const Icon(Icons.add, size: 18),
                            style: IconButton.styleFrom(
                              minimumSize: const Size(36, 36),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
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
                    const SizedBox(height: 12),
                    CompletionFeedbackButton(
                      key: const ValueKey('complete_set_button'),
                      label: '完成本组',
                      onPressed: _adjusting ? null : _completeSet,
                      resetAfterComplete: true,
                      delayCallbackUntilComplete: false,
                      height: 50,
                      borderRadius: 8,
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

class _WorkoutLinkedHeader extends StatelessWidget {
  const _WorkoutLinkedHeader({
    super.key,
    required this.ambientColor,
    required this.progress,
    required this.completedSets,
    required this.totalSets,
    required this.exerciseIndex,
    required this.exerciseCount,
  });

  final Color ambientColor;
  final double progress;
  final int completedSets;
  final int totalSets;
  final int exerciseIndex;
  final int exerciseCount;

  String get _statusCaption {
    if (progress <= 0) return '勾选完成一组，联动全局进度';
    if (progress < 0.5) return '状态渐入佳境，保持呼吸节奏';
    if (progress < 1.0) return '过半冲刺中，离收官越来越近';
    return '全部组数完成，太稳了！';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final pct = (progress * 100).round();
    final ringColor = progress >= 1.0 ? c.sage : c.accent;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 380),
      curve: Curves.easeOutCubic,
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
      decoration: BoxDecoration(
        color: ambientColor,
        border: Border(
          bottom: BorderSide(
            color: progress > 0
                ? ringColor.withValues(alpha: 0.24)
                : c.line,
          ),
        ),
      ),
      child: Row(
        children: [
          LinkedProgressRing(
            progress: progress,
            size: 40,
            strokeWidth: 4.0,
            activeColor: ringColor,
            center: RollingDigitText(
              '$pct%',
              style: TextStyle(
                color: c.text,
                fontSize: 11,
                fontWeight: FontWeight.w800,
                fontFeatures: AppTextStyles.tabular,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    RollingDigitText(
                      '$completedSets',
                      style: TextStyle(
                        color: ringColor,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        fontFeatures: AppTextStyles.tabular,
                      ),
                    ),
                    Flexible(
                      child: Text(
                        ' / $totalSets 组已完成',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: c.text,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          fontFeatures: AppTextStyles.tabular,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 1),
                Text(
                  _statusCaption,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: c.muted,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: c.panel.withValues(alpha: 0.8),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: c.line),
            ),
            child: Text(
              '${exerciseIndex + 1}/$exerciseCount',
              style: TextStyle(
                color: c.text,
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                fontFeatures: AppTextStyles.tabular,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _InteractiveSetChecklist extends StatelessWidget {
  const _InteractiveSetChecklist({
    required this.totalSets,
    required this.currentSet,
    required this.enabled,
    required this.onCheckCurrent,
  });

  final int totalSets;
  final int currentSet;
  final bool enabled;
  final VoidCallback onCheckCurrent;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (var i = 0; i < totalSets; i++)
          Builder(
            builder: (context) {
              final setNum = i + 1;
              final done = setNum < currentSet;
              final isCurrent = setNum == currentSet;
              final pill = AnimatedContainer(
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: done
                      ? c.sageSoft
                      : isCurrent
                      ? c.accentSoft
                      : c.panelSoft,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: done
                        ? c.sage
                        : isCurrent
                        ? c.accent
                        : c.line,
                    width: isCurrent ? 1.2 : 0.9,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 240),
                      width: 16,
                      height: 16,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: done ? c.sage : Colors.transparent,
                        border: Border.all(
                          color: done
                              ? c.sage
                              : isCurrent
                              ? c.accent
                              : c.lineStrong,
                          width: 1.5,
                        ),
                      ),
                      child: done
                          ? const Icon(
                              Icons.check_rounded,
                              size: 11,
                              color: Colors.white,
                            )
                          : null,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '组$setNum',
                      style: TextStyle(
                        color: done
                            ? c.sage
                            : isCurrent
                            ? c.accent
                            : c.muted,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        fontFeatures: AppTextStyles.tabular,
                      ),
                    ),
                  ],
                ),
              );

              if (!isCurrent) return pill;
              return Semantics(
                button: true,
                label: '勾选完成第 $setNum 组',
                child: GestureDetector(
                  key: ValueKey('check_set_pill_$setNum'),
                  onTap: enabled ? onCheckCurrent : null,
                  child: pill,
                ),
              );
            },
          ),
      ],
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
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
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
        const SizedBox(height: 6),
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
                  fontSize: 34,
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
        const SizedBox(height: 8),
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
    this.store,
    this.onRestSecondsChanged,
    this.onRestEndsAtChanged,
  });

  final int seconds;
  final int? restEndsAtMs;
  final int? totalSeconds;
  final FitRelayStore? store;
  final ValueChanged<int>? onRestSecondsChanged;
  final ValueChanged<int>? onRestEndsAtChanged;

  @override
  State<_RestCountdownSheet> createState() => _RestCountdownSheetState();
}

class _RestCountdownSheetState extends State<_RestCountdownSheet>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  static const _soundChannel = MethodChannel(
    'ai.suilian.suilian_ai/rest_timer',
  );
  static const _quickPresets = <int>[60, 90, 120, 180];

  Timer? _timer;
  late int _remainingSeconds;
  late int _totalSeconds;
  late int _configuredRestSeconds;
  int? _restEndsAtMs;
  bool _soundPlayed = false;
  bool _tickSoundEnabled = true;
  bool _restCustomizedInSheet = false;
  bool _reduceMotion = false;

  late final AnimationController _pulseController;
  late final AnimationController _arcController;

  double get _targetProgress =>
      (1 - _remainingSeconds / _totalSeconds.clamp(1, 600)).clamp(0.0, 1.0);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _remainingSeconds = widget.seconds;
    _totalSeconds = (widget.totalSeconds ?? widget.seconds).clamp(1, 600);
    _configuredRestSeconds = (widget.totalSeconds ?? widget.seconds).clamp(
      15,
      300,
    );
    _restEndsAtMs = widget.restEndsAtMs;
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    );
    _arcController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
      value: _targetProgress,
    );
    unawaited(_loadTickSoundPref());
    _startTimer();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
  }

  Future<void> _loadTickSoundPref() async {
    final store = widget.store;
    if (store == null) return;
    final enabled = await store.loadRestTickSoundEnabled();
    if (!mounted) return;
    setState(() => _tickSoundEnabled = enabled);
  }

  Future<void> _toggleTickSound() async {
    final next = !_tickSoundEnabled;
    setState(() => _tickSoundEnabled = next);
    if (next) {
      unawaited(
        _playTickSound(
          isTock: _remainingSeconds.isEven,
          isFinalCountdown: false,
        ),
      );
    }
    await widget.store?.saveRestTickSoundEnabled(next);
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  void _animateArc() {
    final next = _targetProgress;
    if (_reduceMotion) {
      _arcController.value = next;
    } else {
      _arcController.animateTo(next, curve: Curves.easeOutCubic);
    }
  }

  void _triggerPulse() {
    if (_reduceMotion) return;
    _pulseController.forward(from: 0);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || _restEndsAtMs == null) {
      return;
    }
    final remaining =
        ((_restEndsAtMs! - DateTime.now().millisecondsSinceEpoch) / 1000)
            .ceil()
            .clamp(0, 600);
    if (!mounted) return;
    if (remaining <= 0) {
      _complete();
    } else {
      setState(() => _remainingSeconds = remaining);
      _animateArc();
    }
  }

  void _tick() {
    if (_remainingSeconds <= 1) {
      _complete();
      return;
    }
    setState(() => _remainingSeconds--);
    _animateArc();
    _triggerPulse();
    final isFinal = _remainingSeconds <= 3;
    if (_tickSoundEnabled) {
      unawaited(
        _playTickSound(
          isTock: _remainingSeconds.isEven,
          isFinalCountdown: isFinal,
        ),
      );
    }
    if (isFinal) {
      HapticFeedback.selectionClick();
    }
  }

  void _complete() {
    _timer?.cancel();
    setState(() => _remainingSeconds = 0);
    _animateArc();
    _triggerPulse();
    if (!_soundPlayed) {
      _soundPlayed = true;
      HapticFeedback.heavyImpact();
      unawaited(_playCompletionSound());
    }
  }

  void _adjustRestBy(int delta) {
    HapticFeedback.selectionClick();
    final wasFinished = _remainingSeconds == 0;
    final nextConfigured = (_configuredRestSeconds + delta).clamp(15, 300);
    final nextRemaining = (_remainingSeconds + delta).clamp(1, 600);
    final nextTotal = (_totalSeconds + delta).clamp(nextRemaining, 600);
    final nextEndsAt =
        DateTime.now().millisecondsSinceEpoch + nextRemaining * 1000;
    setState(() {
      _configuredRestSeconds = nextConfigured;
      _remainingSeconds = nextRemaining;
      _totalSeconds = nextTotal;
      _restEndsAtMs = nextEndsAt;
      _restCustomizedInSheet = true;
      if (wasFinished) _soundPlayed = false;
    });
    _animateArc();
    _triggerPulse();
    if (wasFinished) {
      _startTimer();
    }
    widget.onRestSecondsChanged?.call(nextConfigured);
    widget.onRestEndsAtChanged?.call(nextEndsAt);
  }

  void _selectRestPreset(int seconds) {
    HapticFeedback.selectionClick();
    final nextEndsAt = DateTime.now().millisecondsSinceEpoch + seconds * 1000;
    setState(() {
      _configuredRestSeconds = seconds;
      _totalSeconds = seconds;
      _remainingSeconds = seconds;
      _restEndsAtMs = nextEndsAt;
      _soundPlayed = false;
      _restCustomizedInSheet = true;
    });
    _animateArc();
    _triggerPulse();
    _startTimer();
    widget.onRestSecondsChanged?.call(seconds);
    widget.onRestEndsAtChanged?.call(nextEndsAt);
  }

  Future<void> _playTickSound({
    required bool isTock,
    required bool isFinalCountdown,
  }) async {
    try {
      await _soundChannel.invokeMethod<void>('playTickSound', {
        'isTock': isTock,
        'isFinalCountdown': isFinalCountdown,
      });
    } on MissingPluginException {
      await SystemSound.play(SystemSoundType.click);
    } on PlatformException {
      await SystemSound.play(SystemSoundType.click);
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
    _pulseController.dispose();
    _arcController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final finished = _remainingSeconds == 0;
    final isFinal = !finished && _remainingSeconds <= 3;
    final c = context.colors;
    final activeColor = finished
        ? c.sage
        : isFinal
        ? c.danger
        : c.accent;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                CoachCompanionAvatar(
                  size: 40,
                  mood: finished
                      ? CoachMood.proud
                      : (isFinal || _remainingSeconds <= 15
                            ? CoachMood.ready
                            : CoachMood.rest),
                  triggerKey: finished
                      ? 3
                      : isFinal
                      ? 2
                      : _remainingSeconds <= 15
                      ? 1
                      : 0,
                ),
                Expanded(
                  child: Center(
                    child: CompletionSparkBurst(
                      triggerKey: finished ? 1 : 0,
                      size: 36,
                      color: c.sage,
                      secondaryColor: c.accent,
                      child: Text(
                        finished ? '休息完成' : '休息中',
                        style: TextStyle(
                          color: finished ? c.sage : c.muted,
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: _tickSoundEnabled ? '关闭滴答声' : '开启滴答声',
                  onPressed: _toggleTickSound,
                  icon: Icon(
                    _tickSoundEnabled
                        ? Icons.volume_up_rounded
                        : Icons.volume_off_rounded,
                    size: 20,
                    color: _tickSoundEnabled ? c.text : c.muted,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: 176,
              height: 176,
              child: AnimatedBuilder(
                animation: Listenable.merge([
                  _pulseController,
                  _arcController,
                ]),
                builder: (context, child) {
                  final pulse = Curves.easeOut.transform(
                    _pulseController.value,
                  );
                  final digitBounce = _reduceMotion
                      ? 1.0
                      : 1.0 + 0.035 * math.sin(math.pi * pulse);
                  return CustomPaint(
                    painter: _RestCountdownRingPainter(
                      progress: _arcController.value,
                      pulse: _reduceMotion ? 0.0 : pulse,
                      activeColor: activeColor,
                      trackColor: c.backgroundRaised,
                      tickColor: c.line,
                      finished: finished,
                    ),
                    child: Center(
                      child: Transform.scale(
                        scale: digitBounce,
                        child: child,
                      ),
                    ),
                  );
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AnimatedValueText(
                      '$_remainingSeconds 秒',
                      slideOffset: 5.0,
                      duration: const Duration(milliseconds: 160),
                      style: TextStyle(
                        color: finished ? c.sage : c.text,
                        fontSize: 38,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.8,
                        fontFeatures: AppTextStyles.tabular,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      isFinal
                          ? '倒数准备'
                          : finished
                          ? '准备下一组'
                          : '目标 $_configuredRestSeconds 秒',
                      style: TextStyle(
                        color: isFinal ? c.danger : c.muted,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        fontFeatures: AppTextStyles.tabular,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              runSpacing: 6,
              children: [
                OutlinedButton(
                  onPressed: () => _adjustRestBy(-15),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('-15s', style: TextStyle(fontSize: 12)),
                ),
                for (final sec in _quickPresets)
                  ChoiceChip(
                    label: Text(
                      '${sec}s',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    selected: _configuredRestSeconds == sec,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onSelected: (_) => _selectRestPreset(sec),
                  ),
                OutlinedButton(
                  onPressed: () => _adjustRestBy(15),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('+15s', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            const SizedBox(height: 12),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              child: Text(
                finished
                    ? '提示音已响，可以开始下一组'
                    : _restCustomizedInSheet
                    ? '已记住本动作休息 $_configuredRestSeconds 秒 · 到点叫你'
                    : isFinal
                    ? '3、2、1，稳住呼吸准备上！'
                    : _remainingSeconds <= 15
                    ? '深吸一口气，准备回到器械前'
                    : '喝口水，抖抖手臂放松一下',
                key: ValueKey(
                  '${finished}_${_restCustomizedInSheet}_${isFinal}_${_remainingSeconds <= 15}',
                ),
                textAlign: TextAlign.center,
                style: TextStyle(color: c.muted, fontSize: 12.5),
              ),
            ),
            const SizedBox(height: 18),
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

class _RestCountdownRingPainter extends CustomPainter {
  const _RestCountdownRingPainter({
    required this.progress,
    required this.pulse,
    required this.activeColor,
    required this.trackColor,
    required this.tickColor,
    required this.finished,
  });

  final double progress;
  final double pulse;
  final Color activeColor;
  final Color trackColor;
  final Color tickColor;
  final bool finished;

  static const int _tickCount = 36;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final baseRadius = math.min(size.width, size.height) / 2 - 14;
    final clampedProgress = progress.clamp(0.0, 1.0);

    // Subtle radial pulse halo on each tick.
    if (pulse > 0.0 && pulse < 1.0) {
      final haloRadius = baseRadius * (1.0 + 0.08 * pulse);
      final haloAlpha = (0.42 * (1.0 - pulse)).clamp(0.0, 1.0);
      final haloPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0 + 2.0 * (1.0 - pulse)
        ..color = activeColor.withValues(alpha: haloAlpha);
      canvas.drawCircle(center, haloRadius, haloPaint);
    }

    // Dial tick marks around outer perimeter.
    final tickOuter = baseRadius + 9;
    final tickInner = baseRadius + 4.5;
    final majorInner = baseRadius + 2.5;
    final tickPaint = Paint()
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    for (var i = 0; i < _tickCount; i++) {
      final fraction = i / _tickCount;
      final angle = -math.pi / 2 + fraction * 2 * math.pi;
      final isMajor = i % 9 == 0;
      final isLit = finished || fraction <= clampedProgress;
      tickPaint
        ..strokeWidth = isMajor ? 2.0 : 1.2
        ..color = isLit
            ? activeColor.withValues(alpha: isMajor ? 0.9 : 0.6)
            : tickColor.withValues(alpha: isMajor ? 0.85 : 0.45);
      final inner = isMajor ? majorInner : tickInner;
      final p1 = Offset(
        center.dx + math.cos(angle) * inner,
        center.dy + math.sin(angle) * inner,
      );
      final p2 = Offset(
        center.dx + math.cos(angle) * tickOuter,
        center.dy + math.sin(angle) * tickOuter,
      );
      canvas.drawLine(p1, p2, tickPaint);
    }

    // Track ring.
    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..color = trackColor;
    canvas.drawCircle(center, baseRadius, trackPaint);

    // Sweeping progress arc.
    if (clampedProgress > 0) {
      final sweep = clampedProgress * 2 * math.pi;
      final arcPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..strokeCap = StrokeCap.round
        ..color = activeColor;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: baseRadius),
        -math.pi / 2,
        sweep,
        false,
        arcPaint,
      );

      // Glowing leading dot.
      if (!finished) {
        final tipAngle = -math.pi / 2 + sweep;
        final tip = Offset(
          center.dx + math.cos(tipAngle) * baseRadius,
          center.dy + math.sin(tipAngle) * baseRadius,
        );
        canvas.drawCircle(
          tip,
          7,
          Paint()..color = activeColor.withValues(alpha: 0.24),
        );
        canvas.drawCircle(tip, 4, Paint()..color = activeColor);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _RestCountdownRingPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.pulse != pulse ||
      oldDelegate.activeColor != activeColor ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.tickColor != tickColor ||
      oldDelegate.finished != finished;
}
