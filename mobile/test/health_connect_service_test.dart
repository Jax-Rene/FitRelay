import 'package:flutter_test/flutter_test.dart';
import 'package:suilian_ai/services/health_connect_service.dart';

void main() {
  test('HealthSnapshot round-trips JSON and builds API context', () {
    const snapshot = HealthSnapshot(
      sleep: HealthSleepSummary(
        totalMinutes: 330,
        deepMinutes: 65,
        remMinutes: 80,
        lightMinutes: 185,
        awakeMinutes: 15,
        startTimeMs: 1000,
        endTimeMs: 2000,
      ),
      latestWorkout: HealthWorkoutSummary(
        title: '跑步',
        durationMinutes: 35,
        hoursAgo: 12,
        exerciseType: 56,
        endTimeMs: 3000,
      ),
      workoutsLast7DaysCount: 3,
      workoutsLast7DaysMinutes: 120,
      stepsToday: 8420,
      activeCaloriesToday: 390,
      restingHeartRateBpm: 58,
      updatedAtMs: 4000,
    );

    final decoded = HealthSnapshot.fromJson(snapshot.toJson());
    expect(decoded.sleep?.formattedDuration, '5 小时 30 分');
    expect(decoded.latestWorkout?.relativeTimeLabel, '12 小时前');
    expect(decoded.stepsToday, 8420);
    expect(decoded.activeCaloriesToday, 390);
    expect(decoded.restingHeartRateBpm, 58);

    final context = decoded.toApiContext();
    expect(context['sleep_minutes'], 330);
    expect(context['deep_sleep_minutes'], 65);
    expect(context['rem_sleep_minutes'], 80);
    expect(context['workouts_last_7_days_count'], 3);
    expect(context['workouts_last_7_days_minutes'], 120);
    expect(context['steps_today'], 8420);
    expect(context['active_calories_today'], 390);
    expect(context['resting_heart_rate_bpm'], 58);
    expect((context['latest_workout'] as Map)['title'], '跑步');
  });

  test('recoveryHint adapts to short sleep and recent workout', () {
    const shortSleep = HealthSnapshot(
      sleep: HealthSleepSummary(totalMinutes: 310),
      updatedAtMs: 1,
    );
    expect(shortSleep.recoveryHint, contains('不足 6 小时'));

    const recentWorkout = HealthSnapshot(
      sleep: HealthSleepSummary(totalMinutes: 450),
      latestWorkout: HealthWorkoutSummary(
        title: '力量训练',
        durationMinutes: 50,
        hoursAgo: 6,
      ),
      updatedAtMs: 2,
    );
    expect(recentWorkout.recoveryHint, contains('力量训练'));

    const wellRested = HealthSnapshot(
      sleep: HealthSleepSummary(totalMinutes: 460),
      updatedAtMs: 3,
    );
    expect(wellRested.recoveryHint, contains('恢复不错'));
  });
}
