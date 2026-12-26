/// Running time survives minimization and process restarts. Only active
/// segments count, even when a pause lands between whole seconds.
class SetTimer {
  static const int minTargetSeconds = 1;
  static const int maxTargetSeconds = 180 * 60;

  factory SetTimer({
    required String itemId,
    required int setIndex,
    required int targetSeconds,
    int elapsedMs = 0,
    int? startedAtMs,
  }) {
    final target = targetSeconds.clamp(minTargetSeconds, maxTargetSeconds);
    final elapsed = elapsedMs.clamp(0, target * 1000);
    return SetTimer._(
      itemId,
      setIndex,
      target,
      elapsed,
      elapsed == target * 1000 ? null : startedAtMs,
    );
  }

  const SetTimer._(
    this.itemId,
    this.setIndex,
    this.targetSeconds,
    this.elapsedMs,
    this.startedAtMs,
  );
  final String itemId;
  final int setIndex;
  final int targetSeconds;
  final int elapsedMs;
  final int? startedAtMs;

  int get targetMs => targetSeconds * 1000;
  bool get isRunning => startedAtMs != null;
  int? get endsAtMs => isRunning ? startedAtMs! + targetMs - elapsedMs : null;

  int elapsedMsAt(int nowMs) {
    final started = startedAtMs;
    if (started == null || nowMs <= started) return elapsedMs;
    return elapsedMs + (nowMs - started).clamp(0, targetMs - elapsedMs);
  }

  int remainingSecondsAt(int nowMs) =>
      (targetMs - elapsedMsAt(nowMs) + 999) ~/ 1000;
  bool isDoneAt(int nowMs) => elapsedMsAt(nowMs) == targetMs;

  SetTimer start(int nowMs) {
    if (isDoneAt(nowMs)) return pause(nowMs);
    return isRunning
        ? this
        : SetTimer._(itemId, setIndex, targetSeconds, elapsedMs, nowMs);
  }

  SetTimer pause(int nowMs) => !isRunning
      ? this
      : SetTimer._(itemId, setIndex, targetSeconds, elapsedMsAt(nowMs), null);

  SetTimer reset() => !isRunning && elapsedMs == 0
      ? this
      : SetTimer._(itemId, setIndex, targetSeconds, 0, null);

  Map<String, dynamic> toJson() => {
    'item_id': itemId,
    'set_index': setIndex,
    'target_seconds': targetSeconds,
    'elapsed_ms': elapsedMs,
    if (startedAtMs != null) 'started_at_ms': startedAtMs,
  };

  /// A bad timer should never prevent restoring the rest of the workout.
  static SetTimer? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['item_id'];
    final index = raw['set_index'];
    final seconds = raw['target_seconds'];
    final elapsed = raw['elapsed_ms'] ?? 0;
    final started = raw['started_at_ms'];
    if (id is! String ||
        id.trim().isEmpty ||
        index is! int ||
        index < 1 ||
        index > 10000 ||
        seconds is! int ||
        seconds < minTargetSeconds ||
        seconds > maxTargetSeconds ||
        elapsed is! int ||
        elapsed < 0 ||
        elapsed > seconds * 1000 ||
        (started != null &&
            (started is! int || started < 0 || started > 8640000000000000))) {
      return null;
    }
    return SetTimer(
      itemId: id.trim(),
      setIndex: index,
      targetSeconds: seconds,
      elapsedMs: elapsed,
      startedAtMs: started,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SetTimer &&
      other.itemId == itemId &&
      other.setIndex == setIndex &&
      other.targetSeconds == targetSeconds &&
      other.elapsedMs == elapsedMs &&
      other.startedAtMs == startedAtMs;
  @override
  int get hashCode =>
      Object.hash(itemId, setIndex, targetSeconds, elapsedMs, startedAtMs);
}

String formatSetDuration(int seconds) {
  final minutes = seconds ~/ 60;
  final rest = seconds % 60;
  if (minutes == 0) return '$rest 秒';
  if (rest == 0) return '$minutes 分钟';
  return '$minutes 分 $rest 秒';
}

/// Shared by the plan stepper and live timer. The picker supports exact seconds.
int steppedSetDuration(int seconds, int direction) {
  final step = seconds < 60 || (seconds == 60 && direction < 0) ? 15 : 60;
  return (seconds + step * direction).clamp(
    SetTimer.minTargetSeconds,
    SetTimer.maxTargetSeconds,
  );
}
