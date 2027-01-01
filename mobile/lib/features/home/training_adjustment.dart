import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/account_preferences.dart';
import '../../services/checkin_parser.dart';
import '../../theme/app_theme.dart';
import '../../widgets/coach_companion.dart';
import 'today_plan.dart';

typedef Adjustment = ({TodayDraft draft, bool generate});

class TrainingAdjustment extends StatefulWidget {
  const TrainingAdjustment({
    super.key,
    required this.initial,
    required this.preview,
    this.transcript,
  });
  final TodayDraft initial;
  final TodayPreview Function(TodayDraft draft) preview;
  final String? transcript;

  @override
  State<TrainingAdjustment> createState() => _TrainingAdjustmentState();
}

class _TrainingAdjustmentState extends State<TrainingAdjustment> {
  late TodayOptions _options = widget.transcript == null
      ? widget.initial.options
      : TodayOptions(
          minutes: widget.initial.options.minutes,
          energy: widget.initial.options.energy,
          avoid: widget.initial.options.avoid,
          text: widget.transcript!,
        );
  late final _controller = TextEditingController(text: _options.text);
  final _focus = FocusNode();
  late bool _expanded = _options.text.isNotEmpty;
  String? _notice;
  String? _noticeCode;
  final _epoch = AccountPreferences.currentEpoch;

  @override
  void initState() {
    super.initState();
    AccountPreferences.epochChanges.addListener(_checkAccount);
  }

  void _checkAccount() {
    if (mounted &&
        _epoch != AccountPreferences.currentEpoch &&
        ModalRoute.isCurrentOf(context) == true) {
      Navigator.pop(context);
    }
  }

  @override
  void dispose() {
    AccountPreferences.epochChanges.removeListener(_checkAccount);
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _edit(TodayOptions next) {
    setState(() {
      _options = next;
      if (_noticeCode != null &&
          !CheckInParser.parse(next.text).avoidedFocus.contains(_noticeCode)) {
        _notice = _noticeCode = null;
      }
    });
  }

  void _toggleAvoided(String code, bool fromText) {
    final manual = _options.avoid.contains(code);
    final avoid = {..._options.avoid};
    if (manual) {
      avoid.remove(code);
    } else if (!fromText) {
      avoid.add(code);
    }
    _edit(_options.edit(avoid: avoid));
    if (!fromText) return;
    setState(() {
      _expanded = true;
      _noticeCode = code;
      _notice = manual ? '已关闭手动选项，修改下方文字才能解除限制' : '这项限制来自下方文字，修改后即可取消';
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_expanded || _epoch != AccountPreferences.currentEpoch) {
        return;
      }
      if (_focus.hasFocus) {
        // Android Back can dismiss the IME without moving focus.
        unawaited(
          SystemChannels.textInput.invokeMethod<void>('TextInput.show'),
        );
      } else {
        _focus.requestFocus();
      }
    });
  }

