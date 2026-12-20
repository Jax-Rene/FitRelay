import 'package:flutter/material.dart';

import '../../models/user_profile.dart';
import '../../services/api_client.dart';
import '../../services/local_store.dart';
import '../../services/voice_input_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/brand_mark.dart';
import '../../widgets/editorial_widgets.dart';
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
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 22),
          child: Column(
            children: [
              _SegmentedStepBar(currentIndex: _page, totalSteps: _totalPages),
              const SizedBox(height: 10),
              SizedBox(
                height: 38,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    if (_page > 0)
                      Text(
                        '$_page / 7 · ${const ['性别', '生日', '身高', '体重', '训练经验', '身体限制', '可选'][_page - 1]}',
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          fontFeatures: AppTextStyles.tabular,
                        ),
                      )
                    else
                      const Text(
                        'FITRELAY',
                        style: TextStyle(
                          color: AppColors.muted,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 1.8,
                        ),
                      ),
                    if (_page > 0)
                      TextButton.icon(
                        onPressed: _back,
                        icon: const Icon(Icons.chevron_left, size: 16),
                        label: const Text('返回'),
                        style: TextButton.styleFrom(
                          foregroundColor: AppColors.muted,
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(44, 36),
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
                    _WelcomePage(onNext: _next),
                    _QuestionPage(
                      title: '怎么称呼你的\n身体数据？',
                      description: '用于估算基础消耗和推荐强度，不影响你选择任何训练内容。',
                      onNext: _next,
                      child: _GenderSelector(
                        selected: _profile.sex,
                        onChanged: (value) =>
                            setState(() => _profile.sex = value),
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
                      child: _EditorialChoiceList(
                        values: const ['刚开始', '练过一阵', '比较熟悉'],
                        descriptions: const {
                          '刚开始': '需要更多动作提示',
                          '练过一阵': '知道常见动作和器械',
                          '比较熟悉': '可以自主判断训练强度',
                        },
                        selected: _profile.experience,
                        onChanged: (value) =>
                            setState(() => _profile.experience = value),
                      ),
                    ),
                    _QuestionPage(
                      title: '有需要避开的\n部位吗？',
                      description: '我们会优先避开容易引起不适的动作，也可以选择暂无。',
                      onNext: _next,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _EditorialChoiceList(
                            values: const ['暂无', '膝盖', '腰背', '肩颈'],
                            descriptions: const {
                              '暂无': '常规全动作安排',
                              '膝盖': '避开高冲击膝主导动作',
                              '腰背': '减少高负重俯身与脊柱剪切',
                              '肩颈': '控制过头推举角度与幅度',
                            },
                            selected: _profile.limitation,
                            onChanged: (value) =>
                                setState(() => _profile.limitation = value),
                          ),
                          const SizedBox(height: 16),
                          const Text(
                            '身体不适或处于康复期时，请先咨询医生或康复师。',
                            style: TextStyle(
                              color: AppColors.muted,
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
        child: Container(
          height: 3,
          margin: EdgeInsets.only(right: index == totalSteps - 1 ? 0 : 4),
          color: isCurrent
              ? AppColors.accent
              : isDone
              ? AppColors.text
              : AppColors.line,
        ),
      );
    }),
  );
}

class _WelcomePage extends StatelessWidget {
  const _WelcomePage({required this.onNext});
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const BrandMark(size: 54, showTile: false),
        const Spacer(),
        const Row(
          children: [
            CadenceSlashBar(width: 5, height: 12),
            SizedBox(width: 7),
            Text(
              '欢迎来到随练',
              style: TextStyle(
                color: AppColors.accent,
                fontSize: 13,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.4,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        const Text(
          '不用坚持打卡，\n每次来都能练。',
          style: TextStyle(
            color: AppColors.text,
            fontSize: 34,
            height: 1.16,
            fontWeight: FontWeight.w800,
            letterSpacing: -1.1,
          ),
        ),
        const SizedBox(height: 14),
        Text(
          '填一点基础情况。以后到了健身房，只要说出今天的时间和状态，就能直接开练。',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 28),
        Container(
          decoration: const BoxDecoration(
            border: Border.symmetric(
              horizontal: BorderSide(color: AppColors.line),
            ),
          ),
          child: const Column(
            children: [
              _WelcomeRow(index: '01', value: '20 秒', label: '生成今日训练安排'),
              Divider(height: 1, color: AppColors.line),
              _WelcomeRow(index: '02', value: '1 句话', label: '随时调整动作与时长'),
              Divider(height: 1, color: AppColors.line),
              _WelcomeRow(index: '03', value: '每一组', label: '完整保存在本机'),
            ],
          ),
        ),
        const SizedBox(height: 28),
        FilledButton(onPressed: onNext, child: const Text('开始设置  →')),
      ],
    ),
  );
}

class _WelcomeRow extends StatelessWidget {
  const _WelcomeRow({
    required this.index,
    required this.value,
    required this.label,
  });

  final String index;
  final String value;
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 15),
    child: Row(
      children: [
        SizedBox(
          width: 28,
          child: Text(
            index,
            style: const TextStyle(
              color: AppColors.muted,
              fontSize: 11,
              fontWeight: FontWeight.w600,
              fontFeatures: AppTextStyles.tabular,
            ),
          ),
        ),
        SizedBox(
          width: 68,
          child: Text(
            value,
            style: const TextStyle(
              color: AppColors.text,
              fontSize: 15,
              fontWeight: FontWeight.w800,
              fontFeatures: AppTextStyles.tabular,
            ),
          ),
        ),
        Expanded(
          child: Text(
            label,
            style: const TextStyle(color: AppColors.muted, fontSize: 14),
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
    padding: const EdgeInsets.only(top: 24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: AppColors.text,
            fontSize: 32,
            height: 1.16,
            fontWeight: FontWeight.w800,
            letterSpacing: -1.0,
          ),
        ),
        const SizedBox(height: 12),
        Text(description, style: Theme.of(context).textTheme.bodyMedium),
        const SizedBox(height: 36),
        child,
        const Spacer(),
        FilledButton(onPressed: onNext, child: const Text('继续  →')),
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
          code: 'M',
          selected: selected == '男',
          onTap: () => onChanged('男'),
        ),
      ),
      const SizedBox(width: 14),
      Expanded(
        child: _GenderTile(
          label: '女',
          code: 'F',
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
    required this.code,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final String code;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? AppColors.obsidian : AppColors.panel,
    borderRadius: BorderRadius.circular(12),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        height: 168,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          border: Border.all(
            color: selected ? AppColors.obsidian : AppColors.line,
            width: selected ? 1.5 : 1,
          ),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                if (selected)
                  const CadenceSlashBar(width: 6, height: 14)
                else
                  const SizedBox(height: 14),
                Text(
                  code,
                  style: TextStyle(
                    color: selected ? Colors.white54 : AppColors.muted,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.2,
                  ),
                ),
              ],
            ),
            const Spacer(),
            Text(
              label,
              style: TextStyle(
                color: selected ? Colors.white : AppColors.text,
                fontSize: 32,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.6,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _EditorialChoiceList extends StatelessWidget {
  const _EditorialChoiceList({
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
  Widget build(BuildContext context) => Container(
    decoration: const BoxDecoration(
      border: Border.symmetric(horizontal: BorderSide(color: AppColors.line)),
    ),
    child: Column(
      children: [
        for (var i = 0; i < values.length; i++) ...[
          if (i > 0) const Divider(height: 1, color: AppColors.line),
          _EditorialChoiceRow(
            index: '0${i + 1}',
            value: values[i],
            description: descriptions[values[i]],
            selected: values[i] == selected,
            onTap: () => onChanged(values[i]),
          ),
        ],
      ],
    ),
  );
}

class _EditorialChoiceRow extends StatelessWidget {
  const _EditorialChoiceRow({
    required this.index,
    required this.value,
    required this.selected,
    required this.onTap,
    this.description,
  });

  final String index;
  final String value;
  final String? description;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? AppColors.obsidian : Colors.transparent,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
        child: Row(
          children: [
            SizedBox(
              width: 30,
              child: Text(
                index,
                style: TextStyle(
                  color: selected ? AppColors.accent : AppColors.muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    value,
                    style: TextStyle(
                      color: selected ? Colors.white : AppColors.text,
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (description != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      description!,
                      style: TextStyle(
                        color: selected ? Colors.white70 : AppColors.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (selected)
              const CadenceSlashBar(width: 5, height: 14)
            else
              const Text(
                '→',
                style: TextStyle(color: AppColors.lineStrong, fontSize: 16),
              ),
          ],
        ),
      ),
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
  Widget build(BuildContext context) => Column(
    children: [
      const SizedBox(height: 8),
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            '$value',
            style: const TextStyle(
              fontSize: 60,
              height: 1.0,
              fontWeight: FontWeight.w800,
              color: AppColors.text,
              letterSpacing: -2.0,
              fontFeatures: AppTextStyles.tabular,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            unit,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: AppColors.muted,
            ),
          ),
        ],
      ),
      const SizedBox(height: 24),
      TactileScaleRuler(
        value: value,
        min: min,
        max: max,
        onChanged: onChanged,
      ),
      const SizedBox(height: 28),
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _StepButton(
            icon: Icons.remove,
            tooltip: '减少',
            onTap: () => onChanged((value - 1).clamp(min, max)),
          ),
          const SizedBox(width: 24),
          const Text(
            '左右拖动标尺微调',
            style: TextStyle(color: AppColors.muted, fontSize: 12),
          ),
          const SizedBox(width: 24),
          _StepButton(
            icon: Icons.add,
            tooltip: '增加',
            onTap: () => onChanged((value + 1).clamp(min, max)),
          ),
        ],
      ),
    ],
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
  Widget build(BuildContext context) => IconButton.outlined(
    tooltip: tooltip,
    onPressed: onTap,
    icon: Icon(icon, size: 20),
    style: IconButton.styleFrom(
      backgroundColor: AppColors.panel,
      foregroundColor: AppColors.text,
      side: const BorderSide(color: AppColors.lineStrong),
      minimumSize: const Size(48, 48),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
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

  @override
  Widget build(BuildContext context) {
    final birthday = profile.birthday;
    final daysInMonth = DateUtils.getDaysInMonth(birthday.year, birthday.month);
    return Column(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              flex: 135,
              child: _BirthdayField(
                label: '年份',
                value: birthday.year,
                values: List.generate(73, (index) => 2008 - index),
                onChanged: (year) => _updateDate(
                  year ?? birthday.year,
                  birthday.month,
                  birthday.day,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 80,
              child: _BirthdayField(
                label: '月份',
                value: birthday.month,
                values: List.generate(12, (index) => index + 1),
                onChanged: (month) => _updateDate(
                  birthday.year,
                  month ?? birthday.month,
                  birthday.day,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 80,
              child: _BirthdayField(
                label: '日期',
                value: birthday.day.clamp(1, daysInMonth),
                values: List.generate(daysInMonth, (index) => index + 1),
                onChanged: (day) => _updateDate(
                  birthday.year,
                  birthday.month,
                  day ?? birthday.day,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 28),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 18),
          decoration: const BoxDecoration(
            border: Border.symmetric(
              horizontal: BorderSide(color: AppColors.line),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              const Text(
                '当前年龄',
                style: TextStyle(color: AppColors.muted, fontSize: 14),
              ),
              Text(
                '${profile.ageAt(referenceDate)} 岁',
                style: const TextStyle(
                  color: AppColors.text,
                  fontSize: 28,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.6,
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

class _BirthdayField extends StatelessWidget {
  const _BirthdayField({
    required this.label,
    required this.value,
    required this.values,
    required this.onChanged,
  });

  final String label;
  final int value;
  final List<int> values;
  final ValueChanged<int?> onChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        label,
        style: const TextStyle(
          color: AppColors.muted,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
      const SizedBox(height: 7),
      DropdownButtonFormField<int>(
        initialValue: value,
        isExpanded: true,
        dropdownColor: AppColors.panel,
        icon: const Icon(
          Icons.keyboard_arrow_down,
          color: AppColors.muted,
          size: 18,
        ),
        decoration: InputDecoration(
          filled: true,
          fillColor: AppColors.panel,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: AppColors.line),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: AppColors.text, width: 1.4),
          ),
        ),
        style: DefaultTextStyle.of(context).style.copyWith(
          color: AppColors.text,
          fontSize: 17,
          fontWeight: FontWeight.w700,
          fontFeatures: AppTextStyles.tabular,
        ),
        items: values
            .map(
              (item) => DropdownMenuItem<int>(
                value: item,
                child: Text('$item', textAlign: TextAlign.center),
              ),
            )
            .toList(),
        onChanged: onChanged,
      ),
    ],
  );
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
    padding: const EdgeInsets.only(top: 24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '还有什么想\n补充的吗？',
          style: TextStyle(
            color: AppColors.text,
            fontSize: 32,
            height: 1.16,
            fontWeight: FontWeight.w800,
            letterSpacing: -1.0,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          '可以写下训练目标、喜欢或不喜欢的动作。这一步完全可选。',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 26),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(4),
          decoration: const BoxDecoration(
            color: AppColors.panel,
            border: Border.symmetric(
              horizontal: BorderSide(color: AppColors.line),
            ),
          ),
          child: TextField(
            controller: controller,
            minLines: 4,
            maxLines: 6,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(
              hintText: '例如：想增肌，偏好器械，不喜欢跑步',
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              fillColor: Colors.transparent,
            ),
          ),
        ),
        const SizedBox(height: 14),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: onVoice,
            icon: const Icon(
              Icons.mic_none_rounded,
              color: AppColors.accent,
              size: 18,
            ),
            label: const Text('语音补充偏好'),
          ),
        ),
        const Spacer(),
        FilledButton(onPressed: onDone, child: const Text('保存并进入  →')),
      ],
    ),
  );
}
