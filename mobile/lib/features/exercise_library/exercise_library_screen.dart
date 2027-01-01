import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/exercise_catalog.dart';
import '../../models/exercise_preferences.dart';
import '../../models/exercise_preset.dart';
import '../../models/set_timer.dart';
import '../../models/workout_plan.dart';
import '../../models/workout_record.dart';
import '../../services/account_preferences.dart';
import '../../services/cdn_media.dart';
import '../../services/local_planner.dart' show isCardioCatalogEntry;
import '../../services/local_store.dart';
import '../../theme/app_theme.dart';
import '../../widgets/adaptive_layout.dart';
import '../../widgets/editorial_widgets.dart';
import '../../widgets/instrument_widgets.dart';
import '../../widgets/motion_widgets.dart';
import '../../widgets/muscle_body_map.dart';

class ExerciseLibraryScreen extends StatefulWidget {
  const ExerciseLibraryScreen({
    super.key,
    this.initialMuscle = '全部',
    this.initialCategory,
    this.currentSlug,
    this.selectionMode = false,
    this.excludeCardio = false,
    this.initialPreferenceFilter = 'all',
    this.store,
  });

  final String initialMuscle;
  final ExerciseCategory? initialCategory;
  final String? currentSlug;
  final bool selectionMode;
  final bool excludeCardio;
  final String initialPreferenceFilter;
  final FitRelayStore? store;

  @override
  State<ExerciseLibraryScreen> createState() => _ExerciseLibraryScreenState();
}

class _ExerciseLibraryScreenState extends State<ExerciseLibraryScreen> {
  static const _cardioExcludedReason = '训练限制已排除有氧';

  late final FitRelayStore _store = widget.store ?? FitRelayStore();
  // Scope route actions to the account epoch that opened this screen.
  final int _accountEpoch = AccountPreferences.currentEpoch;
  late String _muscle;
  late String _prefFilter;
  ExerciseCategory? _category;
  ExerciseEquipment? _equipment;
  final _search = TextEditingController();
  final _searchFieldKey = GlobalKey();
  String _query = '';
  bool _listOnWideScreen = false;
  ExercisePreferences _prefs = const ExercisePreferences();
  Map<String, ExerciseTrainingPreset> _presets = const {};
  Map<String, ExerciseCapability> _capabilities = const {};

  String get _normalizedCurrentSlug => (widget.currentSlug ?? '').trim();

  bool get _isAccountSessionActive =>
      _accountEpoch == AccountPreferences.currentEpoch;

  bool get _isReplacing => _normalizedCurrentSlug.isNotEmpty;

  bool _isCardioExcluded(ExerciseCatalogEntry entry) =>
      widget.selectionMode &&
      widget.excludeCardio &&
      isCardioCatalogEntry(entry);

  @override
  void initState() {
    super.initState();
    final initialMuscle =
        exerciseCatalog.any((entry) => entry.muscle == widget.initialMuscle)
        ? widget.initialMuscle
        : '全部';
    _prefFilter = switch (widget.initialPreferenceFilter) {
      'frequent' || 'disliked' => widget.initialPreferenceFilter,
      _ => 'all',
    };
    final currentSlug = _normalizedCurrentSlug;
    final currentEntry = currentSlug.isEmpty
        ? null
        : catalogEntryForSlug(currentSlug);
    final inferredCategory =
        widget.selectionMode &&
            (currentSlug.isNotEmpty || initialMuscle != '全部')
        ? currentEntry?.category ??
              (initialMuscle == '有氧' || isCardioExercise(currentSlug)
                  ? ExerciseCategory.cardio
                  : ExerciseCategory.strength)
        : null;
    // Clear conflicting default cardio filters when cardio selection is
    // excluded and the caller did not specify an explicit category.
    final clearConflictingCardio =
        widget.selectionMode &&
        widget.excludeCardio &&
        widget.initialCategory == null;
    final clearCardioMuscle = clearConflictingCardio && initialMuscle == '有氧';
    final clearCardioCategory =
        clearConflictingCardio &&
        (inferredCategory == ExerciseCategory.cardio ||
            (currentEntry != null && isCardioCatalogEntry(currentEntry)) ||
            (currentSlug.isNotEmpty && isCardioExercise(currentSlug)));

    _muscle = clearCardioMuscle ? '全部' : initialMuscle;
    _category =
        widget.initialCategory ??
        (clearCardioCategory ? null : inferredCategory);
    FitRelayStore.revision.addListener(_loadPrefs);
    unawaited(_loadPrefs());
  }

  @override
  void dispose() {
    _search.dispose();
    FitRelayStore.revision.removeListener(_loadPrefs);
    super.dispose();
  }

  Future<void> _loadPrefs() async {
    if (!_isAccountSessionActive) return;
    final results = await Future.wait([
      _store.loadExercisePreferences(),
      _store.loadExercisePresets(),
      _store.loadCapabilities(),
    ]);
    if (!mounted || !_isAccountSessionActive) return;
    setState(() {
      _prefs = results[0] as ExercisePreferences;
      _presets = results[1] as Map<String, ExerciseTrainingPreset>;
      _capabilities = results[2] as Map<String, ExerciseCapability>;
    });
  }

