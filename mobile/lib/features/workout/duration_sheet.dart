part of 'workout_screen.dart';

/// Opens the minute/second target duration picker and returns exact seconds.
Future<int?> showTargetDurationSheet(BuildContext context, int seconds) =>
    showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _DurationSheet(seconds),
    );

class _DurationSheet extends StatefulWidget {
  const _DurationSheet(this.seconds);
  final int seconds;

  @override
  State<_DurationSheet> createState() => _DurationSheetState();
}

class _DurationSheetState extends State<_DurationSheet> {
  late final _minutes = TextEditingController(text: '${widget.seconds ~/ 60}');
  late final _seconds = TextEditingController(
    text: (widget.seconds % 60).toString().padLeft(2, '0'),
  );
  bool _invalid = false;

  @override
  void dispose() {
    _minutes.dispose();
    _seconds.dispose();
    super.dispose();
  }

  void _submit() {
    final seconds = int.tryParse(_seconds.text) ?? 0;
    final total = (int.tryParse(_minutes.text) ?? 0) * 60 + seconds;
    if (seconds >= 60 ||
        total < SetTimer.minTargetSeconds ||
        total > SetTimer.maxTargetSeconds) {
      setState(() => _invalid = true);
      return;
    }
    Navigator.pop(context, total);
  }

  Widget _field(TextEditingController controller, {required bool minutes}) {
    return Expanded(
      child: TextField(
        key: ValueKey(minutes ? 'duration_minutes' : 'duration_seconds'),
        controller: controller,
        onTap: () => controller.selection = TextSelection(
          baseOffset: 0,
          extentOffset: controller.text.length,
        ),
        autofocus: minutes,
        textAlign: TextAlign.center,
        style: TextStyle(
          color: context.colors.text,
          fontSize: 22,
          fontWeight: FontWeight.w700,
          fontFeatures: AppTextStyles.tabular,
        ),
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(minutes ? 3 : 2),
        ],
        textInputAction: minutes ? TextInputAction.next : TextInputAction.done,
        onSubmitted: minutes ? null : (_) => _submit(),
        decoration: InputDecoration(
          labelText: minutes ? '分钟' : '秒',
          floatingLabelBehavior: FloatingLabelBehavior.always,
          hintText: '0',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          8,
          20,
          MediaQuery.viewInsetsOf(context).bottom + 20,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '设置目标时长',
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w700,
                color: c.text,
              ),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                _field(_minutes, minutes: true),
                const SizedBox(width: 12),
                _field(_seconds, minutes: false),
              ],
            ),
            if (_invalid)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  '请输入 1 秒至 180 分钟，秒数需小于 60',
                  style: TextStyle(color: c.danger),
                ),
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final seconds in const [30, 60, 300, 600, 900, 1800])
                  ActionChip(
                    label: Text(formatSetDuration(seconds)),
                    onPressed: () => Navigator.pop(context, seconds),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            FilledButton(onPressed: _submit, child: const Text('确定')),
          ],
        ),
      ),
    );
  }
}
