import 'package:flutter/material.dart';

import '../../models/user_profile.dart';
import '../../services/api_client.dart';
import '../../services/local_store.dart';
import '../../services/voice_input_service.dart';
import '../../theme/app_theme.dart';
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
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  minHeight: 3,
                  value: (_page + 1) / _totalPages,
                  backgroundColor: AppColors.line,
                  color: AppColors.text,
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                height: 40,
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
                      const SizedBox(),
                    if (_page > 0)
                      TextButton.icon(
                        onPressed: _back,
                        icon: const Icon(Icons.chevron_left, size: 16),
                        label: const Text('返回'),
                        style: TextButton.styleFrom(
                          foregroundColor: AppColors.muted,
                          padding: EdgeInsets.zero,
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
                      child: _ChoiceRow(
                        values: const ['男', '女'],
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
                      child: _NumberStepper(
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
                      child: _NumberStepper(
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
                      child: _ChoiceList(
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
                          const Text(
                            '需要避开的部位',
                            style: TextStyle(
                              color: AppColors.muted,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 10),
                          _CompactChoiceRow(
                            values: const ['暂无', '膝盖', '腰背', '肩颈'],
                            selected: _profile.limitation,
                            onChanged: (value) =>
                                setState(() => _profile.limitation = value),
                          ),
                          const SizedBox(height: 14),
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

class _WelcomePage extends StatelessWidget {
  const _WelcomePage({required this.onNext});
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 28),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 48,
          height: 48,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.text,
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Text(
            '随',
            style: TextStyle(
              color: Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.w800,
              height: 1,
            ),
          ),
        ),
        const Spacer(),
        const Text(
          '欢迎来到随练',
          style: TextStyle(
            color: AppColors.accent,
            fontSize: 13,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.4,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          '不用坚持打卡，\n每次来都能练。',
          style: Theme.of(context).textTheme.displaySmall,
        ),
        const SizedBox(height: 14),
        Text(
          '填一点基础情况。以后到了健身房，只要说出今天的时间和状态，就能直接开练。',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 24),
        Container(
          decoration: BoxDecoration(
            color: AppColors.panel,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.line),
          ),
          child: const Column(
            children: [
              _WelcomeRow(value: '20 秒', label: '生成今天的训练安排'),
              Divider(height: 1, color: AppColors.line),
              _WelcomeRow(value: '1 句话', label: '随时调整动作与时长'),
              Divider(height: 1, color: AppColors.line),
              _WelcomeRow(value: '每一组', label: '完整保存在本机'),
            ],
          ),
        ),
        const SizedBox(height: 24),
        FilledButton(onPressed: onNext, child: const Text('开始设置  →')),
      ],
    ),
  );
}

class _WelcomeRow extends StatelessWidget {
  const _WelcomeRow({required this.value, required this.label});

  final String value;
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
    child: Row(
      children: [
        SizedBox(
          width: 72,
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
        Text(
          label,
          style: const TextStyle(color: AppColors.muted, fontSize: 14),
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
        Text(title, style: Theme.of(context).textTheme.displaySmall),
        const SizedBox(height: 12),
        Text(description, style: Theme.of(context).textTheme.bodyMedium),
        const SizedBox(height: 28),
        child,
        const Spacer(),
        FilledButton(onPressed: onNext, child: const Text('继续  →')),
      ],
    ),
  );
}

class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({
    required this.values,
    required this.selected,
    required this.onChanged,
  });
  final List<String> values;
  final String selected;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => Row(
    children: values
        .map(
          (value) => Expanded(
            child: Padding(
              padding: EdgeInsets.only(right: value == values.last ? 0 : 12),
              child: _ChoiceTile(
                value: value,
                selected: value == selected,
                onTap: () => onChanged(value),
              ),
            ),
          ),
        )
        .toList(),
  );
}

class _ChoiceList extends StatelessWidget {
  const _ChoiceList({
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
    children: values
        .map(
          (value) => Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _ChoiceTile(
              value: value,
              selected: value == selected,
              onTap: () => onChanged(value),
              compact: true,
              description: descriptions[value],
            ),
          ),
        )
        .toList(),
  );
}

class _CompactChoiceRow extends StatelessWidget {
  const _CompactChoiceRow({
    required this.values,
    required this.selected,
    required this.onChanged,
  });

  final List<String> values;
  final String selected;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => Row(
    children: values
        .map(
          (value) => Expanded(
            child: Padding(
              padding: EdgeInsets.only(right: value == values.last ? 0 : 8),
              child: Material(
                color: value == selected ? AppColors.text : AppColors.panel,
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  onTap: () => onChanged(value),
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    height: 48,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: value == selected
                            ? AppColors.text
                            : AppColors.line,
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      value,
                      style: TextStyle(
                        color: value == selected
                            ? Colors.white
                            : AppColors.text,
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        )
        .toList(),
  );
}

class _ChoiceTile extends StatelessWidget {
  const _ChoiceTile({
    required this.value,
    required this.selected,
    required this.onTap,
    this.compact = false,
    this.description,
  });
  final String value;
  final bool selected;
  final VoidCallback onTap;
  final bool compact;
  final String? description;

  @override
  Widget build(BuildContext context) => Material(
    color: AppColors.panel,
    borderRadius: BorderRadius.circular(16),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        height: compact ? 68 : 112,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        decoration: BoxDecoration(
          border: Border.all(
            color: selected ? AppColors.text : AppColors.line,
            width: selected ? 1.8 : 1,
          ),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          mainAxisAlignment: compact
              ? MainAxisAlignment.spaceBetween
              : MainAxisAlignment.center,
          children: [
            if (compact && description != null)
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      value,
                      style: const TextStyle(
                        color: AppColors.text,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      description!,
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              )
            else
              Text(
                value,
                style: TextStyle(
                  color: AppColors.text,
                  fontSize: compact ? 16 : 22,
                  fontWeight: FontWeight.w800,
                ),
              ),
            if (compact)
              Icon(
                selected ? Icons.check_circle_rounded : Icons.circle_outlined,
                color: selected ? AppColors.text : AppColors.lineStrong,
                size: 22,
              ),
          ],
        ),
      ),
    ),
  );
}

class _NumberStepper extends StatelessWidget {
  const _NumberStepper({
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
    height: 112,
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: AppColors.panel,
      border: Border.all(color: AppColors.line),
      borderRadius: BorderRadius.circular(18),
    ),
    child: Row(
      children: [
        _StepButton(
          icon: Icons.remove,
          onTap: () => onChanged((value - 1).clamp(min, max)),
        ),
        Expanded(
          child: Text.rich(
            TextSpan(
              text: '$value',
              children: [
                TextSpan(
                  text: '  $unit',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppColors.muted,
                  ),
                ),
              ],
            ),
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 40,
              fontWeight: FontWeight.w800,
              color: AppColors.text,
              fontFeatures: AppTextStyles.tabular,
            ),
          ),
        ),
        _StepButton(
          icon: Icons.add,
          onTap: () => onChanged((value + 1).clamp(min, max)),
        ),
      ],
    ),
  );
}

class _StepButton extends StatelessWidget {
  const _StepButton({required this.icon, required this.onTap});
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => IconButton.filled(
    onPressed: onTap,
    icon: Icon(icon),
    style: IconButton.styleFrom(
      backgroundColor: AppColors.panelSoft,
      foregroundColor: AppColors.text,
      minimumSize: const Size(54, 54),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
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
            const SizedBox(width: 8),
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
            const SizedBox(width: 8),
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
        const SizedBox(height: 14),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: AppColors.panel,
            border: Border.all(color: AppColors.line),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                '当前年龄',
                style: TextStyle(color: AppColors.muted, fontSize: 14),
              ),
              Text(
                '${profile.ageAt(referenceDate)} 岁',
                style: const TextStyle(
                  color: AppColors.text,
                  fontWeight: FontWeight.w800,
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
    children: [
      Text(label, style: const TextStyle(color: AppColors.muted, fontSize: 12)),
      const SizedBox(height: 7),
      DropdownButtonFormField<int>(
        initialValue: value,
        isExpanded: true,
        dropdownColor: AppColors.panel,
        icon: const Icon(Icons.keyboard_arrow_down, color: AppColors.muted),
        decoration: InputDecoration(
          filled: true,
          fillColor: AppColors.panel,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: AppColors.line),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: AppColors.text, width: 1.5),
          ),
        ),
        style: const TextStyle(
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
        Text('还有什么想\n补充的吗？', style: Theme.of(context).textTheme.displaySmall),
        const SizedBox(height: 12),
        Text(
          '可以写下训练目标、喜欢或不喜欢的动作。这一步完全可选。',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 22),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: AppColors.panel,
            border: Border.all(color: AppColors.line),
            borderRadius: BorderRadius.circular(16),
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
        const SizedBox(height: 12),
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
