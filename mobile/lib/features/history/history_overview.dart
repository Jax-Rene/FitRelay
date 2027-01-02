import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../models/exercise_catalog.dart';
import '../../models/training_time_zone.dart';
import '../../models/workout_record.dart';
import '../../theme/app_theme.dart';
import '../../widgets/editorial_widgets.dart';
import '../../widgets/motion_widgets.dart';

/// Use local calendar dates as keys, independent of 23/25-hour days.
DateTime _day(DateTime d) => DateTime.utc(d.year, d.month, d.day);
DateTime _monday(DateTime d) => _day(d).subtract(Duration(days: d.weekday - 1));
String _date(DateTime d) => '${d.month}/${d.day}';

bool historyUsesColumns(BuildContext context, double contentWidth) =>
    contentWidth >= 640 && MediaQuery.textScalerOf(context).scale(14) <= 17;

class HistoryOverview extends StatelessWidget {
  const HistoryOverview({
    super.key,
    this.zone = const TrainingTimeZone.system(),
    required this.records,
    required this.onOpen,
  });

  final List<WorkoutRecord> records;
  final TrainingTimeZone zone;
  final ValueChanged<WorkoutRecord> onOpen;

  @override
  Widget build(BuildContext context) {
    final now = zone.now();
    final today = _day(now);
    final monday = _monday(today);
    final byWeek = <DateTime, List<WorkoutRecord>>{};
    final lastHit = <String, DateTime>{};
    for (final record in records) {
      final date = zone.at(record.completedAt);
      (byWeek[_monday(date)] ??= []).add(record);
      for (final slug in record.completedSetsByExercise.keys) {
        final muscle = switch (muscleForExercise(slug)) {
          '二头' || '三头' || '前臂' => '手臂',
          final other => other,
        };
        if (!lastHit.containsKey(muscle) || date.isAfter(lastHit[muscle]!)) {
          lastHit[muscle] = date;
        }
      }
    }
    // An unfinished week doesn't break the streak.
    const week = Duration(days: 7);
    var cursor = byWeek.containsKey(monday) ? monday : monday.subtract(week);
    var streak = 0;
    while (byWeek.containsKey(cursor)) {
      streak++;
      cursor = cursor.subtract(week);
    }
    final weeks = List.generate(12, (i) => monday.subtract(week * (11 - i)));
    final currentDays = <DateTime, List<WorkoutRecord>>{};
    for (final record in byWeek[monday] ?? const <WorkoutRecord>[]) {
      (currentDays[_day(zone.at(record.completedAt))] ??= []).add(record);
    }

    final cover = _WeekCover(
      zone: zone,
      today: today,
      days: currentDays,
      streak: streak,
      onOpen: onOpen,
    );
    final recovery = _RecoveryStrip(now: now, lastHit: lastHit);
    final trend = _WeeklyTrend(
      zone: zone,
      weeks: weeks,
      records: byWeek,
      onOpen: onOpen,
    );
    return LayoutBuilder(
      builder: (context, box) {
        final wide = historyUsesColumns(context, box.maxWidth);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (wide) ...[
              Row(
                children: [
                  Expanded(child: cover),
                  const SizedBox(width: 24),
                  Expanded(child: recovery),
                ],
              ),
              const SizedBox(height: 6),
              trend,
            ] else ...[
              cover,
              trend,
              Divider(color: context.colors.line, height: 1),
              const SizedBox(height: 14),
              recovery,
            ],
            const SizedBox(height: 14),
            Divider(color: context.colors.line, height: 1),
            const SizedBox(height: 17),
            EditorialSectionHeader(title: '训练明细', meta: '${records.length} 次'),
          ],
        );
      },
    );
  }
}

class _WeekCover extends StatelessWidget {
  const _WeekCover({
    required this.zone,
    required this.today,
    required this.days,
    required this.streak,
    required this.onOpen,
  });
  final DateTime today;
  final Map<DateTime, List<WorkoutRecord>> days;
  final int streak;
  final TrainingTimeZone zone;
  final ValueChanged<WorkoutRecord> onOpen;

