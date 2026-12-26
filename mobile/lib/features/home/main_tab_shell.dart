import 'dart:async';

import 'package:clock/clock.dart';

import 'package:flutter/material.dart';

import '../../models/exercise_catalog.dart';
import '../../models/workout_record.dart';
import '../../services/active_workout_coordinator.dart';
import '../../services/api_client.dart';
import '../../services/local_store.dart';
import '../../services/update_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/interaction_widgets.dart';
import '../account/account_screen.dart';
import '../course_packs/course_packs_screen.dart';
import '../history/history_screen.dart';
import '../workout/workout_screen.dart';
import 'home_screen.dart';

/// Root 4-tab shell featuring instant cross-fade transitions, Android back-to-home
/// handling, and a persistent live workout mini-bar when a session is minimized.
class MainTabShell extends StatefulWidget {
  const MainTabShell({
    super.key,
    required this.onLogout,
    required this.apiClient,
    required this.updateService,
    required this.store,
    this.autoCheckUpdate = false,
  });

  final Future<void> Function() onLogout;
  final ApiClient apiClient;
  final UpdateService updateService;
  final FitRelayStore store;
  final bool autoCheckUpdate;

  @override
  State<MainTabShell> createState() => _MainTabShellState();
}

class _MainTabShellState extends State<MainTabShell> {
  final CircularRevealTabController _tabController =
      CircularRevealTabController();
  StreamSubscription<String>? _notifActionSub;
  bool _restoringWorkout = false;

  @override
  void initState() {
    super.initState();
    final coordinator = ActiveWorkoutCoordinator.instance;
    coordinator.ensureEventStreamAttached();
    coordinator.addListener(_onCoordinatorChanged);
    _notifActionSub = coordinator.notificationActions.listen(
      _onNotificationAction,
    );
  }

  @override
  void dispose() {
    _notifActionSub?.cancel();
    _notifActionSub = null;
    ActiveWorkoutCoordinator.instance.removeListener(_onCoordinatorChanged);
    super.dispose();
  }

  void _onCoordinatorChanged() {
    if (mounted) setState(() {});
  }

  void _onNotificationAction(String action) {
    if (action == 'open_workout') unawaited(_restoreMinimizedWorkout());
  }

  Future<void> _restoreMinimizedWorkout([String? expectedId]) async {
    if (!mounted ||
        _restoringWorkout ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final coordinator = ActiveWorkoutCoordinator.instance;
    // Resolve the current account's latest snapshot, even if the user tapped
    // the bar in the same frame as a notification extension or skip.
    final session = coordinator.minimizedSession;
    if (coordinator.isWorkoutScreenOpen ||
        session == null ||
        session.plan.exercises.isEmpty ||
        (expectedId != null && expectedId != session.sessionId)) {
      return;
    }
    _restoringWorkout = true;
    try {
      AppHaptics.selection();
      final reduced = MediaQuery.disableAnimationsOf(context);
      await Navigator.of(context).push<void>(
        PageRouteBuilder<void>(
          transitionDuration: reduced ? Duration.zero : AppMotion.medium,
          reverseTransitionDuration: reduced ? Duration.zero : AppMotion.short,
          pageBuilder: (_, _, _) => WorkoutScreen(
            plan: session.plan,
            resumeSession: session,
            store: widget.store,
            apiClient: widget.apiClient,
          ),
          transitionsBuilder: (_, animation, _, child) {
            final curved = CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutCubic,
            );
            return SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.14),
                end: Offset.zero,
              ).animate(curved),
              child: FadeTransition(opacity: curved, child: child),
            );
          },
        ),
      );
    } finally {
      _restoringWorkout = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final rawMinimized = ActiveWorkoutCoordinator.instance.minimizedSession;
    final minimized =
        rawMinimized != null && rawMinimized.plan.exercises.isNotEmpty
        ? rawMinimized
        : null;

    return CircularRevealTabScaffold(
      controller: _tabController,
      bottomBarOverlay: minimized == null
          ? null
          : _PersistentWorkoutMiniBar(
              session: minimized,
              onRestore: () => _restoreMinimizedWorkout(minimized.sessionId),
            ),
      tabs: [
        CircularRevealTabItem(
          label: '今天',
          icon: Icons.bolt_outlined,
          activeIcon: Icons.bolt_rounded,
          builder: (_) => HomeScreen(
            onLogout: widget.onLogout,
            apiClient: widget.apiClient,
            updateService: widget.updateService,
            store: widget.store,
            autoCheckUpdate: widget.autoCheckUpdate,
            embeddedInShell: true,
            onRestoreWorkout: (id) => _restoreMinimizedWorkout(id),
            onSwitchTab: (index) => _tabController.switchTo(index),
          ),
        ),
        CircularRevealTabItem(
          label: '课程',
          icon: Icons.layers_outlined,
          activeIcon: Icons.layers_rounded,
          builder: (_) => CoursePacksScreen(
            store: widget.store,
            apiClient: widget.apiClient,
          ),
        ),
        CircularRevealTabItem(
          label: '记录',
          icon: Icons.timeline_outlined,
          activeIcon: Icons.timeline_rounded,
          builder: (_) =>
              HistoryScreen(store: widget.store, apiClient: widget.apiClient),
        ),
        CircularRevealTabItem(
          label: '我的',
          icon: Icons.person_outline_rounded,
          activeIcon: Icons.person_rounded,
          builder: (_) => AccountScreen(
            onLogout: widget.onLogout,
            apiClient: widget.apiClient,
            updateService: widget.updateService,
            store: widget.store,
          ),
        ),
      ],
    );
  }
}

