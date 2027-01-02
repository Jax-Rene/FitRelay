import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/coach_chat.dart';
import '../models/coach_memory.dart';
import '../models/course_pack.dart';
import '../models/exercise_catalog.dart';
import '../models/exercise_preferences.dart';
import '../models/exercise_preset.dart';
import '../models/training_intent.dart';
import '../models/training_time_zone.dart';
import '../models/user_profile.dart';
import '../models/workout_plan.dart';
import '../models/workout_record.dart';
import 'account_preferences.dart';
import 'coach_learning.dart';
import 'training_remote_sync.dart';
import 'training_time_zone_service.dart';

class FitRelayStore {
  FitRelayStore({this._remoteSync});

  static final ValueNotifier<int> revision = ValueNotifier<int>(0);
  static const _memoriesKey = 'coach_memories_v1';
  static const _hiddenInsightsKey = 'hidden_coach_insights_v1';
  static const _lastIntentKey = 'last_training_intent_v1';
  static const _activeSessionKey = 'active_workout_session_v1';
  static const _capabilitiesKey = 'exercise_capabilities_v1';
  static const _muscleStatesKey = 'muscle_states_v1';
  static const _recordsKey = 'workout_records_v1';
  static const _exercisePrefsKey = 'exercise_preferences_v1';
  static const _exercisePresetsKey = 'exercise_presets_v1';
  static const _coursePacksKey = 'workout_course_packs_v1';
  static const _dirtyCoursePacksKey = 'dirty_course_packs_v1';
  static const _deletedCoursePacksKey = 'deleted_course_packs_v1';
  static const _dirtyPresetsKey = 'dirty_exercise_presets_v1';
  static const _deletedPresetsKey = 'deleted_exercise_presets_v1';
  static const _syncBootstrappedKey = 'server_sync_v1_bootstrapped';
  static const _restTickSoundEnabledKey = 'rest_tick_sound_enabled_v1';
  static const _coachGreetingCacheKey = 'coach_greeting_cache_v1';
  static const _chatMessagesKey = 'kimo_chat_messages_v1';
  static const _dirtyMemoriesKey = 'dirty_coach_memories_v1';
  static const _deletedMemoriesKey = 'deleted_coach_memories_v1';
  static const _todayCachedPlanKey = 'today_cached_plan_v1';
  static const weatherSyncEnabledKey = 'weather_sync_enabled_v1';
  static const environmentCacheKeys = [
    'environment_location',
    'environment_weather',
    'environment_humidity',
    'environment_updated_at_ms',
  ];
  static const healthCloudSharingEnabledKey = 'health_cloud_sharing_enabled_v1';
  static const _promptedUpdateCodeKey = 'prompted_update_version_code_v1';

  final WorkoutHistoryStore _historyStore = WorkoutHistoryStore();
  TrainingRemoteSync? _remoteSync;
  final Map<String, Timer> _presetSyncTimers = {};
  final Map<String, AccountPreferences> _presetSyncScopes = {};
  final ValueNotifier<bool> lastSyncSucceeded = ValueNotifier<bool>(false);
  bool lastMutationSynced = false;
  int? _activeSyncRunId;
  int _syncRunSeq = 0;

  bool get hasRemoteSync => _remoteSync != null;
  bool get isSyncing => _activeSyncRunId != null;

  void attachRemoteSync(TrainingRemoteSync? sync) {
    _remoteSync = sync;
  }

  void cancelPendingSyncTimers() {
    for (final timer in _presetSyncTimers.values) {
      timer.cancel();
    }
    _presetSyncTimers.clear();
    _presetSyncScopes.clear();
  }

  /// Cancels pending timers and invalidates any in-flight sync run on account
  /// switch or logout without deleting persisted per-account data.
  void handleAccountSwitch() {
    cancelPendingSyncTimers();
    _activeSyncRunId = null;
    lastSyncSucceeded.value = false;
    lastMutationSynced = false;
    revision.value++;
  }

  Set<String> _readStringSet(AccountPreferences prefs, String key) =>
      (prefs.getStringList(key) ?? const []).toSet();

  Future<void> _writeStringSet(
    AccountPreferences prefs,
    String key,
    Set<String> values,
  ) async {
    if (!prefs.isStillActive()) return;
    if (values.isEmpty) {
      await prefs.remove(key);
    } else {
      final list = values.toList()..sort();
      await prefs.setStringList(key, list);
    }
  }

  Future<UserProfile> loadProfile() async {
    final prefs = await AccountPreferences.resolve();
    final birthdayMs = prefs.getInt('profile_birthday_ms');
    final note = prefs.getString('profile_note')?.trim();
    return UserProfile(
      sex: prefs.getString('profile_sex') ?? '男',
      birthday: birthdayMs != null
          ? DateTime.fromMillisecondsSinceEpoch(birthdayMs)
          : DateTime(1995, 7, 12),
      heightCm: prefs.getInt('profile_height_cm') ?? 175,
      weightKg: prefs.getInt('profile_weight_kg') ?? 70,
      experience: prefs.getString('profile_experience') ?? '练过一阵',
      limitation: prefs.getString('profile_limitation') ?? '暂无',
      defaultEnvironment: prefs.getString('profile_environment') ?? '商业健身房',
      coachingTone: prefs.getString('profile_coaching_tone') ?? '温和具体',
      spokenIntroduction: (note == null || note.isEmpty) ? null : note,
    );
  }

  static String _normalizeLimitation(String? value) {
    final trimmed = value?.trim() ?? '';
    return trimmed.isEmpty ? '暂无' : trimmed;
  }

  static String _normalizeEnvironment(String? value) {
    final trimmed = value?.trim() ?? '';
    return trimmed.isEmpty ? '商业健身房' : trimmed;
  }

  static Set<String> _confirmedConstraintContents(
    Iterable<CoachMemory> memories,
  ) => {
    for (final m in memories)
      if (m.type == MemoryType.constraint &&
          m.status == 'confirmed' &&
          m.content.trim().isNotEmpty)
        m.content.trim(),
  };

  // Match the effective set without keeping a second copy of private notes.
  String? _constraintCacheKey(AccountPreferences prefs) {
    final values = _confirmedConstraintContents(_loadMemoriesFrom(prefs));
    if (values.isEmpty) return null;
    return sha256
        .convert(utf8.encode(jsonEncode(values.toList()..sort())))
        .toString();
  }

  Future<void> _invalidateTodayPlanIfConstraintsChanged(
    AccountPreferences prefs,
    Iterable<CoachMemory> previous,
    Iterable<CoachMemory> next, [
    SharedPreferences? rawPrefs,
  ]) async {
    if (setEquals(
      _confirmedConstraintContents(previous),
      _confirmedConstraintContents(next),
    )) {
      return;
    }
    if (!prefs.isStillActive(rawPrefs)) return;
    await prefs.remove(_todayCachedPlanKey);
  }

  Future<void> saveProfile(UserProfile profile) async {
    final startEpoch = AccountPreferences.currentEpoch;
    final rawPrefs = await SharedPreferences.getInstance();
    if (startEpoch != AccountPreferences.currentEpoch) return;
    final prefs = await AccountPreferences.resolve(rawPrefs);
    if (!prefs.canWrite || !prefs.isStillActive(rawPrefs)) return;
    final limitationChanged =
        _normalizeLimitation(prefs.getString('profile_limitation')) !=
        _normalizeLimitation(profile.limitation);
    final environmentChanged =
        _normalizeEnvironment(prefs.getString('profile_environment')) !=
        _normalizeEnvironment(profile.defaultEnvironment);
    final results = await Future.wait([
      prefs.setString('profile_sex', profile.sex),
      prefs.setInt(
        'profile_birthday_ms',
        profile.birthday.millisecondsSinceEpoch,
      ),
      prefs.setInt('profile_height_cm', profile.heightCm),
      prefs.setInt('profile_weight_kg', profile.weightKg),
      prefs.setString('profile_experience', profile.experience),
      prefs.setString('profile_limitation', profile.limitation),
      prefs.setString('profile_environment', profile.defaultEnvironment),
      prefs.setString('profile_coaching_tone', profile.coachingTone),
      prefs.setString('profile_note', profile.spokenIntroduction ?? ''),
    ]);
    if (results.any((saved) => !saved) ||
        startEpoch != AccountPreferences.currentEpoch ||
        !prefs.isStillActive(rawPrefs)) {
      return;
    }
    if (limitationChanged || environmentChanged) {
      await prefs.remove(_todayCachedPlanKey);
    }
    if (startEpoch != AccountPreferences.currentEpoch ||
        !prefs.isStillActive(rawPrefs)) {
      return;
    }
    revision.value++;
  }