  Future<void> _submit({required bool generate}) async {
    if (_epoch != AccountPreferences.currentEpoch) return;
    final input = _options.checkIn;
    if (input.isHighRisk) {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('今天先休息'),
          content: Text(input.highRiskMessage!),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
      return;
    }
    Navigator.pop<Adjustment>(context, (
      draft: widget.initial.adjust(_options),
      generate: generate,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final preview = widget.preview(widget.initial.adjust(_options));
    final input = preview.checkIn;
    final plan = preview.plan;
    final fromText = CheckInParser.parse(_options.text).avoidedFocus;
    final notice =
        _notice ??
        (fromText.any(_options.avoid.contains)
            ? '这项限制也写在下方，关闭选项后仍需修改文字'
            : null);
    final minutes = input.availableMinutes;
    final energy = input.energyLevel;
    final durations = {25, 40, 60, 75, minutes}.toList()..sort();
    final heading = TextStyle(
      color: c.text,
      fontSize: 15,
      fontWeight: FontWeight.w700,
    );
    Widget chip(
      String label,
      bool selected,
      VoidCallback tap, {
      String? hint,
    }) => Semantics(
      button: true,
      selected: selected,
      hint: hint,
      child: Material(
        color: selected ? c.text : c.backgroundRaised,
        borderRadius: BorderRadius.circular(15),
        child: InkWell(
          borderRadius: BorderRadius.circular(15),
          onTap: () {
            AppHaptics.selection();
            tap();
          },
          child: Container(
            constraints: const BoxConstraints(minWidth: 52, minHeight: 46),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 14,
                    color: selected ? c.onText : c.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 0, 22, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const CoachCompanionAvatar(size: 48),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text('调整训练', style: heading.copyWith(fontSize: 21)),
                  ),
                  IconButton(
                    tooltip: '取消调整',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text('可用时间', style: heading),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final value in durations)
                    chip(
                      value == minutes ? '$value 分钟' : '$value',
                      value == minutes,
                      () => _edit(_options.edit(minutes: value)),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              Text('今天的状态', style: heading),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  chip(
                    '偏累',
                    energy <= 2,
                    () => _edit(_options.edit(energy: 2)),
                  ),
                  chip(
                    '正常',
                    energy == 3,
                    () => _edit(_options.edit(energy: 3)),
                  ),
                  chip(
                    '很好',
                    energy >= 4,
                    () => _edit(_options.edit(energy: 4)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(child: Text('训练偏好', style: heading)),
                  TextButton(
                    onPressed: () {
                      setState(() {
                        _expanded = !_expanded;
                        _notice = _noticeCode = null;
                      });
                    },
                    child: Text(_expanded ? '收起输入' : '文字补充 ›'),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (code, label) in const [
                    ('legs', '不练腿'),
                    ('cardio', '不做有氧'),
                  ])
                    chip(
                      input.avoidedFocus.contains(code) ? '✓ $label' : label,
                      input.avoidedFocus.contains(code),
                      () => _toggleAvoided(code, fromText.contains(code)),
                      hint: fromText.contains(code) ? '来自文字补充，点按编辑原文' : null,
                    ),
                  if (_options.text.isEmpty || _options.text == '今天练背和二头')
                    chip('背部与二头', _options.text.isNotEmpty, () {
                      final text = _options.text.isEmpty ? '今天练背和二头' : '';
                      _controller.text = text;
                      _edit(_options.edit(text: text));
                    }),
                ],
              ),
              if (_expanded) ...[
                const SizedBox(height: 12),
                if (notice != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Semantics(
                      key: const ValueKey('home_avoided_input_notice'),
                      liveRegion: true,
                      child: Text(
                        notice,
                        style: TextStyle(color: c.textSecondary, fontSize: 13),
                      ),
                    ),
                  ),
                TextField(
                  key: const ValueKey('home_checkin_text_input'),
                  controller: _controller,
                  focusNode: _focus,
                  maxLines: 2,
                  textInputAction: TextInputAction.done,
                  onChanged: (text) => _edit(_options.edit(text: text)),
                  onSubmitted: (_) => _submit(generate: true),
                  decoration: const InputDecoration(
                    labelText: '告诉 Kimo',
                    hintText: '例如，今天只有半小时，想练背',
                  ),
                ),
              ],
              const SizedBox(height: 18),
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(17),
                  color: c.panelSoft,
                ),
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      input.isHighRisk ? '今天先暂停训练' : plan?.title ?? '暂时没有合适的动作',
                      style: heading,
                    ),
                    if (plan != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        '$minutes 分钟 · ${plan.exercises.length} 个动作 · ${plan.totalSets} 组',
                        style: TextStyle(color: c.textSecondary, fontSize: 13),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        plan.exercises.map((e) => e.displayName).join('  /  '),
                        style: TextStyle(
                          color: c.textSecondary,
                          fontSize: 12.5,
                          height: 1.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 16),
              FilledButton(
                key: const ValueKey('home_apply_adjustment'),
                onPressed: () => _submit(generate: false),
                child: const Text('应用调整'),
              ),
              TextButton(
                key: const ValueKey('home_generate_plan'),
                onPressed: () => _submit(generate: true),
                child: Text('让 Kimo 重新规划 · $minutes 分钟'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