class _PersistentWorkoutMiniBar extends StatefulWidget {
  const _PersistentWorkoutMiniBar({
    required this.session,
    required this.onRestore,
  });

  final ActiveWorkoutSession session;
  final VoidCallback onRestore;

  @override
  State<_PersistentWorkoutMiniBar> createState() =>
      _PersistentWorkoutMiniBarState();
}

class _PersistentWorkoutMiniBarState extends State<_PersistentWorkoutMiniBar> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      ActiveWorkoutCoordinator.instance.reconcileMinimizedTimer();
      setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  String _mmss(int seconds) {
    final s = seconds.clamp(0, 24 * 60 * 60);
    final m = s ~/ 60;
    final r = s % 60;
    return '$m:${r.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final s = widget.session;
    if (s.plan.exercises.isEmpty) return const SizedBox.shrink();
    final idx = s.currentExerciseIndex.clamp(0, s.plan.exercises.length - 1);
    final exercise = s.plan.exercises[idx];
    final currentSet = s.perExerciseSetIndex[idx] ?? 1;
    final nowMs = clock.now().millisecondsSinceEpoch;
    final restRemaining = s.restEndsAtMs == null
        ? 0
        : ((s.restEndsAtMs! - nowMs) / 1000).ceil().clamp(0, 600);
    final isResting = restRemaining > 0;
    final timer = s.setTimer;
    final timedStatus = timer == null
        ? null
        : timer.isDoneAt(nowMs)
        ? '目标达成 · 点按记录'
        : '${timer.isRunning ? '计时中' : '已暂停'} · ${_mmss(timer.remainingSecondsAt(nowMs))}';
    final elapsedSec = ((nowMs - s.startedAtMs) / 1000).floor().clamp(0, 86400);

    return Container(
      key: const ValueKey('persistent_workout_mini_bar'),
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
      decoration: BoxDecoration(
        color: c.background,
        border: Border(top: BorderSide(color: c.line)),
      ),
      child: Material(
        color: c.isDark ? const Color(0xFF221F1C) : const Color(0xFF1F1C18),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: InkWell(
          onTap: widget.onRestore,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: (isResting ? c.accent : c.sage).withValues(
                      alpha: 0.18,
                    ),
                    border: Border.all(
                      color: isResting ? c.accent : c.sage,
                      width: 2,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    isResting || timer != null
                        ? Icons.timer_rounded
                        : Icons.fitness_center_rounded,
                    size: 17,
                    color: isResting ? c.accent : c.sage,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        isResting
                            ? '组间休息 · ${_mmss(restRemaining)}'
                            : timedStatus ??
                                  '${exerciseDisplayName(exercise.slug, fallbackName: exercise.name)} · 第 $currentSet/${exercise.sets} 组',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          fontFeatures: AppTextStyles.tabular,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        isResting
                            ? '下一组：${exerciseDisplayName(exercise.slug, fallbackName: exercise.name)} 第 $currentSet 组'
                            : timer != null
                            ? '${exerciseDisplayName(exercise.slug, fallbackName: exercise.name)} · 已练 ${_mmss(timer.elapsedMsAt(nowMs) ~/ 1000)}'
                            : '已练 ${_mmss(elapsedSec)} · 累计 ${s.completedSets} 组',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFB5ADA2),
                          fontSize: 12,
                          fontFeatures: AppTextStyles.tabular,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: c.accent,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  child: Text(
                    '继续',
                    style: TextStyle(
                      color: c.onAccent,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
