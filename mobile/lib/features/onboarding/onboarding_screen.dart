import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../models/user_profile.dart';
import '../../services/api_client.dart';
import '../../services/local_store.dart';
import '../../services/voice_input_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/adaptive_layout.dart';
import '../../widgets/brand_mark.dart';
import '../../widgets/editorial_widgets.dart';
import '../../widgets/motion_widgets.dart';
import '../../widgets/training_time_zone_picker.dart';
import '../../widgets/voice_record_sheet.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({
    super.key,
    required this.onCompleted,
    this.referenceDate,
    this.voiceInputService,
    this.apiClient,
    this.store,
  });

  final VoidCallback onCompleted;
  final DateTime? referenceDate;
  final VoiceInputService? voiceInputService;
  final ApiClient? apiClient;
  final FitRelayStore? store;

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  static const _totalPages = 8;
  final _controller = PageController();
  final _noteController = TextEditingController();
  final _profile = UserProfile();
  late final FitRelayStore _store = widget.store ?? FitRelayStore();
  late final ApiClient _apiClient =
      widget.apiClient ?? ApiClient(store: _store);
  late final VoiceInputService _voiceInputService =
      widget.voiceInputService ?? const MethodChannelVoiceInputService();
  int _page = 0;

  Future<void> _recordNoteByVoice() async {
    final transcript = await showVoiceRecordSheet(
      context,
      apiClient: _apiClient,
      voiceService: _voiceInputService,
      prompt: '说说你的训练目标、器械偏好或想避开的动作',
    );
    if (!mounted || transcript == null || transcript.trim().isEmpty) return;
    setState(() {
      final existing = _noteController.text.trim();
      _noteController.text = existing.isEmpty
          ? transcript.trim()
          : '$existing ${transcript.trim()}';
    });
  }

  void _next() {
    if (_page == _totalPages - 1) {
      _complete();
      return;
    }
    _controller.nextPage(
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
    );
  }

  void _selectAndAdvance(VoidCallback update) {
    AppHaptics.selection();
    setState(update);
    final delay = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 220);
    Future<void>.delayed(delay, () {
      if (mounted) _next();
    });
  }

  void _back() {
    if (_page == 0) return;
    _controller.previousPage(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _complete() async {
    _profile.spokenIntroduction = _noteController.text.trim().isEmpty
        ? null
        : _noteController.text.trim();
    await _store.saveProfile(_profile);
    await _store.seedInitialMemoriesFromProfile(_profile);
    if (mounted) widget.onCompleted();
  }

  @override
  void dispose() {
    _controller.dispose();
    _noteController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: TrainingFormArea(
        maxHeight: MediaQuery.sizeOf(context).width >= 600
            ? 820
            : double.infinity,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 22),
          child: Column(
            children: [
              if (_page > 0)
                _SegmentedStepBar(currentIndex: _page - 1, totalSteps: 7),
              if (_page > 0) const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    if (_page > 0)
                      TextButton.icon(
                        onPressed: _back,
                        icon: const Icon(Icons.chevron_left_rounded, size: 22),
                        label: const Text('返回'),
                        style: TextButton.styleFrom(
                          foregroundColor: context.colors.muted,
                          padding: const EdgeInsets.only(right: 8),
                          minimumSize: const Size(48, 44),
                        ),
                      )
                    else
                      Text(
                        'Fitrelay',
                        style: TextStyle(
                          color: context.colors.muted,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    if (_page > 0)
                      Flexible(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 200),
                          child: Text(
                            '$_page / 7 · ${const ['性别', '生日', '身高', '体重', '训练经验', '身体限制', '可选'][_page - 1]}',
                            key: ValueKey('step_$_page'),
                            textAlign: TextAlign.end,
                            style: TextStyle(
                              color: context.colors.muted,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              fontFeatures: AppTextStyles.tabular,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: PageView(
                  controller: _controller,
                  physics: const NeverScrollableScrollPhysics(),
                  onPageChanged: (value) => setState(() => _page = value),
                  children: [
                    _WelcomePage(onNext: _next, store: _store),
                    _QuestionPage(
                      title: '你的性别是？',
                      description: '用于估算基础消耗和推荐强度，不影响你选择任何训练内容。',
                      onNext: _next,
                      child: _GenderSelector(
                        selected: _profile.sex,
                        onChanged: (value) =>
                            _selectAndAdvance(() => _profile.sex = value),
                      ),
                    ),
                    _QuestionPage(
                      title: '你的生日是？',
                      description: '年龄会影响训练恢复和强度建议。生日仅用于个性化计算。',
                      onNext: _next,
                      child: _BirthdayPicker(
                        profile: _profile,
                        referenceDate: widget.referenceDate ?? DateTime.now(),
                        onChanged: () => setState(() {}),
                      ),
                    ),
                    _QuestionPage(
                      title: '你的身高是？',
                      description: '和体重一起用于估算动作起点，之后可以随时修改。',
                      onNext: _next,
                      child: _ScaleInstrument(
                        value: _profile.heightCm,
                        unit: 'cm',
                        min: 120,
                        max: 220,
                        onChanged: (value) =>
                            setState(() => _profile.heightCm = value),
                      ),
                    ),
                    _QuestionPage(
                      title: '你的体重是？',
                      description: '用于估算动作负荷与训练消耗，不会公开展示。',
                      onNext: _next,
                      child: _ScaleInstrument(
                        value: _profile.weightKg,
                        unit: 'kg',
                        min: 35,
                        max: 200,
                        onChanged: (value) =>
                            setState(() => _profile.weightKg = value),
                      ),
                    ),
                    _QuestionPage(
                      title: '今天从合适的\n起点开始。',
                      description: '不做测试，也不要求你承诺每周练几次。',
                      onNext: _next,
                      child: _SoftChoiceList(
                        values: const ['刚开始', '练过一阵', '比较熟悉'],
                        descriptions: const {
                          '刚开始': '需要更多动作提示',
                          '练过一阵': '知道常见动作和器械',
                          '比较熟悉': '可以自主判断训练强度',
                        },
                        selected: _profile.experience,
                        onChanged: (value) => _selectAndAdvance(
                          () => _profile.experience = value,
                        ),
                      ),
                    ),
                    _QuestionPage(
                      title: '有需要避开的\n部位吗？',
                      description: '选择一个需要留意的部位，之后可以在档案里修改。',
                      onNext: _next,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _SoftChoiceList(
                            values: UserProfile.limitationOptions,
                            descriptions: UserProfile.limitationDescriptions,
                            selected: _profile.limitation,
                            onChanged: (value) => _selectAndAdvance(
                              () => _profile.limitation = value,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            UserProfile.limitationScopeNotice,
                            key: const ValueKey('onboarding_limitation_notice'),
                            style: TextStyle(
                              color: context.colors.muted,
                              fontSize: 12,
                              height: 1.5,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '身体不适或处于康复期时，请先咨询医生或康复师。',
                            style: TextStyle(
                              color: context.colors.muted,
                              fontSize: 12,
                              height: 1.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    _OptionalNotePage(
                      controller: _noteController,
                      onVoice: _recordNoteByVoice,
                      onDone: _next,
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
}

class _SegmentedStepBar extends StatelessWidget {
  const _SegmentedStepBar({
    required this.currentIndex,
    required this.totalSteps,
  });

  final int currentIndex;
  final int totalSteps;

  @override
  Widget build(BuildContext context) => Row(
    children: List.generate(totalSteps, (index) {
      final isDone = index < currentIndex;
      final isCurrent = index == currentIndex;
      return Expanded(
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
          height: 5,
          margin: EdgeInsets.only(right: index == totalSteps - 1 ? 0 : 5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: isCurrent
                ? context.colors.accent
                : isDone
                ? context.colors.text
                : context.colors.backgroundRaised,
          ),
        ),
      );
    }),
  );
}

class _WelcomePage extends StatelessWidget {
  const _WelcomePage({required this.onNext, required this.store});
  final FitRelayStore store;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    const BrandMark(size: 62, animateEntrance: true),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 20),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: context.colors.accentSoft,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '欢迎来到 Fitrelay',
                            style: TextStyle(
                              color: context.colors.accent,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          '不用坚持打卡，\n每次来都能练。',
                          style: TextStyle(
                            color: context.colors.text,
                            fontSize: 32,
                            height: 1.18,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.8,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          '填一点基础情况。以后到了健身房，只要说出今天的时间和状态，就能直接开练。',
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                        const SizedBox(height: 20),
                        Container(
                          decoration: BoxDecoration(
                            border: Border.symmetric(
                              horizontal: BorderSide(
                                color: context.colors.line,
                              ),
                            ),
                          ),
                          child: Column(
                            children: [
                              _WelcomeFeatureRow(
                                icon: Icons.bolt_rounded,
                                iconColor: context.colors.accent,
                                iconBg: Colors.transparent,
                                title: '20 秒生成今日计划',
                                subtitle: '结合时间、状态和恢复情况',
                              ),
                              Divider(height: 1, color: context.colors.line),
                              _WelcomeFeatureRow(
                                icon: Icons.mic_rounded,
                                iconColor: context.colors.indigo,
                                iconBg: Colors.transparent,
                                title: '一句话随时调整',
                                subtitle: '器械被占或临时赶时间都能重排',
                              ),
                              Divider(height: 1, color: context.colors.line),
                              _WelcomeFeatureRow(
                                icon: Icons.lock_outline_rounded,
                                iconColor: context.colors.sage,
                                iconBg: Colors.transparent,
                                title: '每一组训练完整记录',
                                subtitle: '隐私安心，随时查看复盘',
                              ),
                            ],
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
        TrainingTimeZoneSetting(store: store),
        const SizedBox(height: 8),
        TactilePress(
          haptic: true,
          child: FilledButton(
            onPressed: onNext,
            style: FilledButton.styleFrom(
              backgroundColor: context.colors.accent,
              foregroundColor: AppColors.obsidian,
              disabledBackgroundColor: context.colors.accent.withValues(
                alpha: 0.85,
              ),
              disabledForegroundColor: AppColors.obsidian,
            ),
            child: const Text('开始设置  →'),
          ),
        ),
      ],
    ),
  );
}

class _WelcomeFeatureRow extends StatelessWidget {
  const _WelcomeFeatureRow({
    required this.icon,
    required this.iconColor,
    required this.iconBg,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final Color iconColor;
  final Color iconBg;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 14),
    child: Row(
      children: [
        Icon(icon, size: 20, color: iconColor),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: context.colors.text,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                subtitle,
                style: TextStyle(color: context.colors.muted, fontSize: 12),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _QuestionPage extends StatelessWidget {
  const _QuestionPage({
    required this.title,
    required this.description,
    required this.child,
    required this.onNext,
  });
  final String title;
  final String description;
  final Widget child;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Scroll vertically on narrow screens or large text scales while keeping CTA pinned.
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: context.colors.text,
                    fontSize: 30,
                    height: 1.2,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.8,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  description,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 30),
                child,
              ],
            ),
          ),
        ),
        TactilePress(
          haptic: true,
          child: FilledButton(
            onPressed: onNext,
            style: FilledButton.styleFrom(
              backgroundColor: context.colors.accent,
              foregroundColor: AppColors.obsidian,
              disabledBackgroundColor: context.colors.accent.withValues(
                alpha: 0.85,
              ),
              disabledForegroundColor: AppColors.obsidian,
            ),
            child: const Text('继续  →'),
          ),
        ),
      ],
    ),
  );
}

class _GenderSelector extends StatelessWidget {
  const _GenderSelector({required this.selected, required this.onChanged});

  final String selected;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: _GenderTile(
          label: '男',
          icon: Icons.male_rounded,
          selected: selected == '男',
          onTap: () => onChanged('男'),
        ),
      ),
      const SizedBox(width: 14),
      Expanded(
        child: _GenderTile(
          label: '女',
          icon: Icons.female_rounded,
          selected: selected == '女',
          onTap: () => onChanged('女'),
        ),
      ),
    ],
  );
}

class _GenderTile extends StatelessWidget {
  const _GenderTile({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => TactilePress(
    haptic: true,
    pressedScale: 0.96,
    child: SoftCard(
      color: selected ? context.colors.accentSoft : context.colors.panel,
      borderColor: selected ? context.colors.accent : context.colors.line,
      borderRadius: 8,
      padding: const EdgeInsets.all(18),
      onTap: onTap,
      child: SizedBox(
        height: 120,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Icon(
                  icon,
                  size: 28,
                  color: selected
                      ? context.colors.accent
                      : context.colors.muted,
                ),
                if (selected)
                  Icon(
                    Icons.check_circle_rounded,
                    color: context.colors.accent,
                    size: 20,
                  ),
              ],
            ),
            const Spacer(),
            Text(
              label,
              style: TextStyle(
                color: selected ? context.colors.accent : context.colors.text,
                fontSize: 30,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.5,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _SoftChoiceList extends StatelessWidget {
  const _SoftChoiceList({
    required this.values,
    required this.selected,
    required this.onChanged,
    this.descriptions = const {},
  });

  final List<String> values;
  final String selected;
  final ValueChanged<String> onChanged;
  final Map<String, String> descriptions;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      for (var i = 0; i < values.length; i++) ...[
        if (i > 0) const SizedBox(height: 10),
        _SoftChoiceCard(
          value: values[i],
          description: descriptions[values[i]],
          selected: values[i] == selected,
          onTap: () => onChanged(values[i]),
        ),
      ],
    ],
  );
}

class _SoftChoiceCard extends StatelessWidget {
  const _SoftChoiceCard({
    required this.value,
    required this.selected,
    required this.onTap,
    this.description,
  });

  final String value;
  final String? description;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SoftCard(
    color: selected ? context.colors.accentSoft : context.colors.panel,
    borderColor: selected ? context.colors.accent : context.colors.line,
    borderRadius: 8,
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    onTap: onTap,
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                value,
                style: TextStyle(
                  color: selected ? context.colors.accent : context.colors.text,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
              if (description != null) ...[
                const SizedBox(height: 2),
                Text(
                  description!,
                  style: TextStyle(color: context.colors.muted, fontSize: 12),
                ),
              ],
            ],
          ),
        ),
        Icon(
          selected
              ? Icons.check_circle_rounded
              : Icons.radio_button_unchecked_rounded,
          color: selected ? context.colors.accent : context.colors.lineStrong,
          size: 22,
        ),
      ],
    ),
  );
}

class _ScaleInstrument extends StatelessWidget {
  const _ScaleInstrument({
    required this.value,
    required this.unit,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  final int value;
  final String unit;
  final int min;
  final int max;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(vertical: 28),
    decoration: BoxDecoration(
      border: Border.symmetric(
        horizontal: BorderSide(color: context.colors.line),
      ),
    ),
    child: Column(
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              AnimatedValueText(
                '$value',
                slideOffset: 4.0,
                duration: const Duration(milliseconds: 140),
                style: TextStyle(
                  fontSize: 58,
                  height: 1.0,
                  fontWeight: FontWeight.w800,
                  color: context.colors.text,
                  letterSpacing: -1.8,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                unit,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: context.colors.muted,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 22),
        TactileScaleRuler(
          value: value,
          min: min,
          max: max,
          onChanged: onChanged,
        ),
        const SizedBox(height: 24),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _StepButton(
              icon: Icons.remove_rounded,
              tooltip: '减少',
              onTap: () => onChanged((value - 1).clamp(min, max)),
            ),
            const SizedBox(width: 20),
            Flexible(
              child: Text(
                '左右拖动标尺微调',
                textAlign: TextAlign.center,
                style: TextStyle(color: context.colors.muted, fontSize: 12),
              ),
            ),
            const SizedBox(width: 20),
            _StepButton(
              icon: Icons.add_rounded,
              tooltip: '增加',
              onTap: () => onChanged((value + 1).clamp(min, max)),
            ),
          ],
        ),
      ],
    ),
  );
}

class _StepButton extends StatelessWidget {
  const _StepButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onTap,
    icon: Icon(icon, size: 22),
    style: IconButton.styleFrom(
      backgroundColor: context.colors.panelSoft,
      foregroundColor: context.colors.text,
      minimumSize: const Size(48, 48),
      shape: const CircleBorder(),
    ),
  );
}

class _BirthdayPicker extends StatelessWidget {
  const _BirthdayPicker({
    required this.profile,
    required this.referenceDate,
    required this.onChanged,
  });
  final UserProfile profile;
  final DateTime referenceDate;
  final VoidCallback onChanged;

  static final List<int> _years = List.generate(73, (index) => 2008 - index);
  static final List<int> _months = List.generate(12, (index) => index + 1);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final birthday = profile.birthday;
    final daysInMonth = DateUtils.getDaysInMonth(birthday.year, birthday.month);
    final days = List.generate(daysInMonth, (index) => index + 1);
    final yearIndex = _years.indexOf(birthday.year).clamp(0, _years.length - 1);
    final monthIndex = (birthday.month - 1).clamp(0, 11);
    final dayIndex = (birthday.day - 1).clamp(0, daysInMonth - 1);

    return Column(
      children: [
        Container(
          height: 196,
          decoration: BoxDecoration(
            color: c.panel,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: c.line),
          ),
          child: Row(
            children: [
              Expanded(
                flex: 13,
                child: _WheelColumn(
                  key: const ValueKey('wheel_year'),
                  values: _years,
                  suffix: '年',
                  initialIndex: yearIndex,
                  onSelected: (idx) {
                    AppHaptics.selection();
                    _updateDate(_years[idx], birthday.month, birthday.day);
                  },
                ),
              ),
              Expanded(
                flex: 9,
                child: _WheelColumn(
                  key: const ValueKey('wheel_month'),
                  values: _months,
                  suffix: '月',
                  initialIndex: monthIndex,
                  onSelected: (idx) {
                    AppHaptics.selection();
                    _updateDate(birthday.year, _months[idx], birthday.day);
                  },
                ),
              ),
              Expanded(
                flex: 9,
                child: _WheelColumn(
                  key: ValueKey('wheel_day_$daysInMonth'),
                  values: days,
                  suffix: '日',
                  initialIndex: dayIndex,
                  onSelected: (idx) {
                    AppHaptics.selection();
                    _updateDate(birthday.year, birthday.month, days[idx]);
                  },
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 14),
          decoration: BoxDecoration(
            border: Border.symmetric(horizontal: BorderSide(color: c.line)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text('当前年龄', style: TextStyle(color: c.muted, fontSize: 14)),
              Text(
                '${profile.ageAt(referenceDate)} 岁',
                style: TextStyle(
                  color: c.text,
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.4,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _updateDate(int year, int month, int day) {
    final safeDay = day.clamp(1, DateUtils.getDaysInMonth(year, month));
    profile.birthday = DateTime(year, month, safeDay);
    onChanged();
  }
}

class _WheelColumn extends StatefulWidget {
  const _WheelColumn({
    super.key,
    required this.values,
    required this.suffix,
    required this.initialIndex,
    required this.onSelected,
  });

  final List<int> values;
  final String suffix;
  final int initialIndex;
  final ValueChanged<int> onSelected;

  @override
  State<_WheelColumn> createState() => _WheelColumnState();
}

class _WheelColumnState extends State<_WheelColumn> {
  late final FixedExtentScrollController _controller =
      FixedExtentScrollController(initialItem: widget.initialIndex);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return CupertinoPicker.builder(
      scrollController: _controller,
      itemExtent: 42,
      magnification: 1.08,
      useMagnifier: true,
      selectionOverlay: Container(
        decoration: BoxDecoration(
          border: Border.symmetric(
            horizontal: BorderSide(color: c.accent.withValues(alpha: 0.35)),
          ),
        ),
      ),
      onSelectedItemChanged: widget.onSelected,
      childCount: widget.values.length,
      itemBuilder: (context, index) => Center(
        child: Text(
          '${widget.values[index]}${widget.suffix}',
          style: TextStyle(
            color: c.text,
            fontSize: 17,
            fontWeight: FontWeight.w700,
            fontFeatures: AppTextStyles.tabular,
          ),
        ),
      ),
    );
  }
}

class _OptionalNotePage extends StatelessWidget {
  const _OptionalNotePage({
    required this.controller,
    required this.onVoice,
    required this.onDone,
  });

  final TextEditingController controller;
  final VoidCallback onVoice;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '还有什么想\n补充的吗？',
                  style: TextStyle(
                    color: context.colors.text,
                    fontSize: 30,
                    height: 1.2,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.8,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  '可以写下训练目标、喜欢或不喜欢的动作。这一步完全可选。',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 24),
                TextField(
                  controller: controller,
                  minLines: 4,
                  maxLines: 6,
                  textInputAction: TextInputAction.done,
                  decoration: const InputDecoration(
                    hintText: '例如：想增肌，偏好器械，不喜欢跑步',
                  ),
                ),
                const SizedBox(height: 14),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: onVoice,
                    icon: Icon(
                      Icons.mic_rounded,
                      color: context.colors.accent,
                      size: 18,
                    ),
                    label: const Text('语音补充偏好'),
                  ),
                ),
              ],
            ),
          ),
        ),
        TactilePress(
          haptic: true,
          child: FilledButton(
            onPressed: onDone,
            style: FilledButton.styleFrom(
              backgroundColor: context.colors.accent,
              foregroundColor: AppColors.obsidian,
              disabledBackgroundColor: context.colors.accent.withValues(
                alpha: 0.85,
              ),
              disabledForegroundColor: AppColors.obsidian,
            ),
            child: const Text('保存并进入  →'),
          ),
        ),
      ],
    ),
  );
}