  List<CoachMemory> _loadMemoriesFrom(AccountPreferences prefs) {
    final result = <CoachMemory>[];
    for (final raw in prefs.getStringList(_memoriesKey) ?? const []) {
      try {
        result.add(
          CoachMemory.fromJson(jsonDecode(raw) as Map<String, dynamic>),
        );
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    result.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return result;
  }

  Future<List<CoachMemory>> loadMemories() async {
    final prefs = await AccountPreferences.resolve();
    return _loadMemoriesFrom(prefs);
  }

  Future<List<CoachMemory>> confirmedMemories() async {
    final all = await loadMemories();
    return all.where((item) => item.status == 'confirmed').toList();
  }

  Future<CoachInsights> loadCoachInsights({DateTime? now}) async {
    final prefs = await AccountPreferences.resolve();
    if (!prefs.isStillActive()) return const CoachInsights();
    final records = await _historyStore.load(accountPrefs: prefs);
    if (!prefs.isStillActive()) return const CoachInsights();
    final hidden = _readStringSet(prefs, _hiddenInsightsKey);
    final observations = [
      ...conversationInsights(
        _loadChatMessagesFrom(prefs),
        _loadMemoriesFrom(prefs),
      ),
      ...trainingInsights(
        records,
        now: now ?? clock.now(),
        zone: prefs.trainingTimeZone,
      ),
    ];
    return CoachInsights(
      items: observations.where((item) => !hidden.contains(item.id)).toList(),
      hasHidden: hidden.isNotEmpty,
    );
  }

  /// Only identifiers are stored. Passing null restores previously hidden insights.
  Future<void> hideCoachInsight(String? id) async {
    final epoch = AccountPreferences.currentEpoch;
    final prefs = await AccountPreferences.resolve();
    if (epoch != AccountPreferences.currentEpoch ||
        !prefs.canWrite ||
        !prefs.isStillActive()) {
      return;
    }
    final ids = _readStringSet(prefs, _hiddenInsightsKey);
    if (id != null) {
      ids.add(id);
    } else {
      ids.clear();
    }
    await _writeStringSet(prefs, _hiddenInsightsKey, ids);
    if (prefs.isStillActive()) revision.value++;
  }

  Future<void> saveMemory(CoachMemory memory) async {
    final epoch = AccountPreferences.currentEpoch;
    final rawPrefs = await SharedPreferences.getInstance();
    final prefs = await AccountPreferences.resolve(rawPrefs);
    if (epoch != AccountPreferences.currentEpoch ||
        !prefs.canWrite ||
        !prefs.isStillActive(rawPrefs)) {
      return;
    }
    final current = _loadMemoriesFrom(prefs);
    final nextMemories = [
      memory,
      ...current.where((item) => item.id != memory.id),
    ];
    final saved = await prefs.setStringList(
      _memoriesKey,
      nextMemories.map((item) => jsonEncode(item.toJson())).toList(),
    );
    if (!saved || !prefs.isStillActive(rawPrefs)) return;
    await _invalidateTodayPlanIfConstraintsChanged(
      prefs,
      current,
      nextMemories,
      rawPrefs,
    );

    final deleted = _readStringSet(prefs, _deletedMemoriesKey);
    deleted.remove(memory.id);
    await _writeStringSet(prefs, _deletedMemoriesKey, deleted);

    final dirty = _readStringSet(prefs, _dirtyMemoriesKey);
    dirty.add(memory.id);
    await _writeStringSet(prefs, _dirtyMemoriesKey, dirty);
    if (!prefs.isStillActive(rawPrefs)) return;
    revision.value++;

    final remote = _remoteSync;
    if (remote is CoachRemoteSync && prefs.canSync) {
      final coachRemote = remote as CoachRemoteSync;
      unawaited(() async {
        try {
          if (!prefs.isStillActive(rawPrefs)) return;
          await coachRemote.upsertCoachMemory(memory);
          if (!prefs.isStillActive(rawPrefs)) return;
          await _markMemoriesSynced(prefs, [memory]);
        } catch (_) {
          // Keep marked dirty for retry on next sync.
        }
      }());
    }
  }

  // Only clear pending writes for the exact revisions acknowledged. An
  // edit made while the request was in flight still needs to be sent.
  Future<void> _markMemoriesSynced(
    AccountPreferences prefs,
    Iterable<CoachMemory> acknowledged,
  ) async {
    if (!prefs.canWrite || !prefs.isStillActive()) return;
    final dirty = _readStringSet(prefs, _dirtyMemoriesKey);
    if (dirty.isEmpty) return;
    final saved = {for (final m in acknowledged) m.id: m};
    final count = dirty.length;
    for (final m in _loadMemoriesFrom(prefs)) {
      final remote = saved[m.id];
      if (remote != null &&
          remote.updatedAtMs == m.updatedAtMs &&
          remote.content == m.content &&
          remote.type == m.type &&
          remote.source == m.source &&
          remote.status == m.status) {
        dirty.remove(m.id);
      }
    }
    if (dirty.length != count) {
      await _writeStringSet(prefs, _dirtyMemoriesKey, dirty);
    }
  }

  Future<void> deleteMemory(String id) async {
    final epoch = AccountPreferences.currentEpoch;
    final rawPrefs = await SharedPreferences.getInstance();
    final prefs = await AccountPreferences.resolve(rawPrefs);
    if (epoch != AccountPreferences.currentEpoch ||
        !prefs.canWrite ||
        !prefs.isStillActive(rawPrefs)) {
      return;
    }
    final current = _loadMemoriesFrom(prefs);
    final remaining = current.where((item) => item.id != id).toList();
    final saved = await prefs.setStringList(
      _memoriesKey,
      remaining.map((item) => jsonEncode(item.toJson())).toList(),
    );
    if (!saved || !prefs.isStillActive(rawPrefs)) return;
    await _invalidateTodayPlanIfConstraintsChanged(
      prefs,
      current,
      remaining,
      rawPrefs,
    );

    final dirty = _readStringSet(prefs, _dirtyMemoriesKey);
    dirty.remove(id);
    await _writeStringSet(prefs, _dirtyMemoriesKey, dirty);

    final deleted = _readStringSet(prefs, _deletedMemoriesKey);
    deleted.add(id);
    await _writeStringSet(prefs, _deletedMemoriesKey, deleted);
    if (!prefs.isStillActive(rawPrefs)) return;
    revision.value++;

    final remote = _remoteSync;
    if (remote is CoachRemoteSync && prefs.canSync) {
      final coachRemote = remote as CoachRemoteSync;
      unawaited(() async {
        try {
          if (!prefs.isStillActive(rawPrefs)) return;
          await coachRemote.deleteCoachMemory(id);
          if (!prefs.isStillActive(rawPrefs)) return;
          final nextDeleted = _readStringSet(prefs, _deletedMemoriesKey);
          nextDeleted.remove(id);
          await _writeStringSet(prefs, _deletedMemoriesKey, nextDeleted);
        } catch (_) {
          // Keep marked deleted for retry on next sync.
        }
      }());
    }
  }

  List<CoachChatMessage> _loadChatMessagesFrom(AccountPreferences prefs) {
    final result = <CoachChatMessage>[];
    for (final raw in prefs.getStringList(_chatMessagesKey) ?? const []) {
      try {
        result.add(
          CoachChatMessage.fromJson(jsonDecode(raw) as Map<String, dynamic>),
        );
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    result.sort((a, b) => a.createdAtMs.compareTo(b.createdAtMs));
    return result;
  }

  Future<List<CoachChatMessage>> loadChatMessages() async {
    final prefs = await AccountPreferences.resolve();
    return _loadChatMessagesFrom(prefs);
  }

  Future<void> _saveChatMessagesTo(
    AccountPreferences prefs,
    List<CoachChatMessage> messages,
  ) async {
    if (!prefs.canWrite || !prefs.isStillActive()) return;
    final sorted = [...messages]
      ..sort((a, b) => a.createdAtMs.compareTo(b.createdAtMs));
    final capped = sorted.length > 120
        ? sorted.sublist(sorted.length - 120)
        : sorted;
    await prefs.setStringList(
      _chatMessagesKey,
      capped.map((m) => jsonEncode(m.toJson())).toList(),
    );
    revision.value++;
  }

  Future<void> saveChatMessages(List<CoachChatMessage> messages) async {
    final prefs = await AccountPreferences.resolve();
    await _saveChatMessagesTo(prefs, messages);
  }

  Future<void> _appendChatMessagesTo(
    AccountPreferences prefs,
    List<CoachChatMessage> incoming,
  ) async {
    if (incoming.isEmpty || !prefs.canWrite || !prefs.isStillActive()) return;
    final current = _loadChatMessagesFrom(prefs);
    final byId = <String, CoachChatMessage>{for (final m in current) m.id: m};
    for (final m in incoming) {
      byId[m.id] = m;
    }
    await _saveChatMessagesTo(prefs, byId.values.toList());
  }

  Future<void> appendChatMessages(List<CoachChatMessage> incoming) async {
    if (incoming.isEmpty) return;
    final prefs = await AccountPreferences.resolve();
    await _appendChatMessagesTo(prefs, incoming);
  }

  /// Keep the reply in the account that sent the message, even if the chat
  /// sheet has since closed. A manual change during inference wins.
  Future<void> acceptCoachTurn(
    KimoChatTurnResult result, {
    required int epoch,
    required List<CoachMemory> atSend,
  }) async {
    final prefs = await AccountPreferences.resolve();
    bool active() =>
        epoch == AccountPreferences.currentEpoch &&
        prefs.canWrite &&
        prefs.isStillActive();
    if (!active()) return;
    final before = {for (final m in atSend) m.id: m};
    final current = {for (final m in _loadMemoriesFrom(prefs)) m.id: m};
    bool accept(CoachMemory item) {
      final old = before[item.id];
      final local = current[item.id];
      if (old == null) return local == null || local.content == item.content;
      return local != null &&
          local.content == old.content &&
          local.updatedAtMs == old.updatedAtMs &&
          (local.source == 'chat' || local.content == item.content);
    }

    final updates = result.newMemories.where(accept).toList();
    if (result.source == 'local_fallback') {
      for (final item in updates) {
        if (!active()) return;
        await saveMemory(item);
      }
    } else {
      // The server has already committed its extractions. Echoing them back
      // via saveMemory could race a correction on another device.
      final remote = <String, CoachMemory>{
        for (final m in result.memories.where(accept)) m.id: m,
        for (final m in updates) m.id: m,
      };
      if (remote.isNotEmpty) {
        await _mergeMemoriesFromServerInto(
          prefs,
          remote.values.toList(),
          // An offline memory can be bootstrapped and corrected in this
          // very turn. Do not let the pending original undo the correction.
          revised: {for (final m in updates) m.id},
        );
        if (active()) await _markMemoriesSynced(prefs, remote.values);
      }
    }
    if (!active()) return;
    final reply = result.assistantMessage;
    await _appendChatMessagesTo(prefs, [
      result.userMessage,
      CoachChatMessage(
        id: reply.id,
        role: reply.role,
        content: reply.content,
        mood: reply.mood,
        createdAtMs: reply.createdAtMs,
        extractedMemories: updates,
      ),
    ]);
  }

  Future<void> clearChatMessages({bool syncRemote = true}) async {
    final rawPrefs = await SharedPreferences.getInstance();
    final prefs = await AccountPreferences.resolve(rawPrefs);
    if (!prefs.canWrite || !prefs.isStillActive(rawPrefs)) return;
    await prefs.remove(_chatMessagesKey);
    revision.value++;
    if (syncRemote && prefs.canSync) {
      final remote = _remoteSync;
      if (remote is CoachRemoteSync && prefs.isStillActive(rawPrefs)) {
        try {
          await (remote as CoachRemoteSync).clearCoachChat();
        } catch (_) {}
      }
    }
  }

  static String _normMemContent(String raw) =>
      raw.toLowerCase().replaceAll(RegExp(r'[\s，。！？、；：,.!?;:]+'), '').trim();

  Future<void> _mergeMemoriesFromServerInto(
    AccountPreferences prefs,
    List<CoachMemory> remoteMemories, {
    Set<String> revised = const {},
  }) async {
    if (!prefs.canWrite || !prefs.isStillActive()) return;
    final dirty = _readStringSet(prefs, _dirtyMemoriesKey);
    final deleted = _readStringSet(prefs, _deletedMemoriesKey);
    final local = _loadMemoriesFrom(prefs);

    final byId = <String, CoachMemory>{};
    final seenContents = <String>{};

    for (final m in remoteMemories) {
      if (deleted.contains(m.id)) continue;
      final key = _normMemContent(m.content);
      if (key.isEmpty || seenContents.contains(key)) continue;
      byId[m.id] = m;
      seenContents.add(key);
    }
    for (final m in local) {
      if (deleted.contains(m.id)) continue;
      final incoming = byId[m.id];
      final pending = dirty.contains(m.id) && !revised.contains(m.id);
      if (!pending && incoming != null) {
        if (m.source == 'chat' &&
            incoming.source == 'chat' &&
            m.updatedAtMs > incoming.updatedAtMs &&
            !revised.contains(m.id)) {
          byId[m.id] = m;
        }
        continue;
      }
      final key = _normMemContent(m.content);
      if (pending || (key.isNotEmpty && !seenContents.contains(key))) {
        byId[m.id] = m;
        if (key.isNotEmpty) seenContents.add(key);
      }
    }
    final merged = byId.values.toList()
      ..sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    if (!prefs.isStillActive()) return;
    final saved = await prefs.setStringList(
      _memoriesKey,
      merged.map((m) => jsonEncode(m.toJson())).toList(),
    );
    if (!saved || !prefs.isStillActive()) return;
    await _invalidateTodayPlanIfConstraintsChanged(prefs, local, merged);
    if (!prefs.isStillActive()) return;
    revision.value++;
  }

  Future<void> mergeMemoriesFromServer(List<CoachMemory> remoteMemories) async {
    final prefs = await AccountPreferences.resolve();
    await _mergeMemoriesFromServerInto(prefs, remoteMemories);
  }

  Future<bool> syncCoachDataWithRemote() => _syncCoachDataWithRemote();

  Future<bool> _syncCoachDataWithRemote({
    AccountPreferences? expectedScope,
  }) async {
    final remote = _remoteSync;
    if (remote is! CoachRemoteSync) return false;
    final coachRemote = remote as CoachRemoteSync;
    try {
      final rawPrefs = await SharedPreferences.getInstance();
      final prefs = expectedScope ?? await AccountPreferences.resolve(rawPrefs);
      if (!prefs.canSync || !prefs.isStillActive(rawPrefs)) return false;

      final dirty = _readStringSet(prefs, _dirtyMemoriesKey);
      final deleted = _readStringSet(prefs, _deletedMemoriesKey);
      final localMemories = _loadMemoriesFrom(prefs);

      for (final id in deleted.toList()) {
        if (!prefs.isStillActive(rawPrefs)) return false;
        try {
          await coachRemote.deleteCoachMemory(id);
          if (!prefs.isStillActive(rawPrefs)) return false;
          deleted.remove(id);
        } catch (_) {}
      }
      if (!prefs.isStillActive(rawPrefs)) return false;
      await _writeStringSet(prefs, _deletedMemoriesKey, deleted);

      final localById = {for (final m in localMemories) m.id: m};
      final acknowledged = <CoachMemory>[];
      for (final id in dirty) {
        if (!prefs.isStillActive(rawPrefs)) return false;
        final mem = localById[id];
        if (mem == null) continue;
        try {
          await coachRemote.upsertCoachMemory(mem);
          if (!prefs.isStillActive(rawPrefs)) return false;
          acknowledged.add(mem);
        } catch (_) {}
      }
      if (!prefs.isStillActive(rawPrefs)) return false;
      await _markMemoriesSynced(prefs, acknowledged);

      if (!prefs.isStillActive(rawPrefs)) return false;
      final remoteData = await coachRemote.fetchCoachChat(limit: 60);
      if (!prefs.isStillActive(rawPrefs)) return false;
      await _mergeMemoriesFromServerInto(prefs, remoteData.memories);
      if (!prefs.isStillActive(rawPrefs)) return false;
      if (remoteData.messages.isNotEmpty) {
        await _appendChatMessagesTo(prefs, remoteData.messages);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> seedInitialMemoriesFromProfile(UserProfile profile) async {
    final existing = await loadMemories();
    final now = DateTime.now().millisecondsSinceEpoch;
    bool hasContent(String content) =>
        existing.any((m) => m.content.trim() == content.trim());

    if (profile.limitation.isNotEmpty && profile.limitation != '暂无') {
      final content = '避开容易加重${profile.limitation}负担的动作';
      if (!hasContent(content)) {
        await saveMemory(
          CoachMemory(
            id: 'mem_limit_$now',
            type: MemoryType.constraint,
            content: content,
            source: 'onboarding',
            confidence: 0.95,
            status: 'confirmed',
            createdAtMs: now,
            updatedAtMs: now,
          ),
        );
      }
    }

    final note = profile.spokenIntroduction?.trim() ?? '';
    if (note.isNotEmpty && !hasContent(note)) {
      await saveMemory(
        CoachMemory(
          id: 'mem_note_${now + 1}',
          type: MemoryType.preference,
          content: note,
          source: 'onboarding',
          confidence: 0.85,
          status: 'confirmed',
          createdAtMs: now,
          updatedAtMs: now,
        ),
      );
    }
  }

  Future<TrainingIntent?> loadLastIntent() async {
    final prefs = await AccountPreferences.resolve();
    final raw = prefs.getString(_lastIntentKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return TrainingIntent.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<void> saveLastIntent(TrainingIntent intent) async {
    final prefs = await AccountPreferences.resolve();
    if (!prefs.canWrite || !prefs.isStillActive()) return;
    await prefs.setString(_lastIntentKey, jsonEncode(intent.toJson()));
  }

  Future<ActiveWorkoutSession?> loadActiveSession() async {
    final prefs = await AccountPreferences.resolve();
    final raw = prefs.getString(_activeSessionKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return ActiveWorkoutSession.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<void> saveActiveSession(ActiveWorkoutSession session) async {
    final prefs = await AccountPreferences.resolve();
    if (!prefs.canWrite || !prefs.isStillActive()) return;
    await prefs.setString(_activeSessionKey, jsonEncode(session.toJson()));
  }

  Future<void> clearActiveSession() async {
    final prefs = await AccountPreferences.resolve();
    if (!prefs.canWrite || !prefs.isStillActive()) return;
    await prefs.remove(_activeSessionKey);
    revision.value++;
  }

  Future<TrainingTimeZone> loadTrainingTimeZone() async =>
      (await AccountPreferences.resolve()).trainingTimeZone;

  Future<bool> saveTrainingTimeZone(
    TrainingTimeZone zone, {
    int? expectedEpoch,
  }) async {
    final epoch = expectedEpoch ?? AccountPreferences.currentEpoch;
    final prefs = await AccountPreferences.resolve();
    if (epoch != AccountPreferences.currentEpoch ||
        !prefs.canWrite ||
        !prefs.isStillActive()) {
      return false;
    }
    final id = zone.id;
    const key = AccountPreferences.trainingTimeZoneKey;
    if (prefs.getString(key) == id) return true;
    final saved = id == null
        ? await prefs.remove(key)
        : await prefs.setString(key, id);
    if (!saved || !prefs.isStillActive()) return false;
    await prefs.remove(_coachGreetingCacheKey);
    if (!prefs.isStillActive()) return false;
    revision.value++;
    return true;
  }

  Future<void> saveTodayCachedPlan(WorkoutPlan plan, {DateTime? now}) async {
    final epoch = AccountPreferences.currentEpoch;
    final prefs = await AccountPreferences.resolve();
    if (epoch != AccountPreferences.currentEpoch) return;
    if (!prefs.canWrite || !prefs.isStillActive()) return;
    final day = prefs.trainingTimeZone.stamp(now ?? clock.now());
    final limit = _normalizeLimitation(prefs.getString('profile_limitation'));
    final env = _normalizeEnvironment(prefs.getString('profile_environment'));
    final constraintKey = _constraintCacheKey(prefs);
    final saved = await prefs.setString(
      _todayCachedPlanKey,
      jsonEncode({
        'day': day,
        'limitation': limit,
        'environment': env,
        'constraintKey': ?constraintKey,
        'plan': plan.toJson(),
      }),
    );
    if (!saved || epoch != AccountPreferences.currentEpoch) return;
    if (!prefs.isStillActive()) return;
    revision.value++;
  }

  Future<WorkoutPlan?> loadTodayCachedPlan({DateTime? now}) async {
    final epoch = AccountPreferences.currentEpoch;
    final prefs = await AccountPreferences.resolve();
    if (epoch != AccountPreferences.currentEpoch || !prefs.isStillActive()) {
      return null;
    }
    try {
      final raw = prefs.getString(_todayCachedPlanKey);
      if (raw == null || raw.isEmpty) return null;
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final expectedDay = prefs.trainingTimeZone.stamp(now ?? clock.now());
      if (map['day'] != expectedDay) return null;
      final limit = _normalizeLimitation(prefs.getString('profile_limitation'));
      final cached = map['limitation'];
      // Legacy caches without a limitation tag are only valid when unset.
      if (map.containsKey('limitation') && cached is! String) return null;
      if (_normalizeLimitation(cached as String?) != limit) return null;
      final env = _normalizeEnvironment(prefs.getString('profile_environment'));
      final cachedEnv = map['environment'];
      // Legacy caches without an environment tag are only valid for the default.
      if (map.containsKey('environment') && cachedEnv is! String) return null;
      if (_normalizeEnvironment(cachedEnv as String?) != env) return null;
      // Old plans have no key and are valid only without active constraints.
      if (map['constraintKey'] != _constraintCacheKey(prefs)) return null;
      final planJson = map['plan'];
      if (planJson is! Map<String, dynamic>) return null;
      final plan = WorkoutPlan.fromJson(planJson);
      return plan.exercises.isEmpty ? null : plan;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// A swipe may finish after a sync, account switch or a change of day.
  /// Only remove the exact snapshot the user saw before confirming.
  Future<bool> cancelTodayPlan(WorkoutPlan expected, {DateTime? now}) async {
    final epoch = AccountPreferences.currentEpoch;
    final prefs = await AccountPreferences.resolve();
    if (!prefs.canWrite ||
        !prefs.isStillActive() ||
        epoch != AccountPreferences.currentEpoch) {
      return false;
    }
    final value = prefs.getString(_todayCachedPlanKey);
    if (value == null) return false;
    final plan = await loadTodayCachedPlan(now: now);
    if (plan == null ||
        plan.id != expected.id ||
        jsonEncode(plan.toJson()) != jsonEncode(expected.toJson()) ||
        epoch != AccountPreferences.currentEpoch ||
        !prefs.isStillActive() ||
        !prefs.canWrite ||
        prefs.getString(_todayCachedPlanKey) != value) {
      return false;
    }
    final removed = await prefs.remove(_todayCachedPlanKey);
    if (removed && prefs.isStillActive()) revision.value++;
    return removed;
  }

  Future<void> clearTodayCachedPlan() async {
    final prefs = await AccountPreferences.resolve();
    if (!prefs.canWrite || !prefs.isStillActive()) return;
    await prefs.remove(_todayCachedPlanKey);
    revision.value++;
  }

  Future<bool> loadWeatherSyncEnabled() async {
    final prefs = await AccountPreferences.resolve();
    return prefs.getBool(weatherSyncEnabledKey) ?? false;
  }

  Future<bool> saveWeatherSyncEnabled(
    bool enabled, {
    int? expectedEpoch,
  }) async {
    final startEpoch = expectedEpoch ?? AccountPreferences.currentEpoch;
    bool stale() => startEpoch != AccountPreferences.currentEpoch;
    if (stale()) return false;
    try {
      final rawPrefs = await SharedPreferences.getInstance();
      if (stale()) return false;
      final prefs = await AccountPreferences.resolve(rawPrefs);
      if (stale() || !prefs.canWrite || !prefs.isStillActive(rawPrefs)) {
        return false;
      }
      var saved = false;
      try {
        saved = await prefs.setBool(weatherSyncEnabledKey, enabled);
      } finally {
        if (!saved) await rawPrefs.reload();
      }
      if (!saved || stale() || !prefs.isStillActive(rawPrefs)) return false;
      if (!enabled) {
        // Notify listeners even if removal of one old entry fails. The
        // disabled preference always takes precedence over the cache.
        for (final key in [...environmentCacheKeys, _coachGreetingCacheKey]) {
          try {
            await prefs.remove(key);
          } catch (_) {}
        }
      }
      if (stale() || !prefs.isStillActive(rawPrefs)) return false;
      revision.value++;
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> loadHealthCloudSharingEnabled() async {
    final prefs = await AccountPreferences.resolve();
    return prefs.getBool(healthCloudSharingEnabledKey) == true;
  }

  Future<bool> saveHealthCloudSharingEnabled(
    bool enabled, {
    int? expectedEpoch,
  }) async {
    final startEpoch = expectedEpoch ?? AccountPreferences.currentEpoch;
    bool stale() => startEpoch != AccountPreferences.currentEpoch;
    if (stale()) return false;
    try {
      final rawPrefs = await SharedPreferences.getInstance();
      if (stale()) return false;
      final prefs = await AccountPreferences.resolve(rawPrefs);
      if (stale() || !prefs.canWrite || !prefs.isStillActive(rawPrefs)) {
        return false;
      }
      // SharedPreferences changes its in-memory copy before native storage
      // confirms the write. Roll back a failed opt-in even for this process.
      var saved = false;
      try {
        saved = await prefs.setBool(healthCloudSharingEnabledKey, enabled);
      } finally {
        if (!saved) await rawPrefs.reload();
      }
      if (!saved || stale() || !prefs.isStillActive(rawPrefs)) return false;
      try {
        await prefs.remove(_coachGreetingCacheKey);
      } catch (_) {}
      revision.value++;
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<int?> loadPromptedUpdateCode() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_promptedUpdateCodeKey);
  }

  Future<void> savePromptedUpdateCode(int versionCode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_promptedUpdateCodeKey, versionCode);
  }

  Future<List<WorkoutRecord>> loadRecords() async {
    final prefs = await AccountPreferences.resolve();
    await _historyStore.migrateLegacyRecord(accountPrefs: prefs);
    return _historyStore.load(accountPrefs: prefs);
  }

  Future<void> updateRecordSummary({
    required String recordId,
    String? headline,
    String? factualMessage,
    String? moodTag,
    String? selfNote,
    String? coachComment,
  }) async {
    final prefs = await AccountPreferences.resolve();
    if (!prefs.canWrite || !prefs.isStillActive()) return;
    final records = await _historyStore.load(accountPrefs: prefs);
    final index = records.indexWhere((r) => r.id == recordId);
    if (index < 0) return;
    final updated = records[index].copyWith(
      headline: headline,
      factualMessage: factualMessage,
      moodTag: moodTag,
      selfNote: selfNote,
      coachComment: coachComment,
    );
    await _historyStore.save(updated, accountPrefs: prefs);
    revision.value++;
  }

  Future<Map<String, dynamic>?> loadCachedCoachGreeting(String cacheKey) async {
    final prefs = await AccountPreferences.resolve();
    final raw = prefs.getString(_coachGreetingCacheKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      if (decoded['cache_key'] != cacheKey) return null;
      return decoded;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<void> saveCachedCoachGreeting(
    String cacheKey,
    Map<String, dynamic> data,
  ) async {
    final prefs = await AccountPreferences.resolve();
    if (!prefs.canWrite || !prefs.isStillActive()) return;
    await prefs.setString(
      _coachGreetingCacheKey,
      jsonEncode({...data, 'cache_key': cacheKey}),
    );
  }

  Future<void> clearCachedCoachGreeting() async {
    final prefs = await AccountPreferences.resolve();
    if (!prefs.canWrite || !prefs.isStillActive()) return;
    await prefs.remove(_coachGreetingCacheKey);
  }

  Map<String, ExerciseCapability> _loadCapabilitiesFrom(
    AccountPreferences prefs,
  ) {
    final raw = prefs.getString(_capabilitiesKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final result = <String, ExerciseCapability>{};
      for (final entry in decoded.entries) {
        if (entry.value is Map<String, dynamic>) {
          result[entry.key] = ExerciseCapability.fromJson(
            entry.value as Map<String, dynamic>,
          );
        }
      }
      return result;
    } on FormatException {
      return {};
    } on TypeError {
      return {};
    }
  }

  Future<Map<String, ExerciseCapability>> loadCapabilities() async {
    final prefs = await AccountPreferences.resolve();
    return _loadCapabilitiesFrom(prefs);
  }

  Future<List<MuscleState>> loadMuscleStates() async {
    final prefs = await AccountPreferences.resolve();
    final raw = prefs.getString(_muscleStatesKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map<String, dynamic>>()
          .map(MuscleState.fromJson)
          .toList();
    } on FormatException {
      return const [];
    } on TypeError {
      return const [];
    }
  }

  Future<bool> loadRestTickSoundEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_restTickSoundEnabledKey) ?? true;
  }

  Future<void> saveRestTickSoundEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_restTickSoundEnabledKey, enabled);
  }

  Map<String, ExerciseTrainingPreset> _loadExercisePresetsFrom(
    AccountPreferences prefs,
  ) {
    final raw = prefs.getString(_exercisePresetsKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final result = <String, ExerciseTrainingPreset>{};
      for (final entry in decoded.entries) {
        if (entry.value is Map<String, dynamic>) {
          final preset = ExerciseTrainingPreset.fromJson(
            entry.value as Map<String, dynamic>,
          );
          final slug = preset.exerciseSlug.isNotEmpty
              ? preset.exerciseSlug
              : entry.key;
          if (slug.isNotEmpty && preset.hasAny) {
            result[slug] = ExerciseTrainingPreset(
              exerciseSlug: slug,
              loadKg: preset.loadKg,
              sets: preset.sets,
              restSeconds: preset.restSeconds,
              updatedAtMs: preset.updatedAtMs,
            );
          }
        }
      }
      return result;
    } on FormatException {
      return {};
    } on TypeError {
      return {};
    }
  }

  Future<Map<String, ExerciseTrainingPreset>> loadExercisePresets() async {
    final prefs = await AccountPreferences.resolve();
    return _loadExercisePresetsFrom(prefs);
  }

  Future<ExerciseTrainingPreset?> saveExercisePreset({
    required String slug,
    double? loadKg,
    int? sets,
    int? restSeconds,
    bool clearLoadKg = false,
    bool clearSets = false,
    bool clearRestSeconds = false,
  }) async {
    final trimmedSlug = slug.trim();
    if (trimmedSlug.isEmpty || isCardioExercise(trimmedSlug)) return null;
    final rawPrefs = await SharedPreferences.getInstance();
    final prefs = await AccountPreferences.resolve(rawPrefs);
    if (!prefs.canWrite || !prefs.isStillActive(rawPrefs)) return null;
    final currentMap = _loadExercisePresetsFrom(prefs);
    final existing = currentMap[trimmedSlug];

    final double? nextLoadKg = clearLoadKg
        ? null
        : (loadKg != null
              ? loadKg.clamp(0.0, 500.0).toDouble()
              : existing?.loadKg);
    final int? nextSets = clearSets
        ? null
        : (sets != null ? sets.clamp(1, 8) : existing?.sets);
    final int? nextRestSeconds = clearRestSeconds
        ? null
        : (restSeconds != null
              ? restSeconds.clamp(0, 600)
              : existing?.restSeconds);

    ExerciseTrainingPreset? saved;
    if (nextLoadKg == null && nextSets == null && nextRestSeconds == null) {
      currentMap.remove(trimmedSlug);
    } else {
      saved = ExerciseTrainingPreset(
        exerciseSlug: trimmedSlug,
        loadKg: nextLoadKg,
        sets: nextSets,
        restSeconds: nextRestSeconds,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      currentMap[trimmedSlug] = saved;
    }

    await prefs.setString(
      _exercisePresetsKey,
      jsonEncode(currentMap.map((k, v) => MapEntry(k, v.toJson()))),
    );
    if (saved != null) {
      final deleted = _readStringSet(prefs, _deletedPresetsKey);
      deleted.remove(trimmedSlug);
      await _writeStringSet(prefs, _deletedPresetsKey, deleted);
      final dirty = _readStringSet(prefs, _dirtyPresetsKey);
      dirty.add(trimmedSlug);
      await _writeStringSet(prefs, _dirtyPresetsKey, dirty);
      _schedulePresetSync(trimmedSlug, prefs);
    }
    revision.value++;
    return saved;
  }

  void _schedulePresetSync(String slug, AccountPreferences accountPrefs) {
    final remote = _remoteSync;
    if (remote == null || !accountPrefs.canSync) return;
    _presetSyncTimers.remove(slug)?.cancel();
    _presetSyncScopes[slug] = accountPrefs;
    _presetSyncTimers[slug] = Timer(const Duration(milliseconds: 600), () {
      _presetSyncTimers.remove(slug);
      final scope = _presetSyncScopes.remove(slug) ?? accountPrefs;
      unawaited(_pushPresetToRemote(slug, expectedScope: scope));
    });
  }

  Future<bool> _pushPresetToRemote(
    String slug, {
    AccountPreferences? expectedScope,
  }) async {
    final remote = _remoteSync;
    if (remote == null) return false;
    final rawPrefs = await SharedPreferences.getInstance();
    final prefs = expectedScope ?? await AccountPreferences.resolve(rawPrefs);
    if (!prefs.canSync || !prefs.isStillActive(rawPrefs)) return false;
    final map = _loadExercisePresetsFrom(prefs);
    final preset = map[slug];
    if (preset == null) return false;
    try {
      if (!prefs.isStillActive(rawPrefs)) return false;
      await remote.upsertExercisePreset(
        slug,
        loadKg: preset.loadKg,
        sets: preset.sets,
        restSeconds: preset.restSeconds,
        updatedAtMs: preset.updatedAtMs,
      );
      if (!prefs.isStillActive(rawPrefs)) return false;
      final dirty = _readStringSet(prefs, _dirtyPresetsKey);
      dirty.remove(slug);
      await _writeStringSet(prefs, _dirtyPresetsKey, dirty);
      lastSyncSucceeded.value = true;
      return true;
    } catch (_) {
      if (prefs.isStillActive(rawPrefs)) {
        lastSyncSucceeded.value = false;
      }
      return false;
    }
  }

  Future<void> flushPendingPresetSyncs() async {
    final pendingEntries = <String, AccountPreferences?>{
      for (final slug in _presetSyncTimers.keys) slug: _presetSyncScopes[slug],
    };
    cancelPendingSyncTimers();
    for (final entry in pendingEntries.entries) {
      await _pushPresetToRemote(entry.key, expectedScope: entry.value);
    }
  }

  Future<void> clearExercisePreset(String slug) async {
    final trimmedSlug = slug.trim();
    if (trimmedSlug.isEmpty) return;
    _presetSyncTimers.remove(trimmedSlug)?.cancel();
    _presetSyncScopes.remove(trimmedSlug);
    final rawPrefs = await SharedPreferences.getInstance();
    final prefs = await AccountPreferences.resolve(rawPrefs);
    if (!prefs.canWrite || !prefs.isStillActive(rawPrefs)) return;
    final currentMap = _loadExercisePresetsFrom(prefs);
    currentMap.remove(trimmedSlug);
    await prefs.setString(
      _exercisePresetsKey,
      jsonEncode(currentMap.map((k, v) => MapEntry(k, v.toJson()))),
    );
    final dirty = _readStringSet(prefs, _dirtyPresetsKey);
    dirty.remove(trimmedSlug);
    await _writeStringSet(prefs, _dirtyPresetsKey, dirty);
    final deleted = _readStringSet(prefs, _deletedPresetsKey);
    deleted.add(trimmedSlug);
    await _writeStringSet(prefs, _deletedPresetsKey, deleted);
    revision.value++;

    final remote = _remoteSync;
    if (remote != null && prefs.canSync && prefs.isStillActive(rawPrefs)) {
      try {
        await remote.deleteExercisePreset(trimmedSlug);
        if (!prefs.isStillActive(rawPrefs)) return;
        final nextDeleted = _readStringSet(prefs, _deletedPresetsKey);
        nextDeleted.remove(trimmedSlug);
        await _writeStringSet(prefs, _deletedPresetsKey, nextDeleted);
        lastSyncSucceeded.value = true;
      } catch (_) {
        if (prefs.isStillActive(rawPrefs)) {
          lastSyncSucceeded.value = false;
        }
      }
    }
  }

  List<WorkoutCoursePack> _loadCoursePacksFrom(AccountPreferences prefs) {
    final result = <WorkoutCoursePack>[];
    for (final raw in prefs.getStringList(_coursePacksKey) ?? const []) {
      try {
        final pack = WorkoutCoursePack.fromJson(
          jsonDecode(raw) as Map<String, dynamic>,
        );
        if (pack.exercises.isNotEmpty) {
          result.add(pack);
        }
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    result.sort((a, b) {
      final aKey = a.lastUsedAtMs ?? a.updatedAtMs;
      final bKey = b.lastUsedAtMs ?? b.updatedAtMs;
      return bKey.compareTo(aKey);
    });
    return result;
  }

  Future<List<WorkoutCoursePack>> loadCoursePacks() async {
    final prefs = await AccountPreferences.resolve();
    return _loadCoursePacksFrom(prefs);
  }

  Future<WorkoutCoursePack> saveCoursePack(WorkoutCoursePack pack) async {
    final rawPrefs = await SharedPreferences.getInstance();
    final prefs = await AccountPreferences.resolve(rawPrefs);
    final saved = pack.copyWith(isBuiltIn: false);
    if (!prefs.canWrite || !prefs.isStillActive(rawPrefs)) return saved;
    final current = _loadCoursePacksFrom(prefs);
    final updated = [
      saved,
      ...current.where((item) => item.id != saved.id),
    ].map((item) => jsonEncode(item.toJson())).toList();
    await prefs.setStringList(_coursePacksKey, updated);

    final deleted = _readStringSet(prefs, _deletedCoursePacksKey);
    deleted.remove(saved.id);
    await _writeStringSet(prefs, _deletedCoursePacksKey, deleted);
    final dirty = _readStringSet(prefs, _dirtyCoursePacksKey);
    dirty.add(saved.id);
    await _writeStringSet(prefs, _dirtyCoursePacksKey, dirty);

    lastMutationSynced = false;
    final remote = _remoteSync;
    if (remote != null && prefs.canSync && prefs.isStillActive(rawPrefs)) {
      try {
        await remote.upsertCoursePack(saved);
        if (!prefs.isStillActive(rawPrefs)) return saved;
        final nextDirty = _readStringSet(prefs, _dirtyCoursePacksKey);
        nextDirty.remove(saved.id);
        await _writeStringSet(prefs, _dirtyCoursePacksKey, nextDirty);
        lastMutationSynced = true;
        lastSyncSucceeded.value = true;
      } catch (_) {
        if (prefs.isStillActive(rawPrefs)) {
          lastSyncSucceeded.value = false;
        }
      }
    }
    revision.value++;
    return saved;
  }

  Future<WorkoutCoursePack?> renameCoursePack(String id, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return null;
    final rawPrefs = await SharedPreferences.getInstance();
    final prefs = await AccountPreferences.resolve(rawPrefs);
    if (!prefs.canWrite || !prefs.isStillActive(rawPrefs)) return null;
    final current = _loadCoursePacksFrom(prefs);
    final index = current.indexWhere((item) => item.id == id);
    if (index < 0) return null;
    final renamed = current[index].copyWith(
      name: trimmed,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    current[index] = renamed;
    await prefs.setStringList(
      _coursePacksKey,
      current.map((item) => jsonEncode(item.toJson())).toList(),
    );
    final dirty = _readStringSet(prefs, _dirtyCoursePacksKey);
    dirty.add(id);
    await _writeStringSet(prefs, _dirtyCoursePacksKey, dirty);

    lastMutationSynced = false;
    final remote = _remoteSync;
    if (remote != null && prefs.canSync && prefs.isStillActive(rawPrefs)) {
      try {
        final patched = await remote.patchCoursePack(id, name: trimmed);
        if (!prefs.isStillActive(rawPrefs)) return renamed;
        if (patched == null) {
          await remote.upsertCoursePack(renamed);
          if (!prefs.isStillActive(rawPrefs)) return renamed;
        }
        final nextDirty = _readStringSet(prefs, _dirtyCoursePacksKey);
        nextDirty.remove(id);
        await _writeStringSet(prefs, _dirtyCoursePacksKey, nextDirty);
        lastMutationSynced = true;
        lastSyncSucceeded.value = true;
      } catch (_) {
        if (prefs.isStillActive(rawPrefs)) {
          lastSyncSucceeded.value = false;
        }
      }
    }
    revision.value++;
    return renamed;
  }

  Future<void> deleteCoursePack(String id) async {
    final rawPrefs = await SharedPreferences.getInstance();
    final prefs = await AccountPreferences.resolve(rawPrefs);
    if (!prefs.canWrite || !prefs.isStillActive(rawPrefs)) return;
    final current = _loadCoursePacksFrom(prefs);
    final remaining = current.where((item) => item.id != id).toList();
    await prefs.setStringList(
      _coursePacksKey,
      remaining.map((item) => jsonEncode(item.toJson())).toList(),
    );
    final dirty = _readStringSet(prefs, _dirtyCoursePacksKey);
    dirty.remove(id);
    await _writeStringSet(prefs, _dirtyCoursePacksKey, dirty);
    final deleted = _readStringSet(prefs, _deletedCoursePacksKey);
    deleted.add(id);
    await _writeStringSet(prefs, _deletedCoursePacksKey, deleted);

    final remote = _remoteSync;
    if (remote != null && prefs.canSync && prefs.isStillActive(rawPrefs)) {
      try {
        await remote.deleteCoursePack(id);
        if (!prefs.isStillActive(rawPrefs)) return;
        final nextDeleted = _readStringSet(prefs, _deletedCoursePacksKey);
        nextDeleted.remove(id);
        await _writeStringSet(prefs, _deletedCoursePacksKey, nextDeleted);
        lastSyncSucceeded.value = true;
      } catch (_) {
        if (prefs.isStillActive(rawPrefs)) {
          lastSyncSucceeded.value = false;
        }
      }
    }
    revision.value++;
  }

  Future<void> recordCoursePackUsed(String id) async {
    final rawPrefs = await SharedPreferences.getInstance();
    final prefs = await AccountPreferences.resolve(rawPrefs);
    if (!prefs.canWrite || !prefs.isStillActive(rawPrefs)) return;
    final current = _loadCoursePacksFrom(prefs);
    final index = current.indexWhere((item) => item.id == id);
    if (index < 0) return;
    final updatedPack = current[index].copyWith(
      lastUsedAtMs: DateTime.now().millisecondsSinceEpoch,
      usageCount: current[index].usageCount + 1,
    );
    current[index] = updatedPack;
    await prefs.setStringList(
      _coursePacksKey,
      current.map((item) => jsonEncode(item.toJson())).toList(),
    );
    final dirty = _readStringSet(prefs, _dirtyCoursePacksKey);
    dirty.add(id);
    await _writeStringSet(prefs, _dirtyCoursePacksKey, dirty);

    final remote = _remoteSync;
    if (remote != null && prefs.canSync && prefs.isStillActive(rawPrefs)) {
      try {
        final patched = await remote.patchCoursePack(id, recordUse: true);
        if (!prefs.isStillActive(rawPrefs)) return;
        if (patched == null) {
          await remote.upsertCoursePack(updatedPack);
          if (!prefs.isStillActive(rawPrefs)) return;
        }
        final nextDirty = _readStringSet(prefs, _dirtyCoursePacksKey);
        nextDirty.remove(id);
        await _writeStringSet(prefs, _dirtyCoursePacksKey, nextDirty);
        lastSyncSucceeded.value = true;
      } catch (_) {
        if (prefs.isStillActive(rawPrefs)) {
          lastSyncSucceeded.value = false;
        }
      }
    }
    revision.value++;
  }

  Future<bool> syncWithRemote() async {
    final remote = _remoteSync;
    if (remote == null || _activeSyncRunId != null) return false;
    final runId = ++_syncRunSeq;
    final startEpoch = AccountPreferences.currentEpoch;
    _activeSyncRunId = runId;
    cancelPendingSyncTimers();

    try {
      final rawPrefs = await SharedPreferences.getInstance();
      final prefs = await AccountPreferences.resolve(rawPrefs);
      bool isStale() =>
          _activeSyncRunId != runId || !prefs.isStillActive(rawPrefs);
      if (!prefs.canSync || isStale()) return false;

      final bootstrapped = prefs.getBool(_syncBootstrappedKey) ?? false;
      final dirtyPacks = _readStringSet(prefs, _dirtyCoursePacksKey);
      final deletedPacks = _readStringSet(prefs, _deletedCoursePacksKey);
      final dirtyPresets = _readStringSet(prefs, _dirtyPresetsKey);
      final deletedPresets = _readStringSet(prefs, _deletedPresetsKey);

      final localPacks = _loadCoursePacksFrom(prefs);
      final localPresets = _loadExercisePresetsFrom(prefs);

      // One-time migration: push pre-upgrade local data to server so it isn't lost.
      if (!bootstrapped) {
        for (final pack in localPacks) {
          if (!deletedPacks.contains(pack.id)) {
            dirtyPacks.add(pack.id);
          }
        }
        for (final slug in localPresets.keys) {
          if (!deletedPresets.contains(slug)) {
            dirtyPresets.add(slug);
          }
        }
        if (isStale()) return false;
        await _writeStringSet(prefs, _dirtyCoursePacksKey, dirtyPacks);
        await _writeStringSet(prefs, _dirtyPresetsKey, dirtyPresets);
      }

      // Flush pending deletes.
      for (final id in deletedPacks.toList()) {
        if (isStale()) return false;
        try {
          await remote.deleteCoursePack(id);
          if (isStale()) return false;
          deletedPacks.remove(id);
        } catch (_) {}
      }
      if (isStale()) return false;
      await _writeStringSet(prefs, _deletedCoursePacksKey, deletedPacks);

      for (final slug in deletedPresets.toList()) {
        if (isStale()) return false;
        try {
          await remote.deleteExercisePreset(slug);
          if (isStale()) return false;
          deletedPresets.remove(slug);
        } catch (_) {}
      }
      if (isStale()) return false;
      await _writeStringSet(prefs, _deletedPresetsKey, deletedPresets);

      // Flush dirty upserts.
      final localPackById = {for (final p in localPacks) p.id: p};
      for (final id in dirtyPacks.toList()) {
        if (isStale()) return false;
        final pack = localPackById[id];
        if (pack == null) {
          dirtyPacks.remove(id);
          continue;
        }
        try {
          await remote.upsertCoursePack(pack);
          if (isStale()) return false;
          dirtyPacks.remove(id);
        } catch (_) {}
      }
      if (isStale()) return false;
      await _writeStringSet(prefs, _dirtyCoursePacksKey, dirtyPacks);

      for (final slug in dirtyPresets.toList()) {
        if (isStale()) return false;
        final preset = localPresets[slug];
        if (preset == null) {
          dirtyPresets.remove(slug);
          continue;
        }
        try {
          await remote.upsertExercisePreset(
            slug,
            loadKg: preset.loadKg,
            sets: preset.sets,
            restSeconds: preset.restSeconds,
            updatedAtMs: preset.updatedAtMs,
          );
          if (isStale()) return false;
          dirtyPresets.remove(slug);
        } catch (_) {}
      }
      if (isStale()) return false;
      await _writeStringSet(prefs, _dirtyPresetsKey, dirtyPresets);

      // Pull authoritative server state and merge any still-dirty local items.
      if (isStale()) return false;
      final remotePacks = await remote.fetchCoursePacks();
      if (isStale()) return false;
      final remotePresets = await remote.fetchExercisePresets();
      if (isStale()) return false;

      final mergedPacksMap = <String, WorkoutCoursePack>{
        for (final p in remotePacks)
          if (!deletedPacks.contains(p.id)) p.id: p,
      };
      for (final id in dirtyPacks) {
        final local = localPackById[id];
        if (local != null && !deletedPacks.contains(id)) {
          mergedPacksMap[id] = local;
        }
      }
      final mergedPacks = mergedPacksMap.values.toList()
        ..sort((a, b) {
          final aKey = a.lastUsedAtMs ?? a.updatedAtMs;
          final bKey = b.lastUsedAtMs ?? b.updatedAtMs;
          return bKey.compareTo(aKey);
        });
      await prefs.setStringList(
        _coursePacksKey,
        mergedPacks.map((p) => jsonEncode(p.toJson())).toList(),
      );

      final mergedPresets = <String, ExerciseTrainingPreset>{
        for (final entry in remotePresets.entries)
          if (!deletedPresets.contains(entry.key)) entry.key: entry.value,
      };
      for (final slug in dirtyPresets) {
        final local = localPresets[slug];
        if (local != null && !deletedPresets.contains(slug)) {
          mergedPresets[slug] = local;
        }
      }
      if (isStale()) return false;
      await prefs.setString(
        _exercisePresetsKey,
        jsonEncode(mergedPresets.map((k, v) => MapEntry(k, v.toJson()))),
      );

      await prefs.setBool(_syncBootstrappedKey, true);
      if (isStale()) return false;
      lastSyncSucceeded.value = true;
      revision.value++;
      unawaited(_syncCoachDataWithRemote(expectedScope: prefs));
      return true;
    } catch (_) {
      if (_activeSyncRunId == runId &&
          startEpoch == AccountPreferences.currentEpoch) {
        lastSyncSucceeded.value = false;
      }
      return false;
    } finally {
      if (_activeSyncRunId == runId) {
        _activeSyncRunId = null;
      }
    }
  }

  Future<void> resetLocalSyncState() async {
    cancelPendingSyncTimers();
    _activeSyncRunId = null;
    final prefs = await AccountPreferences.resolve();
    if (prefs.canWrite && prefs.isStillActive()) {
      await prefs.remove(_coursePacksKey);
      await prefs.remove(_exercisePresetsKey);
      await prefs.remove(_dirtyCoursePacksKey);
      await prefs.remove(_deletedCoursePacksKey);
      await prefs.remove(_dirtyPresetsKey);
      await prefs.remove(_deletedPresetsKey);
      await prefs.remove(_chatMessagesKey);
      await prefs.remove(_dirtyMemoriesKey);
      await prefs.remove(_deletedMemoriesKey);
      await prefs.remove(_syncBootstrappedKey);
    }
    lastSyncSucceeded.value = false;
    revision.value++;
  }

  Future<ExercisePreferences> loadExercisePreferences({
    List<WorkoutRecord>? records,
  }) async {
    final prefs = await AccountPreferences.resolve();
    final allRecords = records ?? await loadRecords();
    final completedCounts = _deriveCompletedWorkoutCounts(allRecords);
    final raw = prefs.getString(_exercisePrefsKey);
    if (raw == null || raw.isEmpty) {
      return ExercisePreferences(completedWorkoutCounts: completedCounts);
    }
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return ExercisePreferences.fromJson(
        decoded,
        completedWorkoutCounts: completedCounts,
      );
    } on FormatException {
      return ExercisePreferences(completedWorkoutCounts: completedCounts);
    } on TypeError {
      return ExercisePreferences(completedWorkoutCounts: completedCounts);
    }
  }

  Future<void> _saveExercisePreferences(ExercisePreferences next) async {
    final prefs = await AccountPreferences.resolve();
    if (!prefs.canWrite || !prefs.isStillActive()) return;
    await prefs.setString(_exercisePrefsKey, jsonEncode(next.toJson()));
    revision.value++;
  }

  Future<ExercisePreferences> toggleFrequentExercise(String slug) async {
    final current = await loadExercisePreferences();
    final variants = exerciseSlugVariants(slug);
    final pinned = {...current.pinnedFrequentSlugs}..removeAll(variants);
    final unmarked = {...current.unmarkedFrequentSlugs}..removeAll(variants);
    final disliked = {...current.dislikedSlugs}..removeAll(variants);

    if (current.isFrequent(slug)) {
      if (current.usageCount(slug) > 0) {
        unmarked.add(slug);
      }
    } else {
      pinned.add(slug);
    }

    final next = current.copyWith(
      dislikedSlugs: disliked,
      pinnedFrequentSlugs: pinned,
      unmarkedFrequentSlugs: unmarked,
    );
    await _saveExercisePreferences(next);
    return next;
  }

  Future<ExercisePreferences> toggleDislikedExercise(String slug) async {
    final current = await loadExercisePreferences();
    return setDislikedExercise(slug, !current.isDisliked(slug));
  }

  Future<ExercisePreferences> setDislikedExercise(
    String slug,
    bool disliked,
  ) async {
    final current = await loadExercisePreferences();
    final variants = exerciseSlugVariants(slug);
    final nextDisliked = {...current.dislikedSlugs}..removeAll(variants);
    final pinned = {...current.pinnedFrequentSlugs};
    if (disliked) {
      nextDisliked.add(slug);
      pinned.removeAll(variants);
    }
    final next = current.copyWith(
      dislikedSlugs: nextDisliked,
      pinnedFrequentSlugs: pinned,
    );
    await _saveExercisePreferences(next);
    return next;
  }

  Future<ExercisePreferences> recordExerciseChoice(String slug) async {
    if (slug.trim().isEmpty) return loadExercisePreferences();
    final current = await loadExercisePreferences();
    final manualCounts = {...current.manualChoiceCounts};
    manualCounts[slug] = (manualCounts[slug] ?? 0) + 1;
    final variants = exerciseSlugVariants(slug);
    final disliked = {...current.dislikedSlugs}..removeAll(variants);
    final unmarked = {...current.unmarkedFrequentSlugs}..removeAll(variants);
    final next = current.copyWith(
      dislikedSlugs: disliked,
      unmarkedFrequentSlugs: unmarked,
      manualChoiceCounts: manualCounts,
    );
    await _saveExercisePreferences(next);
    return next;
  }

  static Map<String, int> _deriveCompletedWorkoutCounts(
    List<WorkoutRecord> records,
  ) {
    final counts = <String, int>{};
    for (final record in records) {
      final sessionSlugs = <String>{
        for (final entry in record.completedSetsByExercise.entries)
          if (entry.value > 0 && entry.key.trim().isNotEmpty) entry.key,
        for (final log in record.setLogs)
          if (log.exerciseSlug.trim().isNotEmpty) log.exerciseSlug,
      };
      for (final slug in sessionSlugs) {
        // A set log and its workout summary can use different IDs for one move.
        final canonical = catalogSlugForExercise(slug);
        if (slug != canonical && sessionSlugs.contains(canonical)) continue;
        counts[slug] = (counts[slug] ?? 0) + 1;
      }
    }
    return counts;
  }

  Future<void> saveWorkoutAndDeriveStats(WorkoutRecord record) async {
    if (record.completedSets <= 0 || record.durationSeconds <= 0) return;
    final rawPrefs = await SharedPreferences.getInstance();
    final prefs = await AccountPreferences.resolve(rawPrefs);
    if (!prefs.canWrite || !prefs.isStillActive(rawPrefs)) return;
    await _historyStore.save(record, accountPrefs: prefs);

    final capabilities = _loadCapabilitiesFrom(prefs);
    final presets = _loadExercisePresetsFrom(prefs);
    var presetsChanged = false;

    // Group set logs by exercise slug to compute latest capability.
    final bySlug = <String, List<CompletedSetLog>>{};
    for (final log in record.setLogs) {
      bySlug.putIfAbsent(log.exerciseSlug, () => []).add(log);
    }
    for (final entry in bySlug.entries) {
      final slug = entry.key;
      final logs = entry.value;
      if (logs.isEmpty) continue;
      final bestLog = logs.reduce(
        (a, b) => a.loadKg > b.loadKg
            ? a
            : (a.loadKg == b.loadKg && a.reps > b.reps ? a : b),
      );
      final efforts = logs.map((l) => l.effort).whereType<SetEffort>().toList();
      final typicalEffort = _dominantEffort(efforts);
      final previous = capabilities[slug];
      final easyCount = typicalEffort == SetEffort.easy
          ? (previous?.consecutiveEasyCount ?? 0) + 1
          : 0;
      final confidence = ((previous?.confidence ?? 0.4) + 0.15).clamp(
        0.4,
        0.95,
      );
      capabilities[slug] = ExerciseCapability(
        exerciseSlug: slug,
        lastLoadKg: bestLog.loadKg,
        lastReps: bestLog.reps,
        lastSets: record.completedSetsByExercise[slug] ?? logs.length,
        typicalEffort: typicalEffort ?? previous?.typicalEffort,
        consecutiveEasyCount: easyCount,
        confidence: confidence,
        lastPerformedAtMs: record.completedAt.millisecondsSinceEpoch,
      );

      if (!isCardioExercise(slug)) {
        final weightedLogs = logs.where((l) => l.loadKg > 0);
        if (weightedLogs.isNotEmpty) {
          final lastWeighted = weightedLogs.last;
          final existingPreset = presets[slug];
          presets[slug] = ExerciseTrainingPreset(
            exerciseSlug: slug,
            loadKg: lastWeighted.loadKg.clamp(0.0, 500.0).toDouble(),
            sets: existingPreset?.sets,
            updatedAtMs: record.completedAt.millisecondsSinceEpoch,
          );
          presetsChanged = true;
        }
      }
    }
    await prefs.setString(
      _capabilitiesKey,
      jsonEncode(capabilities.map((k, v) => MapEntry(k, v.toJson()))),
    );
    if (presetsChanged) {
      final dirty = _readStringSet(prefs, _dirtyPresetsKey);
      for (final slug in bySlug.keys) {
        if (!isCardioExercise(slug) && presets.containsKey(slug)) {
          dirty.add(slug);
          _schedulePresetSync(slug, prefs);
        }
      }
      await _writeStringSet(prefs, _dirtyPresetsKey, dirty);
      await prefs.setString(
        _exercisePresetsKey,
        jsonEncode(presets.map((k, v) => MapEntry(k, v.toJson()))),
      );
    }

    // Recompute MuscleState across recent 14d / 30d records.
    final allRecords = await _historyStore.load(accountPrefs: prefs);
    final muscleStates = _computeMuscleStates(allRecords, record.completedAt);
    await prefs.setString(
      _muscleStatesKey,
      jsonEncode(muscleStates.map((s) => s.toJson()).toList()),
    );

    // Clear unmark flags for exercises the user actually performed so real training updates frequent list.
    final performedSlugs = <String>{
      for (final entry in record.completedSetsByExercise.entries)
        if (entry.value > 0 && entry.key.trim().isNotEmpty) entry.key,
      for (final log in record.setLogs)
        if (log.exerciseSlug.trim().isNotEmpty) log.exerciseSlug,
    };
    if (performedSlugs.isNotEmpty) {
      final currentPrefs = await loadExercisePreferences(records: allRecords);
      final nextUnmarked = {...currentPrefs.unmarkedFrequentSlugs}
        ..removeAll(performedSlugs.expand(exerciseSlugVariants));
      if (nextUnmarked.length != currentPrefs.unmarkedFrequentSlugs.length) {
        final nextPrefs = currentPrefs.copyWith(
          unmarkedFrequentSlugs: nextUnmarked,
        );
        await prefs.setString(
          _exercisePrefsKey,
          jsonEncode(nextPrefs.toJson()),
        );
      }
    }
    revision.value++;
  }

  Future<void> deleteRecord(String recordId) async {
    final prefs = await AccountPreferences.resolve();
    if (!prefs.canWrite || !prefs.isStillActive()) return;
    await _historyStore.delete(recordId, accountPrefs: prefs);
    final allRecords = await _historyStore.load(accountPrefs: prefs);

    final capabilities = _deriveCapabilities(allRecords);
    if (capabilities.isEmpty) {
      await prefs.remove(_capabilitiesKey);
    } else {
      await prefs.setString(
        _capabilitiesKey,
        jsonEncode(capabilities.map((k, v) => MapEntry(k, v.toJson()))),
      );
    }

    if (allRecords.isEmpty) {
      await prefs.remove(_muscleStatesKey);
    } else {
      final muscleStates = _computeMuscleStates(allRecords, DateTime.now());
      await prefs.setString(
        _muscleStatesKey,
        jsonEncode(muscleStates.map((s) => s.toJson()).toList()),
      );
    }
    revision.value++;
  }

  static Map<String, ExerciseCapability> _deriveCapabilities(
    List<WorkoutRecord> records,
  ) {
    final sorted = [...records]
      ..sort((a, b) => a.completedAt.compareTo(b.completedAt));
    final capabilities = <String, ExerciseCapability>{};
    for (final record in sorted) {
      final bySlug = <String, List<CompletedSetLog>>{};
      for (final log in record.setLogs) {
        bySlug.putIfAbsent(log.exerciseSlug, () => []).add(log);
      }
      for (final entry in bySlug.entries) {
        final slug = entry.key;
        final logs = entry.value;
        if (logs.isEmpty) continue;
        final bestLog = logs.reduce(
          (a, b) => a.loadKg > b.loadKg
              ? a
              : (a.loadKg == b.loadKg && a.reps > b.reps ? a : b),
        );
        final efforts = logs
            .map((l) => l.effort)
            .whereType<SetEffort>()
            .toList();
        final typicalEffort = _dominantEffort(efforts);
        final previous = capabilities[slug];
        final easyCount = typicalEffort == SetEffort.easy
            ? (previous?.consecutiveEasyCount ?? 0) + 1
            : 0;
        final confidence = ((previous?.confidence ?? 0.4) + 0.15).clamp(
          0.4,
          0.95,
        );
        capabilities[slug] = ExerciseCapability(
          exerciseSlug: slug,
          lastLoadKg: bestLog.loadKg,
          lastReps: bestLog.reps,
          lastSets: record.completedSetsByExercise[slug] ?? logs.length,
          typicalEffort: typicalEffort ?? previous?.typicalEffort,
          consecutiveEasyCount: easyCount,
          confidence: confidence,
          lastPerformedAtMs: record.completedAt.millisecondsSinceEpoch,
        );
      }
    }
    return capabilities;
  }

  static List<Map<String, String>> buildComparableHistory(
    List<CompletedSetLog> currentLogs,
    Map<String, ExerciseCapability> previousCapabilities,
  ) {
    if (currentLogs.isEmpty || previousCapabilities.isEmpty) return const [];
    final bySlug = <String, List<CompletedSetLog>>{};
    for (final log in currentLogs) {
      bySlug.putIfAbsent(log.exerciseSlug, () => []).add(log);
    }
    final facts = <Map<String, String>>[];
    for (final entry in bySlug.entries) {
      final previous = previousCapabilities[entry.key];
      if (previous == null || previous.lastLoadKg <= 0) continue;
      final logs = entry.value;
      final best = logs.reduce(
        (a, b) => a.loadKg > b.loadKg
            ? a
            : (a.loadKg == b.loadKg && a.reps > b.reps ? a : b),
      );
      final name = best.exerciseName.isNotEmpty
          ? best.exerciseName
          : exerciseNameForSlug(entry.key);
      if (best.loadKg == previous.lastLoadKg &&
          best.reps > previous.lastReps &&
          previous.lastReps > 0) {
        final diff = best.reps - previous.lastReps;
        facts.add({
          'exercise_slug': entry.key,
          'fact':
              '$name在相同 ${best.loadKg.toStringAsFixed(best.loadKg % 1 == 0 ? 0 : 1)} kg 下比上次多完成 $diff 次。',
        });
      } else if (best.loadKg > previous.lastLoadKg) {
        final prevStr = previous.lastLoadKg % 1 == 0
            ? previous.lastLoadKg.toStringAsFixed(0)
            : previous.lastLoadKg.toStringAsFixed(1);
        final currStr = best.loadKg % 1 == 0
            ? best.loadKg.toStringAsFixed(0)
            : best.loadKg.toStringAsFixed(1);
        facts.add({
          'exercise_slug': entry.key,
          'fact': '$name从上次 $prevStr kg 提升到 $currStr kg。',
        });
      }
      if (facts.length >= 3) break;
    }
    return facts;
  }

  Future<String> exportAllAsJson() async {
    final profile = await loadProfile();
    final memories = await loadMemories();
    final lastIntent = await loadLastIntent();
    final capabilities = await loadCapabilities();
    final muscleStates = await loadMuscleStates();
    final records = await loadRecords();
    final exercisePrefs = await loadExercisePreferences(records: records);
    final exercisePresets = await loadExercisePresets();
    final coursePacks = await loadCoursePacks();
    final payload = {
      'schema_version': 2,
      'exported_at': DateTime.now().toIso8601String(),
      'training_time_zone': (await loadTrainingTimeZone()).id ?? 'system',
      'profile': profile.toJson(),
      'memories': memories.map((m) => m.toJson()).toList(),
      'last_intent': lastIntent?.toJson(),
      'exercise_capabilities': capabilities.map(
        (k, v) => MapEntry(k, v.toJson()),
      ),
      'exercise_preferences': exercisePrefs.toJson(),
      'exercise_presets': exercisePresets.map(
        (k, v) => MapEntry(k, v.toJson()),
      ),
      'course_packs': coursePacks.map((p) => p.toJson()).toList(),
      'muscle_states': muscleStates.map((s) => s.toJson()).toList(),
      'workout_records': records.map((r) => r.toJson()).toList(),
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  Future<void> clearAllData({bool keepLogin = true}) async {
    cancelPendingSyncTimers();
    _activeSyncRunId = null;
    final rawPrefs = await SharedPreferences.getInstance();
    final prefs = await AccountPreferences.resolve(rawPrefs);
    if (!prefs.canWrite || !prefs.isStillActive(rawPrefs)) return;

    final remote = _remoteSync;
    if (remote != null && prefs.canSync) {
      final packs = _loadCoursePacksFrom(prefs);
      final presets = _loadExercisePresetsFrom(prefs);
      for (final pack in packs) {
        if (!prefs.isStillActive(rawPrefs)) return;
        try {
          await remote.deleteCoursePack(pack.id);
        } catch (_) {}
      }
      for (final slug in presets.keys) {
        if (!prefs.isStillActive(rawPrefs)) return;
        try {
          await remote.deleteExercisePreset(slug);
        } catch (_) {}
      }
    }
    if (!prefs.isStillActive(rawPrefs)) return;
    await prefs.remove(_memoriesKey);
    await prefs.remove(_hiddenInsightsKey);
    await prefs.remove(AccountPreferences.trainingTimeZoneKey);
    await prefs.remove(_chatMessagesKey);
    await prefs.remove(_dirtyMemoriesKey);
    await prefs.remove(_deletedMemoriesKey);
    await prefs.remove(_lastIntentKey);
    await prefs.remove(_activeSessionKey);
    await prefs.remove(_todayCachedPlanKey);
    await prefs.remove(_coachGreetingCacheKey);
    await prefs.remove(_capabilitiesKey);
    await prefs.remove(_muscleStatesKey);
    await prefs.remove(_recordsKey);
    await prefs.remove(_exercisePrefsKey);
    await prefs.remove(_exercisePresetsKey);
    await prefs.remove(_coursePacksKey);
    await prefs.remove(_dirtyCoursePacksKey);
    await prefs.remove(_deletedCoursePacksKey);
    await prefs.remove(_dirtyPresetsKey);
    await prefs.remove(_deletedPresetsKey);
    await prefs.remove(_syncBootstrappedKey);
    await prefs.remove('last_completed_sets');
    await prefs.remove('last_duration_seconds');
    await prefs.remove('last_completed_at_ms');
    if (!keepLogin) {
      await prefs.removeAllAccountKeys();
      await AccountPreferences.signOut(rawPrefs);
      await rawPrefs.setBool('local_session_active', false);
      await rawPrefs.remove('saved_api_key');
    }
    revision.value++;
  }

  static SetEffort? _dominantEffort(List<SetEffort> efforts) {
    if (efforts.isEmpty) return null;
    if (efforts.contains(SetEffort.heavy)) return SetEffort.heavy;
    final easyCount = efforts.where((e) => e == SetEffort.easy).length;
    final goodCount = efforts.where((e) => e == SetEffort.good).length;
    if (easyCount > goodCount) return SetEffort.easy;
    return SetEffort.good;
  }

  static List<MuscleState> _computeMuscleStates(
    List<WorkoutRecord> records,
    DateTime now,
  ) {
    final lastTrained = <String, int>{};
    final sets14d = <String, double>{};
    final sets30d = <String, double>{};

    for (final record in records) {
      final daysAgo = now.difference(record.completedAt).inDays;
      final ms = record.completedAt.millisecondsSinceEpoch;
      for (final entry in record.completedSetsByExercise.entries) {
        if (entry.value <= 0) continue;
        final muscle = muscleForExercise(entry.key);
        if (muscle == '有氧' || muscle == '全身') continue;
        final prev = lastTrained[muscle];
        if (prev == null || ms > prev) lastTrained[muscle] = ms;
        if (daysAgo <= 30) {
          sets30d.update(
            muscle,
            (v) => v + entry.value,
            ifAbsent: () => entry.value.toDouble(),
          );
        }
        if (daysAgo <= 14) {
          sets14d.update(
            muscle,
            (v) => v + entry.value,
            ifAbsent: () => entry.value.toDouble(),
          );
        }
      }
    }

    const coreMuscles = ['胸部', '背部', '腿部', '肩部', '二头', '三头', '核心'];
    return coreMuscles.map((muscle) {
      final lastMs = lastTrained[muscle];
      final days = lastMs == null
          ? 30
          : now
                .difference(DateTime.fromMillisecondsSinceEpoch(lastMs))
                .inDays
                .clamp(0, 90);
      final s14 = sets14d[muscle] ?? 0;
      final s30 = sets30d[muscle] ?? 0;
      final priority = (days * 3.0 + (12.0 - s14).clamp(0, 12) * 3.5).clamp(
        10.0,
        100.0,
      );
      return MuscleState(
        muscleGroup: muscle,
        lastTrainedAtMs: lastMs,
        effectiveSets14d: s14,
        effectiveSets30d: s30,
        priorityScore: double.parse(priority.toStringAsFixed(1)),
      );
    }).toList();
  }
}
