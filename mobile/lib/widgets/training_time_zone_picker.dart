import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';

import '../models/training_time_zone.dart';
import '../services/account_preferences.dart';
import '../services/local_store.dart';
import '../services/training_time_zone_service.dart';
import '../theme/app_theme.dart';

const _featured = {
  'Asia/Shanghai': '北京 / 上海',
  'Asia/Hong_Kong': '香港',
  'Asia/Taipei': '台北',
  'Asia/Singapore': '新加坡',
  'Asia/Tokyo': '东京',
  'Asia/Dubai': '迪拜',
  'Europe/London': '伦敦',
  'America/New_York': '纽约',
  'America/Los_Angeles': '洛杉矶',
  'UTC': '协调世界时',
};

const _aliases = {
  'Asia/Shanghai': 'beijing 北京时间 广州 深圳 中国大陆',
  'Asia/Hong_Kong': '香港时间',
  'Asia/Taipei': '台湾',
  'Asia/Tokyo': '日本',
  'Asia/Kolkata': '印度 新德里',
  'Asia/Dubai': '阿联酋 阿布扎比',
  'Europe/London': '英国',
  'America/New_York': '美东 美国东部 华盛顿 波士顿',
  'America/Los_Angeles': '美西 美国西部 旧金山 西雅图 三藩市',
};

String _city(String id, Map<String, String> names) =>
    _featured[id] ?? names[id] ?? id.split('/').last.replaceAll('_', ' ');

/// Used in both first-run setup and the account tab.
class TrainingTimeZoneSetting extends StatefulWidget {
  const TrainingTimeZoneSetting({super.key, required this.store});
  final FitRelayStore store;

  @override
  State<TrainingTimeZoneSetting> createState() =>
      _TrainingTimeZoneSettingState();
}

class _TrainingTimeZoneSettingState extends State<TrainingTimeZoneSetting>
    with WidgetsBindingObserver {
  TrainingTimeZone _zone = const TrainingTimeZone.system();
  String _name = '跟随系统';
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FitRelayStore.revision.addListener(_reload);
    _reload();
  }

  @override
  void dispose() {
    FitRelayStore.revision.removeListener(_reload);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _reload();
  }

  Future<void> _reload() async {
    final seq = ++_loadSeq;
    final zone = await widget.store.loadTrainingTimeZone();
    final id = zone.id;
    if (!mounted || seq != _loadSeq) return;
    final changed = zone != _zone;
    setState(() {
      _zone = zone;
      if (changed) _name = id == null ? '跟随系统' : _city(id, const {});
    });
    if (!changed || id == null || _featured.containsKey(id)) return;
    final names = await TrainingTimeZoneService.cityNames([id]);
    if (mounted && _zone == zone && names.containsKey(id)) {
      setState(() => _name = _city(id, names));
    }
  }

  Future<void> _pick() async {
    final epoch = AccountPreferences.currentEpoch;
    final box = context.findRenderObject() as RenderBox;
    final choice = await showModalBottomSheet<TrainingTimeZone>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      anchorPoint: box.localToGlobal(box.size.center(Offset.zero)),
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (_) => _Picker(current: _zone),
    );
    if (!mounted ||
        choice == null ||
        choice == _zone ||
        epoch != AccountPreferences.currentEpoch) {
      return;
    }
    final saved = await widget.store.saveTrainingTimeZone(
      choice,
      expectedEpoch: epoch,
    );
    if (mounted && !saved && epoch == AccountPreferences.currentEpoch) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('时区保存失败，请重试')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final offset = TrainingTimeZone.offsetLabel(_zone.now().timeZoneOffset);
    return InkWell(
      key: const ValueKey('training_time_zone'),
      onTap: _pick,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 60),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            children: [
              Icon(Icons.public_rounded, size: 21, color: c.text),
              const SizedBox(width: 13),
              Expanded(
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 10,
                  runSpacing: 4,
                  children: [
                    Text(
                      '训练时区',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: c.text,
                      ),
                    ),
                    Text(
                      '$_name · $offset',
                      style: TextStyle(
                        color: c.textSecondary,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        fontFeatures: AppTextStyles.tabular,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right_rounded, color: c.muted, size: 20),
            ],
          ),
        ),
      ),
    );
  }
}