  @override
  Widget build(BuildContext context) {
    final monday = _monday(today);
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          color: Colors.black,
          image: DecorationImage(
            image: AssetImage('assets/today/panorama.webp'),
            fit: BoxFit.cover,
            alignment: Alignment(.27, -.2),
          ),
        ),
        child: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x10000000), Color(0x23000000), Color(0xF8101010)],
              stops: [0, .36, .78],
            ),
          ),
          child: Material(
            color: Colors.transparent,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 15, 10, 11),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 9),
                    child: Semantics(
                      excludeSemantics: true,
                      label: '连续训练 $streak 周，本周训练 ${days.length} 天',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            '连续训练',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              shadows: [
                                Shadow(blurRadius: 8, color: Colors.black),
                              ],
                            ),
                          ),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.baseline,
                              textBaseline: TextBaseline.alphabetic,
                              children: [
                                Text(
                                  '$streak',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 62,
                                    height: 1.06,
                                    letterSpacing: -2,
                                    fontStyle: FontStyle.italic,
                                    fontWeight: FontWeight.w900,
                                    shadows: [
                                      Shadow(
                                        blurRadius: 16,
                                        color: Colors.black,
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                const Text(
                                  '周',
                                  style: TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(width: 16),
                                Text(
                                  '本周 ${days.length} 天',
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                    shadows: [
                                      Shadow(
                                        blurRadius: 8,
                                        color: Colors.black,
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      for (var i = 0; i < 7; i++)
                        Expanded(
                          child: _dayLabel(
                            context,
                            monday.add(Duration(days: i)),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openDay(
    BuildContext context,
    List<WorkoutRecord> sessions,
  ) async {
    if (sessions.length == 1) return onOpen(sessions.first);
    final record = await showModalBottomSheet<WorkoutRecord>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        top: false,
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: sessions.length,
          itemBuilder: (context, index) {
            final item = sessions[index];
            return ListTile(
              leading: Text(
                TimeOfDay.fromDateTime(
                  zone.at(item.completedAt),
                ).format(context),
              ),
              title: Text(item.planTitle ?? '训练记录'),
              trailing: const Icon(Icons.arrow_outward_rounded, size: 18),
              onTap: () => Navigator.pop(context, item),
            );
          },
        ),
      ),
    );
    if (record != null && context.mounted) onOpen(record);
  }

  Widget _dayLabel(BuildContext context, DateTime day) {
    final sessions = days[day] ?? const <WorkoutRecord>[];
    final trained = sessions.isNotEmpty;
    final current = day == today;
    final weekday = '一二三四五六日'[day.weekday - 1];
    const orange = Color(0xFFFF642F);
    return Semantics(
      label:
          '${day.month} 月 ${day.day} 日，周$weekday${current ? '，今天' : ''}，${sessions.length} 次训练',
      button: trained,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: trained ? () => _openDay(context, sessions) : null,
        child: ExcludeSemantics(
          child: Column(
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  MediaQuery.textScalerOf(context).scale(11) > 15
                      ? weekday
                      : '周$weekday',
                  style: TextStyle(
                    color: current ? orange : Colors.white70,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: 2),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '${day.day}',
                  style: TextStyle(
                    color: current
                        ? orange
                        : trained
                        ? Colors.white
                        : Colors.white60,
                    fontWeight: trained || current
                        ? FontWeight.w900
                        : FontWeight.w500,
                    fontSize: 16,
                    fontFeatures: AppTextStyles.tabular,
                  ),
                ),
              ),
              const SizedBox(height: 5),
              Container(
                width: 20,
                height: 3,
                color: trained ? orange : Colors.transparent,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WeeklyTrend extends StatefulWidget {
  const _WeeklyTrend({
    required this.zone,
    required this.weeks,
    required this.records,
    required this.onOpen,
  });
  final List<DateTime> weeks;
  final Map<DateTime, List<WorkoutRecord>> records;
  final TrainingTimeZone zone;
  final ValueChanged<WorkoutRecord> onOpen;

  @override
  State<_WeeklyTrend> createState() => _WeeklyTrendState();
}

class _WeeklyTrendState extends State<_WeeklyTrend> {
  int? _selected;

  void _select(int? index) {
    AppHaptics.selection();
    setState(() => _selected = index);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final counts = [
      for (final monday in widget.weeks) widget.records[monday]?.length ?? 0,
    ];
    final total = counts.fold(0, (a, b) => a + b);
    final maxCount = math.max(1, counts.reduce(math.max));
    final selected = _selected;
    final expanded = selected != null;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : AppMotion.short;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          expanded: expanded,
          button: true,
          child: InkWell(
            onTap: () => _select(expanded ? null : counts.length - 1),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '近 12 周',
                      style: TextStyle(
                        fontSize: 14,
                        color: c.text,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    '$total 次训练',
                    style: TextStyle(
                      color: c.textSecondary,
                      fontSize: 13,
                      fontFeatures: AppTextStyles.tabular,
                    ),
                  ),
                  const SizedBox(width: 4),
                  AnimatedRotation(
                    turns: expanded ? .5 : 0,
                    duration: duration,
                    child: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      color: c.textSecondary,
                      size: 20,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        SmoothReveal(
          duration: AppMotion.short,
          child: selected == null
              ? const SizedBox(width: double.infinity)
              : Column(
                  children: [
                    Row(
                      children: [
                        for (var i = 0; i < counts.length; i++)
                          Expanded(
                            child: Semantics(
                              button: true,
                              selected: selected == i,
                              label:
                                  '${_date(widget.weeks[i])} 当周，${counts[i]} 次训练',
                              child: InkWell(
                                onTap: () => _select(i),
                                child: ExcludeSemantics(
                                  child: Column(
                                    children: [
                                      FittedBox(
                                        child: Text(
                                          '${counts[i]}',
                                          style: TextStyle(
                                            color: selected == i
                                                ? c.text
                                                : c.textSecondary,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            fontFeatures: AppTextStyles.tabular,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      SizedBox(
                                        height: 64,
                                        child: Align(
                                          alignment: Alignment.bottomCenter,
                                          child: AnimatedContainer(
                                            duration: duration,
                                            width: 12,
                                            height: math.max(
                                              2.0,
                                              64 * counts[i] / maxCount,
                                            ),
                                            color: selected == i
                                                ? c.accent
                                                : counts[i] == 0
                                                ? c.lineStrong
                                                : c.textSecondary,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    Row(
                      children: [
                        IconButton(
                          tooltip: '上一周',
                          onPressed: selected > 0
                              ? () => _select(selected - 1)
                              : null,
                          icon: const Icon(Icons.chevron_left_rounded),
                        ),
                        Expanded(
                          child: Text(
                            '${_date(widget.weeks[selected])} – ${_date(widget.weeks[selected].add(const Duration(days: 6)))}  ·  ${counts[selected]} 次',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13,
                              color: c.text,
                              fontWeight: FontWeight.w600,
                              fontFeatures: AppTextStyles.tabular,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '下一周',
                          onPressed: selected < counts.length - 1
                              ? () => _select(selected + 1)
                              : null,
                          icon: const Icon(Icons.chevron_right_rounded),
                        ),
                      ],
                    ),
                    for (final record
                        in widget.records[widget.weeks[selected]] ??
                            const <WorkoutRecord>[])
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Text(
                          _date(widget.zone.at(record.completedAt)),
                          style: TextStyle(
                            color: c.textSecondary,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                        ),
                        title: Text(
                          record.planTitle ?? '训练记录',
                          style: TextStyle(
                            color: c.text,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        trailing: const Icon(
                          Icons.arrow_outward_rounded,
                          size: 17,
                        ),
                        onTap: () => widget.onOpen(record),
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

class _RecoveryStrip extends StatefulWidget {
  const _RecoveryStrip({required this.now, required this.lastHit});
  final DateTime now;
  final Map<String, DateTime> lastHit;

  @override
  State<_RecoveryStrip> createState() => _RecoveryStripState();
}

class _RecoveryStripState extends State<_RecoveryStrip> {
  static const muscles = [
    (name: '胸部', label: '胸', hours: 48),
    (name: '肩部', label: '肩', hours: 48),
    (name: '背部', label: '背', hours: 48),
    (name: '腿部', label: '腿', hours: 72),
    (name: '手臂', label: '臂', hours: 36),
    (name: '核心', label: '核心', hours: 24),
  ];
  int _selected = 0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final percentages = [
      for (final muscle in muscles)
        if (widget.lastHit[muscle.name] case final date?)
          (widget.now.difference(date).inHours / muscle.hours * 100)
              .round()
              .clamp(20, 100)
        else
          100,
    ];
    final current = muscles[_selected];
    final last = widget.lastHit[current.name];
    final elapsed = last == null ? null : widget.now.difference(last);
    final lastLabel = elapsed == null
        ? '暂无训练记录'
        : elapsed.inHours < 1
        ? '刚刚训练'
        : elapsed.inHours < 48
        ? '${elapsed.inHours} 小时前训练'
        : '${elapsed.inDays} 天前训练';
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : AppMotion.short;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const EditorialSectionHeader(title: '肌群恢复', meta: '按训练间隔估算'),
        const SizedBox(height: 6),
        LayoutBuilder(
          builder: (context, box) {
            final columns =
                box.maxWidth >= 6 * MediaQuery.textScalerOf(context).scale(46)
                ? 6
                : 3;
            return Wrap(
              children: [
                for (int i = 0; i < muscles.length; i++)
                  SizedBox(
                    width: box.maxWidth / columns,
                    child: Semantics(
                      button: true,
                      selected: _selected == i,
                      label: '${muscles[i].name}，预计恢复 ${percentages[i]}%',
                      child: InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () {
                          AppHaptics.selection();
                          setState(() => _selected = i);
                        },
                        child: ExcludeSemantics(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 7,
                            ),
                            child: Column(
                              children: [
                                Text(
                                  muscles[i].label,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: _selected == i
                                        ? c.text
                                        : c.textSecondary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    '${percentages[i]}%',
                                    style: TextStyle(
                                      color: c.text,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w800,
                                      fontFeatures: AppTextStyles.tabular,
                                      letterSpacing: -.4,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 7),
                                TweenAnimationBuilder<double>(
                                  duration: duration,
                                  curve: AppMotion.standard,
                                  tween: Tween(
                                    begin: 0,
                                    end: percentages[i] / 100,
                                  ),
                                  builder: (context, value, _) =>
                                      LinearProgressIndicator(
                                        value: value,
                                        minHeight: 4,
                                        borderRadius: BorderRadius.circular(3),
                                        color: _selected == i
                                            ? c.accent
                                            : c.textSecondary,
                                        backgroundColor: c.line,
                                      ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 5),
        Text(
          '${current.name}  /  $lastLabel',
          style: TextStyle(
            color: c.textSecondary,
            fontSize: 12,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}