  List<ExerciseCatalogEntry> get _results {
    final filtered = exerciseCatalog.where((entry) {
      final matchesMuscle = _muscle == '全部' || entry.muscle == _muscle;
      final matchesEquipment =
          _equipment == null || entry.libraryEquipment == _equipment;
      final matchesCategory = _category == null || entry.category == _category;
      final matchesPref = switch (_prefFilter) {
        'frequent' => _prefs.isFrequent(entry.slug),
        'disliked' => _prefs.isDisliked(entry.slug),
        _ => true,
      };
      return matchesMuscle &&
          matchesCategory &&
          matchesEquipment &&
          matchesPref &&
          matchesExerciseSearchQuery(entry, _query);
    }).toList();

    if (widget.selectionMode || _prefFilter == 'frequent') {
      final order = <String, int>{
        for (var i = 0; i < filtered.length; i++) filtered[i].slug: i,
      };
      filtered.sort((a, b) {
        final aExcluded = _isCardioExcluded(a) ? 1 : 0;
        final bExcluded = _isCardioExcluded(b) ? 1 : 0;
        if (aExcluded != bExcluded) return aExcluded.compareTo(bExcluded);
        final aDis = _prefs.isDisliked(a.slug) ? 1 : 0;
        final bDis = _prefs.isDisliked(b.slug) ? 1 : 0;
        if (aDis != bDis) return aDis.compareTo(bDis);
        final aFreq = _prefs.isFrequent(a.slug) ? 1 : 0;
        final bFreq = _prefs.isFrequent(b.slug) ? 1 : 0;
        if (aFreq != bFreq) return bFreq.compareTo(aFreq);
        if (aFreq == 1) {
          final aRank =
              (_prefs.pinnedFrequentSlugs.contains(a.slug) ? 1000 : 0) +
              _prefs.usageCount(a.slug);
          final bRank =
              (_prefs.pinnedFrequentSlugs.contains(b.slug) ? 1000 : 0) +
              _prefs.usageCount(b.slug);
          final cmp = bRank.compareTo(aRank);
          if (cmp != 0) return cmp;
        }
        return (order[a.slug] ?? 0).compareTo(order[b.slug] ?? 0);
      });
    }
    return filtered;
  }

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, box) => _library(context, box.maxWidth));

  Widget _library(BuildContext context, double width) {
    final availableMuscles = exerciseCatalog
        .map((entry) => entry.muscle)
        .toSet();
    final muscles = <String>[
      '全部',
      ...exerciseMuscleOrder.where(availableMuscles.contains),
      ...availableMuscles.where(
        (muscle) => !exerciseMuscleOrder.contains(muscle),
      ),
    ];
    final results = _results;

    final panels = TrainingPanels.resolve(context, width);
    final split = panels != null && panels.hinged;
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final posters = panels != null && !_listOnWideScreen && scale < 1.45;
    final search = TextField(
      key: _searchFieldKey,
      controller: _search,
      onChanged: (value) => setState(() => _query = value),
      decoration: InputDecoration(
        hintText: '搜索动作、肌群或器械',
        filled: true,
        fillColor: context.colors.panelSoft,
        prefixIcon: const Icon(Icons.search_rounded, size: 20),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 11,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: context.colors.line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: context.colors.line),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: context.colors.accent, width: 1.5),
        ),
      ),
    );
    // Leave room for whole chip labels on a tablet. A narrow leaf can still
    // scroll each filter independently without painting across a hinge.
    Widget chip(String label, bool selected, VoidCallback onTap) => FilterChip(
      label: Text(label),
      showCheckmark: false,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
      padding: panels == null
          ? null
          : const EdgeInsets.symmetric(horizontal: 4, vertical: 5),
      labelPadding: panels == null
          ? null
          : const EdgeInsets.symmetric(horizontal: 5),
      selected: selected,
      onSelected: (_) {
        HapticFeedback.selectionClick();
        setState(onTap);
      },
    );
    Widget rail(List<Widget> chips) {
      final scroller = SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: panels == null
            ? null
            : const EdgeInsets.symmetric(horizontal: 14),
        child: Row(mainAxisSize: MainAxisSize.min, spacing: 6, children: chips),
      );
      if (panels == null) return scroller;
      return ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (bounds) {
          final edge = (14 / bounds.width).clamp(0.0, .5);
          return LinearGradient(
            colors: const [
              Colors.transparent,
              Colors.black,
              Colors.black,
              Colors.transparent,
            ],
            stops: [0, edge, 1 - edge, 1],
          ).createShader(bounds);
        },
        child: scroller,
      );
    }

    final muscleFilter = rail([
      for (final muscle in muscles)
        chip(muscle, _muscle == muscle, () => _muscle = muscle),
    ]);
    final equipmentFilter = rail([
      chip('全部器械', _equipment == null, () => _equipment = null),
      for (final gear in ExerciseEquipment.values)
        if (exerciseCatalog.any((entry) => entry.libraryEquipment == gear))
          chip(
            gear.label,
            _equipment == gear,
            () => _equipment = _equipment == gear ? null : gear,
          ),
    ]);
    final categoryFilter = rail([
      chip('全部类型', _category == null, () => _category = null),
      for (final kind in ExerciseCategory.values)
        if (exerciseCatalog.any((entry) => entry.category == kind))
          chip(
            kind.label,
            _category == kind,
            () => _category = _category == kind ? null : kind,
          ),
    ]);
    final preferences = rail([
      chip('全部偏好', _prefFilter == 'all', () => _prefFilter = 'all'),
      chip(
        _prefs.frequentCount > 0 ? '常做 (${_prefs.frequentCount})' : '常做',
        _prefFilter == 'frequent',
        () => _prefFilter = _prefFilter == 'frequent' ? 'all' : 'frequent',
      ),
      chip(
        _prefs.dislikedCount > 0 ? '不喜欢 (${_prefs.dislikedCount})' : '不喜欢',
        _prefFilter == 'disliked',
        () => _prefFilter = _prefFilter == 'disliked' ? 'all' : 'disliked',
      ),
    ]);
    final summary = Row(
      children: [
        Expanded(
          child: Text(
            '找到 ${results.length} 个动作',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: context.colors.text,
              fontFeatures: AppTextStyles.tabular,
            ),
          ),
        ),
        if (scale <= 1.25)
          Text(
            '点击查看演示',
            style: TextStyle(color: context.colors.muted, fontSize: 12),
          ),
        if (panels != null && scale < 1.45) ...[
          const SizedBox(width: 8),
          IconButton(
            key: const ValueKey('library_view_mode'),
            tooltip: posters ? '切换动作列表' : '切换封面网格',
            icon: Icon(
              posters ? Icons.view_list_outlined : Icons.grid_view_rounded,
              size: 21,
            ),
            onPressed: () {
              HapticFeedback.selectionClick();
              setState(() => _listOnWideScreen = !_listOnWideScreen);
            },
          ),
        ],
      ],
    );
    Widget padded(Widget child) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: child,
    );
    Widget band(Widget first, Widget second) => panels!.layout(
      context,
      first: padded(first),
      second: padded(second),
      alignment: CrossAxisAlignment.center,
    );
    final filters = SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          panels == null ? 20 : 0,
          4,
          panels == null ? 20 : 0,
          14,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (panels == null) ...[
              search,
              const SizedBox(height: 12),
              muscleFilter,
              const SizedBox(height: 8),
              equipmentFilter,
              const SizedBox(height: 8),
              categoryFilter,
              const SizedBox(height: 8),
              preferences,
              const SizedBox(height: 14),
              summary,
            ] else ...[
              band(search, summary),
              const SizedBox(height: 12),
              if (split) ...[
                panels.layout(
                  context,
                  first: muscleFilter,
                  second: equipmentFilter,
                  alignment: CrossAxisAlignment.center,
                ),
                const SizedBox(height: 8),
                panels.layout(
                  context,
                  first: categoryFilter,
                  second: preferences,
                  alignment: CrossAxisAlignment.center,
                ),
              ] else ...[
                muscleFilter,
                const SizedBox(height: 8),
                equipmentFilter,
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: categoryFilter),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: (panels.width * .42).clamp(258.0, 360.0),
                      ),
                      child: preferences,
                    ),
                  ],
                ),
              ],
            ],
          ],
        ),
      ),
    );

    Widget item(int index) {
      final entry = results[index];
      final currentSlug = _normalizedCurrentSlug;
      final isSelected = currentSlug.isNotEmpty && entry.slug == currentSlug;
      // In-use state takes priority over cardio exclusion.
      final disabledReason = !isSelected && _isCardioExcluded(entry)
          ? _cardioExcludedReason
          : null;
      return TactilePress(
        haptic: true,
        child: _ExerciseCard(
          poster: posters,
          entry: entry,
          selected: isSelected,
          isFrequent: _prefs.isFrequent(entry.slug),
          usageCount: _prefs.usageCount(entry.slug),
          isDisliked: _prefs.isDisliked(entry.slug),
          preset: _presets[entry.slug],
          capability: _capabilities[entry.slug],
          disabledReason: disabledReason,
          onTap: () => _showDetails(entry),
          onSelect: widget.selectionMode && disabledReason == null
              ? () {
                  if (!isSelected &&
                      !_isCardioExcluded(entry) &&
                      _isAccountSessionActive) {
                    Navigator.pop(context, entry);
                  }
                }
              : null,
        ),
      );
    }

    int columns(double space) {
      if (panels == null) return 1;
      final minWidth = posters ? (split ? 151.0 : 188.0) : 366.0;
      return (space / (minWidth * scale.clamp(1.0, 2.0))).floor().clamp(
        1,
        posters ? 6 : 3,
      );
    }

    final left = columns(split ? panels.left : panels?.width ?? width);
    final right = split ? columns(panels.right) : 0;
    final across = left + right;
    Widget run(int first, int length) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (int k = 0; k < length; k++) ...[
          if (k > 0) SizedBox(width: posters ? 12 : 24),
          Expanded(
            child: first + k < results.length
                ? item(first + k)
                : const SizedBox.shrink(),
          ),
        ],
      ],
    );
    final entries = results.isEmpty
        ? const SliverFillRemaining(hasScrollBody: false, child: _EmptyState())
        : SliverPadding(
            padding: const EdgeInsets.only(bottom: 28),
            sliver: SliverList.separated(
              itemCount: (results.length / across).ceil(),
              separatorBuilder: (_, _) => posters
                  ? const SizedBox(height: 16)
                  : Divider(height: 1, color: context.colors.line),
              itemBuilder: (context, index) {
                final start = index * across;
                if (split) {
                  return band(run(start, left), run(start + left, right));
                }
                if (panels == null) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: item(index),
                  );
                }
                return padded(run(start, left));
              },
            ),
          );

    return Scaffold(
      appBar: AppBar(
        centerTitle: split ? false : null,
        title: const Text('动作库'),
        backgroundColor: context.colors.background,
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: SizedBox(
            key: split ? const ValueKey('library_hinge_layout') : null,
            width: panels?.width ?? double.infinity,
            child: CustomScrollView(
              key: const ValueKey('library_results'),
              slivers: [filters, entries],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showDetails(ExerciseCatalogEntry entry) async {
    if (!_isAccountSessionActive) return;
    final currentSlug = _normalizedCurrentSlug;
    final isCurrent = currentSlug.isNotEmpty && entry.slug == currentSlug;
    final disabledSelectionReason = !isCurrent && _isCardioExcluded(entry)
        ? _cardioExcludedReason
        : null;
    final selected = await Navigator.of(context).push<ExerciseCatalogEntry>(
      MaterialPageRoute(
        builder: (_) => ExerciseDetailScreen(
          entry: entry,
          isCurrent: isCurrent,
          selectionMode: widget.selectionMode,
          selectionLabel: _isReplacing ? '换成这个动作' : '添加这个动作',
          disabledSelectionReason: disabledSelectionReason,
          store: _store,
        ),
      ),
    );
    if (selected != null &&
        !_isCardioExcluded(selected) &&
        mounted &&
        _isAccountSessionActive) {
      Navigator.pop(context, selected);
    }
  }
}

class ExerciseDetailScreen extends StatefulWidget {
  const ExerciseDetailScreen({
    super.key,
    required this.entry,
    this.isCurrent = false,
    this.selectionMode = false,
    this.selectionLabel,
    this.disabledSelectionReason,
    this.store,
    this.closeLabel,
  });

  final ExerciseCatalogEntry entry;
  final bool isCurrent;
  final bool selectionMode;
  final String? selectionLabel;
  final String? disabledSelectionReason;
  final FitRelayStore? store;
  final String? closeLabel;

  @override
  State<ExerciseDetailScreen> createState() => _ExerciseDetailScreenState();
}

class _ExerciseDetailScreenState extends State<ExerciseDetailScreen> {
  late final FitRelayStore _store = widget.store ?? FitRelayStore();
  // Guard preference and preset writes against cross-account session switches.
  final int _accountEpoch = AccountPreferences.currentEpoch;
  ExercisePreferences _prefs = const ExercisePreferences();
  ExerciseTrainingPreset? _preset;
  ExerciseCapability? _capability;

  bool get _isAccountSessionActive =>
      _accountEpoch == AccountPreferences.currentEpoch;

  @override
  void initState() {
    super.initState();
    FitRelayStore.revision.addListener(_loadPrefs);
    unawaited(_loadPrefs());
  }

  @override
  void dispose() {
    FitRelayStore.revision.removeListener(_loadPrefs);
    super.dispose();
  }

  Future<void> _loadPrefs() async {
    if (!_isAccountSessionActive) return;
    final results = await Future.wait([
      _store.loadExercisePreferences(),
      _store.loadExercisePresets(),
      _store.loadCapabilities(),
    ]);
    if (!mounted || !_isAccountSessionActive) return;
    final presets = results[1] as Map<String, ExerciseTrainingPreset>;
    final caps = results[2] as Map<String, ExerciseCapability>;
    setState(() {
      _prefs = results[0] as ExercisePreferences;
      _preset = presets[widget.entry.slug];
      _capability = caps[widget.entry.slug];
    });
  }

  Future<void> _editPreset() async {
    if (!_isAccountSessionActive) return;
    final entry = widget.entry;
    final displayName = exerciseDisplayNameForEntry(entry);
    final existingPreset = _preset;
    final existingCap = _capability;
    var sets = (existingPreset?.sets ?? defaultStrengthSets).clamp(1, 8);
    var load =
        existingPreset?.loadKg ??
        ((existingCap != null && existingCap.lastLoadKg > 0)
            ? existingCap.lastLoadKg
            : entry.defaultLoadKg);
    var step = load < 20 ? 2.5 : 5.0;
    var restSeconds = (existingPreset?.restSeconds ?? entry.restSeconds).clamp(
      15,
      300,
    );
    var restCustomized = existingPreset?.restSeconds != null;
    const restOptions = <int>[30, 45, 60, 75, 90, 120, 150, 180];

    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.colors.panel,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '常用重量与组数',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: context.colors.text,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '$displayName · 默认 $defaultStrengthSets 组 × ${_defaultSetTargetLabel(entry)}',
                  style: TextStyle(color: context.colors.muted, fontSize: 12),
                ),
                const SizedBox(height: 18),
                _PresetAdjustRow(
                  label: '训练组数',
                  value: '$sets 组',
                  onMinus: () =>
                      setSheetState(() => sets = (sets - 1).clamp(1, 8)),
                  onPlus: () =>
                      setSheetState(() => sets = (sets + 1).clamp(1, 8)),
                ),
                const SizedBox(height: 10),
                _PresetAdjustRow(
                  label: '常用重量',
                  value: '${_fmtPresetWeight(load)} kg',
                  onMinus: () => setSheetState(
                    () => load = (load - step).clamp(0.0, 500.0).toDouble(),
                  ),
                  onPlus: () => setSheetState(
                    () => load = (load + step).clamp(0.0, 500.0).toDouble(),
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  children: [1.0, 2.5, 5.0].map((candidate) {
                    return ChoiceChip(
                      label: Text('步进 ${_fmtPresetWeight(candidate)} kg'),
                      selected: step == candidate,
                      onSelected: (_) => setSheetState(() => step = candidate),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 14),
                Text(
                  '组间休息 · $restSeconds 秒',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: context.colors.text,
                    fontFeatures: AppTextStyles.tabular,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: restOptions.map((candidate) {
                    return ChoiceChip(
                      label: Text('$candidate秒'),
                      selected: restSeconds == candidate,
                      onSelected: (_) => setSheetState(() {
                        restSeconds = candidate;
                        restCustomized = true;
                      }),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    if (existingPreset != null) ...[
                      Expanded(
                        flex: 2,
                        child: OutlinedButton(
                          onPressed: () => Navigator.pop(sheetContext, 'reset'),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size.fromHeight(48),
                          ),
                          child: const Text('恢复默认'),
                        ),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      flex: 3,
                      child: FilledButton(
                        onPressed: () => Navigator.pop(sheetContext, 'save'),
                        style: FilledButton.styleFrom(
                          backgroundColor: context.colors.accent,
                          foregroundColor: context.colors.onAccent,
                          minimumSize: const Size.fromHeight(48),
                        ),
                        child: const Text('保存设定'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || action == null || !_isAccountSessionActive) return;
    if (action == 'reset') {
      await _store.clearExercisePreset(entry.slug);
    } else if (action == 'save') {
      await _store.saveExercisePreset(
        slug: entry.slug,
        loadKg: load,
        sets: sets,
        restSeconds: restCustomized ? restSeconds : null,
      );
    }
    if (!mounted || !_isAccountSessionActive) return;
    await _loadPrefs();
  }

  Future<void> _toggleFrequent() async {
    if (!_isAccountSessionActive) return;
    HapticFeedback.selectionClick();
    final next = await _store.toggleFrequentExercise(widget.entry.slug);
    if (!mounted || !_isAccountSessionActive) return;
    setState(() => _prefs = next);
  }

  Future<void> _toggleDisliked() async {
    if (!_isAccountSessionActive) return;
    HapticFeedback.selectionClick();
    final next = await _store.toggleDislikedExercise(widget.entry.slug);
    if (!mounted || !_isAccountSessionActive) return;
    setState(() => _prefs = next);
    final disliked = next.isDisliked(widget.entry.slug);
    final displayName = exerciseDisplayNameForEntry(widget.entry);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          disliked ? '已标记不喜欢「$displayName」，后续不再为你规划' : '已取消屏蔽「$displayName」',
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => TrainingViewport(
    child: LayoutBuilder(
      builder: (context, bounds) => _details(context, bounds.maxWidth),
    ),
  );

  Widget _details(BuildContext context, double width) {
    final entry = widget.entry;
    final displayName = exerciseDisplayNameForEntry(entry);
    final isCurrent = widget.isCurrent;
    final selectionMode = widget.selectionMode;
    final disabledSelectionReason = selectionMode && !isCurrent
        ? widget.disabledSelectionReason
        : null;
    final selectionLabel = widget.selectionLabel ?? '换成这个动作';
    final isFrequent = _prefs.isFrequent(entry.slug);
    final isDisliked = _prefs.isDisliked(entry.slug);
    final usageCount = _prefs.usageCount(entry.slug);

    final panels = TrainingPanels.resolve(context, width);
    final preferences = Row(
      children: [
        Expanded(
          child: _PreferenceToggleButton(
            icon: isFrequent ? Icons.star_rounded : Icons.star_outline_rounded,
            label: isFrequent
                ? (usageCount > 0 ? '常做 · $usageCount 次' : '已标记常做')
                : '标记常做',
            active: isFrequent,
            activeColor: context.colors.accent,
            activeBackground: context.colors.accentSoft,
            onTap: _toggleFrequent,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _PreferenceToggleButton(
            icon: isDisliked
                ? Icons.block_rounded
                : Icons.not_interested_rounded,
            label: isDisliked ? '已屏蔽 · 不再规划' : '不喜欢',
            active: isDisliked,
            activeColor: context.colors.danger,
            activeBackground: context.colors.danger.withValues(alpha: 0.10),
            onTap: _toggleDisliked,
          ),
        ),
      ],
    );
    final primary = FilledButton(
      onPressed: isCurrent || disabledSelectionReason != null
          ? null
          : () => Navigator.pop(
              context,
              selectionMode && _isAccountSessionActive ? entry : null,
            ),
      style: FilledButton.styleFrom(
        backgroundColor: context.colors.accent,
        foregroundColor: context.colors.onAccent,
      ),
      child: Text(
        isCurrent
            ? '当前正在使用'
            : disabledSelectionReason ??
                  (selectionMode
                      ? selectionLabel
                      : (widget.closeLabel ?? '返回动作库')),
      ),
    );
    final preview = <Widget>[
      if (panels == null)
        AnimatedExercisePreview(entry: entry)
      else
        SizedBox(
          height: (panels.left * .94).clamp(274.0, 470.0),
          child: AnimatedExercisePreview(entry: entry),
        ),
      const SizedBox(height: 16),
      HairlineMetricStrip(
        items: [
          (value: entry.muscle, label: '目标肌群'),
          (value: entry.category.label, label: '类型'),
          (value: entry.libraryEquipment.label, label: '器械'),
          (value: entry.level, label: '难度'),
        ],
        valueFontSize: 14,
        verticalPadding: 10,
      ),
      if (panels == null) ...[const SizedBox(height: 12), preferences],
      if (!isCardioExercise(entry.slug)) ...[
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            border: Border.symmetric(
              horizontal: BorderSide(color: context.colors.line),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '常用重量与组数',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: context.colors.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _presetSummaryLabel(),
                      style: TextStyle(
                        fontSize: 12.5,
                        color:
                            _effectivePresetWeight() > 0 ||
                                _preset?.sets != null
                            ? context.colors.accent
                            : context.colors.muted,
                        fontWeight: FontWeight.w700,
                        fontFeatures: AppTextStyles.tabular,
                      ),
                    ),
                  ],
                ),
              ),
              OutlinedButton(
                onPressed: _editPreset,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('设置', style: TextStyle(fontSize: 12.5)),
              ),
            ],
          ),
        ),
      ],
      const SizedBox(height: 22),
      const EditorialSectionHeader(title: '发力肌群', meta: '深色为主导 · 浅色为协同'),
      const SizedBox(height: 10),
      ExerciseMuscleMapCard(entry: entry),
    ];
    final instructions = <Widget>[
      const EditorialSectionHeader(title: '动作步骤'),
      const SizedBox(height: 8),
      Divider(height: 1, color: context.colors.line),
      for (final (i, step) in entry.displayInstructions.indexed) ...[
        if (i > 0) Divider(height: 1, color: context.colors.line),
        _Instruction(index: i + 1, text: step),
      ],
      Divider(height: 1, color: context.colors.line),
      const SizedBox(height: 16),
      Container(
        padding: const EdgeInsets.only(left: 12, top: 2, bottom: 2),
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(color: context.colors.accent, width: 2.5),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '发力提示',
              style: TextStyle(
                color: context.colors.accent,
                fontSize: 12,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              entry.cue,
              style: TextStyle(
                color: context.colors.text,
                fontSize: 14,
                height: 1.55,
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 16),
      Text(
        '动作资料来自 exercises-dataset（MIT），示范动图 © Gym visual（gymvisual.com）。身体不适时请停止动作并咨询专业人士。',
        style: TextStyle(
          color: context.colors.muted,
          fontSize: 11,
          height: 1.5,
        ),
      ),
    ];
    Widget area(List<Widget> children) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
    final hinge = panels != null && panels.hinged;
    return Scaffold(
      appBar: AppBar(
        centerTitle: hinge ? false : null,
        title: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: hinge ? panels.left - 80 : double.infinity,
          ),
          child: Text(
            displayName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: panels == null
              ? const EdgeInsets.fromLTRB(20, 8, 20, 110)
              : const EdgeInsets.only(top: 16, bottom: 32),
          children: panels == null
              ? [...preview, const SizedBox(height: 22), ...instructions]
              : [
                  panels.layout(
                    context,
                    key: const ValueKey('library_wide_demo'),
                    alignment: CrossAxisAlignment.start,
                    first: area(preview),
                    second: area(instructions),
                  ),
                ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Container(
          padding: EdgeInsets.fromLTRB(
            panels == null ? 20 : 0,
            12,
            panels == null ? 20 : 0,
            14,
          ),
          decoration: BoxDecoration(
            color: context.colors.background,
            border: Border(top: BorderSide(color: context.colors.line)),
          ),
          child: panels == null
              ? primary
              : panels.layout(
                  context,
                  alignment: CrossAxisAlignment.center,
                  first: area([preferences]),
                  second: area([primary]),
                ),
        ),
      ),
    );
  }

  double _effectivePresetWeight() {
    if (_preset?.loadKg != null) return _preset!.loadKg!;
    if (_capability != null && _capability!.lastLoadKg > 0) {
      return _capability!.lastLoadKg;
    }
    return 0.0;
  }

  String _presetSummaryLabel() {
    final sets = _preset?.sets ?? defaultStrengthSets;
    final weight = _effectivePresetWeight();
    final weightText = weight > 0 ? '${_fmtPresetWeight(weight)} kg' : '未设重量';
    final restText = _preset?.restSeconds != null
        ? ' · 休 ${_preset!.restSeconds} 秒'
        : '';
    return '$weightText · $sets 组 × ${_defaultSetTargetLabel(widget.entry)}$restText';
  }
}

String _defaultSetTargetLabel(ExerciseCatalogEntry entry) {
  final holdSeconds = entry.defaultHoldDurationSeconds;
  return holdSeconds != null
      ? formatSetDuration(holdSeconds)
      : '$defaultStrengthReps 次';
}

String _fmtPresetWeight(double value) =>
    value % 1 == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);

class _PresetAdjustRow extends StatelessWidget {
  const _PresetAdjustRow({
    required this.label,
    required this.value,
    required this.onMinus,
    required this.onPlus,
  });

  final String label;
  final String value;
  final VoidCallback onMinus;
  final VoidCallback onPlus;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
    decoration: BoxDecoration(
      color: context.colors.panelSoft,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        IconButton(onPressed: onMinus, icon: const Icon(Icons.remove)),
        SizedBox(
          width: 78,
          child: Text(
            value,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              fontFeatures: AppTextStyles.tabular,
            ),
          ),
        ),
        IconButton(onPressed: onPlus, icon: const Icon(Icons.add)),
      ],
    ),
  );
}

class _PreferenceToggleButton extends StatelessWidget {
  const _PreferenceToggleButton({
    required this.icon,
    required this.label,
    required this.active,
    required this.activeColor,
    required this.activeBackground,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final Color activeColor;
  final Color activeBackground;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: active ? activeBackground : Colors.transparent,
    borderRadius: BorderRadius.circular(8),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: 42,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: active ? activeColor : context.colors.line),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 16,
              color: active ? activeColor : context.colors.muted,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                  color: active ? activeColor : context.colors.text,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class AnimatedExercisePreview extends StatefulWidget {
  const AnimatedExercisePreview({super.key, required this.entry});

  final ExerciseCatalogEntry entry;

  @override
  State<AnimatedExercisePreview> createState() =>
      _AnimatedExercisePreviewState();
}

class _AnimatedExercisePreviewState extends State<AnimatedExercisePreview> {
  static const _frameHoldDuration = Duration(milliseconds: 1700);
  static const _transitionDuration = Duration(milliseconds: 320);
  static const _reverseTransitionDuration = Duration(milliseconds: 220);

  int _frame = 0;
  Timer? _timer;
  bool _pausedByUser = false;
  bool _manualPlayInReducedMotion = false;
  bool _reduceMotion = false;
  int? _cacheWidth;

  bool get _isLoopAnim => widget.entry.hasLoopAnimation;

  bool get _isLoopPlaying {
    if (!_isLoopAnim) return false;
    if (_reduceMotion) return _manualPlayInReducedMotion;
    return !_pausedByUser;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final physicalWidth =
        (MediaQuery.sizeOf(context).width *
                MediaQuery.devicePixelRatioOf(context))
            .round();
    final cacheWidth = physicalWidth > 0 ? physicalWidth : null;
    final needsPreparation = _cacheWidth != cacheWidth;
    _reduceMotion = reduceMotion;
    _cacheWidth = cacheWidth;
    if (needsPreparation) {
      _prepareFrames(cacheWidth);
    }
    _syncTimer();
  }

  @override
  void didUpdateWidget(covariant AnimatedExercisePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.slug == widget.entry.slug) return;
    _timer?.cancel();
    _frame = 0;
    _pausedByUser = false;
    _manualPlayInReducedMotion = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _prepareFrames(_cacheWidth);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _prepareFrames(int? cacheWidth) async {
    final entry = widget.entry;
    if (entry.hasLoopAnimation) {
      try {
        await precacheImage(
          exerciseImageProvider(entry.thumbnailAsset),
          context,
          onError: (_, _) {},
        );
      } on Object {
        // The image widget below owns the visible recovery state.
      }
      return;
    }
    await Future.wait(
      entry.images.map((path) async {
        try {
          await precacheImage(
            exerciseImageProvider(path, cacheWidth: cacheWidth),
            context,
            onError: (_, _) {},
          );
        } on Object {
          // The image widget below owns the visible recovery state.
        }
      }),
    );
    if (!mounted || entry.slug != widget.entry.slug) return;
  }

  void _syncTimer() {
    _timer?.cancel();
    _timer = null;
    if (_isLoopAnim ||
        _reduceMotion ||
        _pausedByUser ||
        widget.entry.images.length < 2) {
      return;
    }
    _timer = Timer.periodic(_frameHoldDuration, (_) => _showNextFrame());
  }

  void _showNextFrame() {
    if (!mounted || widget.entry.images.length < 2) return;
    setState(() => _frame = (_frame + 1) % widget.entry.images.length);
  }

  void _showFrame(int frame) {
    if (!mounted || frame == _frame) return;
    setState(() => _frame = frame);
    _syncTimer();
  }

  void _togglePlayback() {
    if (_isLoopAnim) {
      setState(() {
        if (_reduceMotion) {
          _manualPlayInReducedMotion = !_manualPlayInReducedMotion;
        } else {
          _pausedByUser = !_pausedByUser;
        }
      });
      return;
    }
    if (_reduceMotion) return;
    setState(() => _pausedByUser = !_pausedByUser);
    _syncTimer();
  }

  String get _poseLabel {
    if (_isLoopAnim) {
      return _isLoopPlaying ? '动作循环演示中' : '已暂停（静态帧）';
    }
    if (widget.entry.images.length <= 1) return '动作图示';
    if (_frame == 0) return '起始姿势';
    if (_frame == widget.entry.images.length - 1) return '结束姿势';
    return '动作阶段 ${_frame + 1}';
  }

  @override
  Widget build(BuildContext context) {
    final displayName = exerciseDisplayNameForEntry(widget.entry);
    if (_isLoopAnim) {
      final playing = _isLoopPlaying;
      final activePath = playing
          ? widget.entry.animationAsset!
          : widget.entry.thumbnailAsset;
      return Semantics(
        label: '$displayName动作动画演示',
        image: true,
        child: SizedBox(
          height: 264,
          child: ExerciseMediaFrame(
            showModeToggle: true,
            showCornerTicks: true,
            borderRadius: 12,
            overlay: Stack(
              fit: StackFit.expand,
              children: [
                Positioned(
                  left: 10,
                  top: 10,
                  child: _PreviewBadge(label: playing ? '动图演示' : '静态预览'),
                ),
                Positioned(
                  right: 10,
                  bottom: 10,
                  child: Material(
                    color: const Color(0xCC111827),
                    borderRadius: BorderRadius.circular(8),
                    child: IconButton(
                      tooltip: playing ? '暂停播放' : '继续播放',
                      onPressed: _togglePlayback,
                      icon: Icon(
                        playing
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 12,
                  right: 64,
                  bottom: 12,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xCC111827),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: playing
                                ? context.colors.accent
                                : Colors.white38,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _poseLabel,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Text(
                          playing ? 'GIF · 循环' : '点击右下角播放',
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.only(bottom: 34, top: 26),
              child: _ExerciseAssetImage(
                key: ValueKey(
                  '${widget.entry.slug}-${playing ? 'anim' : 'thumb'}',
                ),
                path: activePath,
                semanticLabel: '$displayName动作演示',
                cacheWidth: null,
                fit: BoxFit.contain,
                compact: false,
                excludeFromSemantics: true,
              ),
            ),
          ),
        ),
      );
    }

    return Semantics(
      label: '$displayName动作演示，第 ${_frame + 1} 帧',
      image: true,
      child: Container(
        height: 256,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: context.colors.cardBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            AnimatedSwitcher(
              duration: _reduceMotion ? Duration.zero : _transitionDuration,
              reverseDuration: _reduceMotion
                  ? Duration.zero
                  : _reverseTransitionDuration,
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              layoutBuilder: (currentChild, previousChildren) => Stack(
                fit: StackFit.expand,
                children: [...previousChildren, ?currentChild],
              ),
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: ScaleTransition(
                  scale: Tween<double>(begin: 1.012, end: 1).animate(animation),
                  child: child,
                ),
              ),
              child: _ExerciseAssetImage(
                key: ValueKey('${widget.entry.slug}-$_frame'),
                path: widget.entry.images[_frame],
                semanticLabel: '$displayName$_poseLabel',
                cacheWidth: _cacheWidth,
                fit: BoxFit.contain,
                compact: false,
                excludeFromSemantics: true,
              ),
            ),
            Positioned(
              left: 12,
              top: 12,
              child: _PreviewBadge(
                label: widget.entry.images.length > 1 ? '双阶段演示' : '动作图示',
              ),
            ),
            if (widget.entry.images.length > 1)
              Positioned(
                right: 10,
                top: 10,
                child: Material(
                  color: const Color(0xCC111827),
                  borderRadius: BorderRadius.circular(6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!_reduceMotion)
                        IconButton(
                          tooltip: _pausedByUser ? '继续播放' : '暂停播放',
                          onPressed: _togglePlayback,
                          icon: Icon(
                            _pausedByUser
                                ? Icons.play_arrow_rounded
                                : Icons.pause_rounded,
                            color: Colors.white,
                            size: 20,
                          ),
                        ),
                      IconButton(
                        tooltip: '显示起始姿势',
                        onPressed: _frame == 0 ? null : () => _showFrame(0),
                        color: Colors.white,
                        disabledColor: Colors.white38,
                        icon: const Icon(Icons.first_page_rounded, size: 20),
                      ),
                      IconButton(
                        tooltip: '显示结束姿势',
                        onPressed: _frame == widget.entry.images.length - 1
                            ? null
                            : () => _showFrame(widget.entry.images.length - 1),
                        color: Colors.white,
                        disabledColor: Colors.white38,
                        icon: const Icon(Icons.last_page_rounded, size: 20),
                      ),
                    ],
                  ),
                ),
              ),
            Positioned(
              left: 12,
              right: 12,
              bottom: 12,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xCC111827),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _poseLabel,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    ...List.generate(
                      widget.entry.images.length,
                      (index) => AnimatedContainer(
                        duration: _reduceMotion
                            ? Duration.zero
                            : const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        width: index == _frame ? 18 : 6,
                        height: 4,
                        margin: const EdgeInsets.only(left: 5),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: index == _frame
                              ? context.colors.accent
                              : Colors.white38,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${_frame + 1}/${widget.entry.images.length}',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        fontFeatures: AppTextStyles.tabular,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ExerciseAssetImage extends StatelessWidget {
  const _ExerciseAssetImage({
    super.key,
    required this.path,
    required this.semanticLabel,
    required this.fit,
    required this.compact,
    this.cacheWidth,
    this.excludeFromSemantics = false,
  });

  final String path;
  final String semanticLabel;
  final BoxFit fit;
  final bool compact;
  final int? cacheWidth;
  final bool excludeFromSemantics;

  @override
  Widget build(BuildContext context) => Image(
    image: exerciseImageProvider(path, cacheWidth: cacheWidth),
    fit: fit,
    alignment: Alignment.center,
    gaplessPlayback: true,
    excludeFromSemantics: excludeFromSemantics,
    semanticLabel: excludeFromSemantics ? null : semanticLabel,
    frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
      if (wasSynchronouslyLoaded) return child;
      if (compact) {
        return frame == null
            ? _ExerciseImagePlaceholder(compact: compact)
            : child;
      }
      return AnimatedSwitcher(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 180),
        switchInCurve: Curves.easeOutCubic,
        child: frame == null
            ? _ExerciseImagePlaceholder(
                key: const ValueKey('loading'),
                compact: compact,
              )
            : KeyedSubtree(key: const ValueKey('loaded'), child: child),
      );
    },
    errorBuilder: (_, _, _) => _ExerciseImageFallback(compact: compact),
  );
}

class _ExerciseImagePlaceholder extends StatelessWidget {
  const _ExerciseImagePlaceholder({super.key, required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: context.colors.panelSoft,
    child: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.photo_size_select_actual_outlined,
            size: compact ? 22 : 34,
            color: context.colors.muted.withValues(alpha: 0.55),
          ),
          if (!compact) ...[
            const SizedBox(height: 8),
            Text(
              '正在准备示范',
              style: TextStyle(
                color: context.colors.muted,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ],
      ),
    ),
  );
}

class _ExerciseImageFallback extends StatelessWidget {
  const _ExerciseImageFallback({required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: context.colors.panelSoft,
    child: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.image_not_supported_rounded,
            size: compact ? 23 : 38,
            color: context.colors.muted,
          ),
          SizedBox(height: compact ? 3 : 8),
          Text(
            compact ? '暂无封面' : '示范图暂不可用',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: context.colors.muted,
              fontSize: compact ? 9 : 13,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    ),
  );
}

class _PreviewBadge extends StatelessWidget {
  const _PreviewBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    decoration: BoxDecoration(
      color: const Color(0xCC111827),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      label,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 11,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

class _ExerciseCard extends StatelessWidget {
  const _ExerciseCard({
    required this.poster,
    required this.entry,
    required this.selected,
    required this.isFrequent,
    required this.usageCount,
    required this.isDisliked,
    this.preset,
    this.capability,
    this.disabledReason,
    required this.onTap,
    required this.onSelect,
  });

  final ExerciseCatalogEntry entry;
  final bool poster;
  final bool selected;
  final bool isFrequent;
  final int usageCount;
  final bool isDisliked;
  final ExerciseTrainingPreset? preset;
  final ExerciseCapability? capability;
  final String? disabledReason;
  final VoidCallback onTap;
  final VoidCallback? onSelect;

  @override
  Widget build(BuildContext context) {
    final displayName = exerciseDisplayNameForEntry(entry);
    final effectiveDisabledReason = selected ? null : disabledReason;
    final action = onSelect != null
        ? IconButton(
            tooltip: selected ? '当前动作' : '选择 $displayName',
            onPressed: selected ? null : onSelect,
            icon: Icon(
              selected
                  ? Icons.check_circle_rounded
                  : Icons.add_circle_outline_rounded,
              color: selected
                  ? context.colors.accent
                  : poster
                  ? Colors.white
                  : context.colors.text,
            ),
          )
        : effectiveDisabledReason != null
        ? Tooltip(
            message: '$displayName不可添加：$effectiveDisabledReason',
            excludeFromSemantics: true,
            child: Semantics(
              container: true,
              label: '$displayName不可添加：$effectiveDisabledReason',
              child: SizedBox(
                width: 48,
                height: 48,
                child: Center(
                  child: Icon(
                    Icons.block_rounded,
                    color: poster ? Colors.white70 : context.colors.muted,
                    size: 22,
                  ),
                ),
              ),
            ),
          )
        : null;
    if (poster) {
      final chip = isDisliked
          ? '已屏蔽'
          : isFrequent
          ? (usageCount > 0 ? '常做 · $usageCount次' : '常做')
          : null;
      return InkWell(
        key: ValueKey('library_photo_${entry.sourceId}'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: AspectRatio(
                aspectRatio: .96,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _ExerciseAssetImage(
                      key: ValueKey(entry.sourceId),
                      path: entry.coverAsset,
                      semanticLabel: '$displayName动作封面',
                      fit: BoxFit.cover,
                      compact: true,
                    ),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Color(0xED000000)],
                          stops: [.34, 1],
                        ),
                      ),
                    ),
                    if (action != null)
                      Positioned(
                        top: 4,
                        right: 4,
                        child: Material(
                          shape: const CircleBorder(),
                          color: Colors.black54,
                          child: action,
                        ),
                      ),
                    if (chip != null)
                      Positioned(
                        top: 12,
                        left: 10,
                        right: action != null ? 48 : 10,
                        child: Align(
                          alignment: Alignment.topLeft,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: _PreviewBadge(label: chip),
                          ),
                        ),
                      ),
                    Positioned(
                      left: 12,
                      right: 12,
                      bottom: 11,
                      child: Text(
                        displayName,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          height: 1.18,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    if (selected)
                      IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: context.colors.accent,
                              width: 2,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 7),
            Text(
              '${entry.libraryEquipment.label} · ${entry.category.label} · ${entry.level}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: context.colors.muted, fontSize: 12),
            ),
            const SizedBox(height: 3),
            Text(
              _metaLabel(),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: context.colors.textSecondary,
                fontFeatures: AppTextStyles.tabular,
              ),
            ),
          ],
        ),
      );
    }
    final thumbnailCacheWidth = (96 * MediaQuery.devicePixelRatioOf(context))
        .round();
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.fromLTRB(selected ? 10 : 0, 12, 0, 12),
        decoration: BoxDecoration(
          color: selected ? context.colors.accentSoft : Colors.transparent,
          border: selected
              ? Border(left: BorderSide(color: context.colors.accent, width: 3))
              : null,
        ),
        child: Row(
          children: [
            SizedBox(
              width: 66,
              height: 66,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: _ExerciseAssetImage(
                  key: ValueKey(entry.sourceId),
                  path: entry.coverAsset,
                  semanticLabel: '$displayName动作封面',
                  cacheWidth: thumbnailCacheWidth,
                  fit: BoxFit.cover,
                  compact: true,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: isDisliked
                                ? context.colors.muted
                                : context.colors.text,
                            letterSpacing: -0.2,
                          ),
                        ),
                      ),
                      if (isDisliked) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: context.colors.danger.withValues(
                              alpha: 0.10,
                            ),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            '已屏蔽',
                            style: TextStyle(
                              color: context.colors.danger,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ] else if (isFrequent) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: context.colors.accentSoft,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            usageCount > 0 ? '常做 · $usageCount次' : '常做',
                            style: TextStyle(
                              color: context.colors.accent,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              fontFeatures: AppTextStyles.tabular,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${entry.libraryEquipment.label} · ${entry.category.label} · ${entry.level}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: context.colors.muted, fontSize: 12),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _metaLabel(),
                    style: TextStyle(
                      color: context.colors.accent,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      fontFeatures: AppTextStyles.tabular,
                    ),
                  ),
                ],
              ),
            ),
            action ??
                Icon(Icons.chevron_right_rounded, color: context.colors.muted),
          ],
        ),
      ),
    );
  }

  String _metaLabel() {
    final isCardio =
        entry.category == ExerciseCategory.cardio || entry.muscle == '有氧';
    if (isCardio) {
      return '有氧训练 · 按时长记录';
    }
    final sets = preset?.sets ?? defaultStrengthSets;
    final targetText = _defaultSetTargetLabel(entry);
    final weight = (preset?.loadKg != null && preset!.loadKg! > 0)
        ? preset!.loadKg!
        : (capability != null && capability!.lastLoadKg > 0
              ? capability!.lastLoadKg
              : 0.0);
    if (weight > 0) {
      return '${_fmtPresetWeight(weight)} kg · $sets 组 × $targetText';
    }
    return '$sets 组 × $targetText · 休 ${entry.restSeconds} 秒';
  }
}

class _Instruction extends StatelessWidget {
  const _Instruction({required this.index, required this.text});

  final int index;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 24,
          height: 24,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: context.colors.accentSoft,
            shape: BoxShape.circle,
          ),
          child: Text(
            '$index',
            style: TextStyle(
              color: context.colors.accent,
              fontSize: 12,
              fontWeight: FontWeight.w800,
              fontFeatures: AppTextStyles.tabular,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              height: 1.55,
              fontSize: 14,
              color: context.colors.text,
            ),
          ),
        ),
      ],
    ),
  );
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: EdgeInsets.all(30),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '暂时没有匹配动作',
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
          ),
          SizedBox(height: 6),
          Text('换个关键词或清除器械筛选试试', style: TextStyle(color: context.colors.muted)),
        ],
      ),
    ),
  );
}