class _Picker extends StatefulWidget {
  const _Picker({required this.current});
  final TrainingTimeZone current;

  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> with WidgetsBindingObserver {
  final _query = TextEditingController();
  final _scroll = ScrollController();
  final _ids = TrainingTimeZone.identifiers.toList();
  final _offsets = <String, String>{};
  Map<String, String> _names = const {};
  String? _device;
  late DateTime _now;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tick();
    _loadNames();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      setState(_tick);
      _loadNames();
    }
  }

  void _tick() {
    _timer?.cancel();
    _now = clock.now();
    final minutes = <String, int>{};
    for (final id in _ids) {
      final offset = TrainingTimeZone.fromId(id).at(_now).timeZoneOffset;
      _offsets[id] = TrainingTimeZone.offsetLabel(offset);
      minutes[id] = offset.inMinutes;
    }
    _ids.sort((a, b) {
      final byOffset = minutes[a]!.compareTo(minutes[b]!);
      return byOffset != 0 ? byOffset : a.compareTo(b);
    });
    _timer = Timer(Duration(seconds: 60 - _now.second), () => setState(_tick));
  }

  Future<void> _loadNames() async {
    final device = await TrainingTimeZoneService.identifier(
      const TrainingTimeZone.system(),
    );
    if (!mounted || _device == device) return;
    final names = await TrainingTimeZoneService.cityNames(_ids);
    if (!mounted) return;
    setState(() {
      _device = device;
      _names = names;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  String _normalize(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'[_\s]'), '');

  bool _matches(String id, String term) {
    final offset = _offsets[id]!;
    final short = offset.replaceFirst(RegExp(r'0(?=\d:)'), '');
    final terms =
        '$id ${_city(id, _names)} ${_aliases[id] ?? ''} $offset $short';
    return _normalize(terms).contains(term);
  }

  void _search(String value) {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final term = _normalize(_query.text).replaceFirst('gmt', 'utc');
    final featured = {
      ?widget.current.id,
      ..._featured.keys.where(_offsets.containsKey),
    };
    final ordered = {if (term == 'utc') 'UTC', ...featured, ..._ids};
    final ids = <String?>[
      if (term.isEmpty) null,
      for (final id in ordered)
        if (term.isEmpty || _matches(id, term)) id,
    ];
    final insets = MediaQuery.viewInsetsOf(context);
    return Padding(
      padding: EdgeInsets.only(bottom: insets.bottom),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * .83,
          child: LayoutBuilder(
            builder: (context, box) {
              final compact = box.maxHeight < 310;
              final search = TextField(
                controller: _query,
                onChanged: _search,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded, size: 21),
                  hintText: '搜索城市、时区或 UTC 偏移',
                  suffixIcon: _query.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空搜索',
                          icon: const Icon(Icons.cancel_rounded, size: 18),
                          onPressed: () {
                            _query.clear();
                            _search('');
                          },
                        ),
                ),
              );
              final close = IconButton(
                tooltip: '关闭',
                onPressed: Navigator.of(context).pop,
                icon: const Icon(Icons.close_rounded, size: 21),
              );
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!compact)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(22, 12, 10, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '训练时区',
                              style: TextStyle(
                                color: c.text,
                                fontSize: 23,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -.5,
                              ),
                            ),
                          ),
                          close,
                        ],
                      ),
                    ),
                  Padding(
                    key: const ValueKey('zone_search_bar'),
                    padding: EdgeInsets.fromLTRB(
                      18,
                      compact ? 8 : 0,
                      compact ? 6 : 18,
                      8,
                    ),
                    child: Row(
                      children: [
                        Expanded(child: search),
                        if (compact) close,
                      ],
                    ),
                  ),
                  Expanded(
                    child: ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      itemCount: ids.isEmpty ? 1 : ids.length,
                      itemBuilder: (context, index) {
                        if (ids.isEmpty) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 24),
                            child: Text(
                              '未找到时区，试试城市名或 UTC+8',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: c.muted),
                            ),
                          );
                        }
                        final id = ids[index];
                        final firstOfGroup = term.isEmpty && index == 1;
                        final rest =
                            term.isEmpty && index == featured.length + 1;
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (id == null)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(4, 4, 4, 14),
                                child: Text(
                                  '今日计划、训练记录和教练问候都会按这个时区更新。',
                                  style: TextStyle(
                                    color: c.textSecondary,
                                    fontSize: 13,
                                    height: 1.5,
                                  ),
                                ),
                              ),
                            if (firstOfGroup || rest)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(4, 20, 4, 4),
                                child: Text(
                                  firstOfGroup ? '常用时区' : '其他时区',
                                  style: TextStyle(
                                    color: c.muted,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            _row(context, id),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, String? id) {
    final c = context.colors;
    final zone = TrainingTimeZone.fromId(id);
    final selected = zone == widget.current;
    final date = zone.at(_now);
    final device = _device;
    final offset = TrainingTimeZone.offsetLabel(date.timeZoneOffset);
    final description = id != null
        ? '$offset  ·  $id'
        : device != null && device != offset
        ? '${_city(device, _names)}  ·  $offset'
        : offset;
    final time =
        '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
    final small = TextStyle(
      fontSize: 12,
      color: c.textSecondary,
      fontFeatures: AppTextStyles.tabular,
    );
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? c.accentSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: InkWell(
          key: ValueKey('zone_${id ?? "system"}'),
          borderRadius: BorderRadius.circular(AppRadius.md),
          onTap: () {
            AppHaptics.selection();
            Navigator.pop(context, zone);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              id == null ? '跟随系统' : _city(id, _names),
                              style: TextStyle(
                                color: c.text,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (selected) ...[
                            const SizedBox(width: 6),
                            Icon(
                              Icons.check_circle_rounded,
                              size: 17,
                              color: c.accent,
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(description, style: small),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      time,
                      style: TextStyle(
                        color: c.text,
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        fontFeatures: AppTextStyles.tabular,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text('${date.month}月${date.day}日', style: small),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
