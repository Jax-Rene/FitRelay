import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/coach_memory.dart';
import '../models/course_pack.dart';
import '../models/exercise_catalog.dart';
import '../models/exercise_preset.dart';
import '../models/workout_plan.dart';
import '../models/workout_record.dart';
import 'checkin_parser.dart';
import 'health_connect_service.dart';
import 'local_planner.dart';
import 'local_store.dart';
import 'training_remote_sync.dart';

class ApiClient implements TrainingRemoteSync {
  static const productionBaseUrl =
      'https://fitrelay-api.43-155-164-131.sslip.io';

  ApiClient({
    http.Client? client,
    String? baseUrl,
    this.onFallback,
    FitRelayStore? store,
    WorkoutPlanner? localPlanner,
  }) : _client = client ?? http.Client(),
       baseUrl =
           baseUrl ??
           const String.fromEnvironment(
             'API_BASE_URL',
             defaultValue: productionBaseUrl,
           ),
       _store = store ?? FitRelayStore(),
       _localPlanner = localPlanner ?? const LocalWorkoutPlanner();

  final http.Client _client;
  final String baseUrl;
  final void Function(Object error)? onFallback;
  final FitRelayStore _store;
  final WorkoutPlanner _localPlanner;

  Future<String> _token() async {
    final preferences = await SharedPreferences.getInstance();
    final cached = preferences.getString('access_token');
    final cachedOrigin = preferences.getString('access_token_origin');
    if (cached != null && cachedOrigin == baseUrl) return cached;
    final apiKey = preferences.getString('saved_api_key') ?? 'EARLY-ACCESS-001';
    final response = await _client
        .post(
          Uri.parse('$baseUrl/v1/installations'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'invite_code': apiKey,
            'platform': 'android',
            'app_version': '0.3.0',
          }),
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 201) {
      throw ApiException('无法验证 API Key', response.statusCode);
    }
    final payload = jsonDecode(response.body) as Map<String, dynamic>;
    final token = payload['access_token'] as String;
    await preferences.setString('access_token', token);
    await preferences.setString('access_token_origin', baseUrl);
    return token;
  }

  Future<void> loginWithApiKey(String apiKey) async {
    final trimmed = apiKey.trim();
    if (trimmed.isEmpty) {
      throw const ApiException('请输入 API Key', 400);
    }
    http.Response response;
    try {
      response = await _client
          .post(
            Uri.parse('$baseUrl/v1/installations'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'invite_code': trimmed,
              'platform': 'android',
              'app_version': '0.3.0',
            }),
          )
          .timeout(const Duration(seconds: 15));
    } catch (_) {
      throw const ApiException('无法连接服务器，请检查网络后重试', 0);
    }
    if (response.statusCode != 201) {
      String message = 'API Key 无效，请核对后重试';
      try {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final error = decoded['error'] as Map<String, dynamic>?;
        final serverMessage = error?['message'] as String?;
        if (serverMessage != null && serverMessage.trim().isNotEmpty) {
          message = serverMessage.trim();
        }
      } catch (_) {}
      throw ApiException(message, response.statusCode);
    }
    final payload = jsonDecode(response.body) as Map<String, dynamic>;
    final token = payload['access_token'] as String;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString('access_token', token);
    await preferences.setString('access_token_origin', baseUrl);
    await preferences.setString('saved_api_key', trimmed);
    await preferences.setBool('local_session_active', true);
  }

  Future<String> transcribeAudio(
    String audioBase64, {
    String mimeType = 'audio/m4a',
  }) async {
    final token = await _token();
    http.Response response;
    try {
      response = await _client
          .post(
            Uri.parse('$baseUrl/v1/coach/transcribe'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode({
              'request_id': 'tr_${DateTime.now().microsecondsSinceEpoch}',
              'audio_base64': audioBase64,
              'mime_type': mimeType,
            }),
          )
          .timeout(const Duration(seconds: 30));
    } catch (_) {
      throw const ApiException('语音识别请求超时或网络异常，请重试或改用文字输入', 0);
    }
    if (response.statusCode != 200) {
      String message = '语音识别暂时不可用，请先使用文字输入';
      try {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final error = decoded['error'] as Map<String, dynamic>?;
        final serverMessage = error?['message'] as String?;
        if (serverMessage != null && serverMessage.trim().isNotEmpty) {
          message = serverMessage.trim();
        }
      } catch (_) {}
      throw ApiException(message, response.statusCode);
    }
    final payload = jsonDecode(response.body) as Map<String, dynamic>;
    final transcript = (payload['transcript'] as String?)?.trim() ?? '';
    if (transcript.isEmpty) {
      throw const ApiException('没有听清内容，请再说一次', 422);
    }
    return transcript;
  }

  Future<String> authToken() => _token();

  Uri liveTranscribeWebSocketUri(String token) {
    final httpUri = Uri.parse(baseUrl);
    final wsScheme = httpUri.scheme == 'https' ? 'wss' : 'ws';
    return httpUri.replace(
      scheme: wsScheme,
      path: '/v1/coach/transcribe/live',
      queryParameters: {'token': token},
    );
  }

  Future<PlanGenerationResult> generatePlanResult(
    String rawText, {
    int? overrideMinutes,
    int? overrideEnergy,
    List<String>? wantedFocus,
    List<String>? avoidedFocus,
    List<String>? painAreas,
    HealthSnapshot? healthSnapshot,
  }) async {
    final parsed = CheckInParser.parse(
      rawText,
      overrideMinutes: overrideMinutes,
      overrideEnergy: overrideEnergy,
      overrideWanted: wantedFocus,
      overrideAvoided: avoidedFocus,
      overridePainAreas: painAreas,
    );
    if (parsed.isHighRisk) {
      return StopGuidanceResult(
        reasonCode: parsed.highRiskReason!,
        message: parsed.highRiskMessage ?? '今天建议先停止训练并咨询专业人士。',
      );
    }

    final now = DateTime.now();
    final profileModel = await _store.loadProfile();
    final memories = await _store.confirmedMemories();
    final history = await _store.loadRecords();
    final capabilities = await _store.loadCapabilities();
    final exercisePresets = await _store.loadExercisePresets();
    final muscleStates = await _store.loadMuscleStates();
    final exercisePrefs = await _store.loadExercisePreferences(records: history);
    final daysSinceLast = _daysSinceLastWorkout(history, now);

    final profileContext = _profileContext(profileModel, memories);
    final constraints = (profileContext['constraints'] as List<dynamic>)
        .map((e) => e.toString())
        .toSet();
    final preferences = (profileContext['preferences'] as List<dynamic>)
        .map((e) => e.toString())
        .toList();

    final candidateSlugs = selectCandidateExerciseSlugs(
      avoidedAreas: parsed.painAreas.toSet(),
      constraints: constraints,
      preferences: preferences,
      wantedFocus: parsed.wantedFocus,
      avoidedFocus: parsed.avoidedFocus,
      frequentSlugs: exercisePrefs.frequentSlugs,
      dislikedSlugs: exercisePrefs.dislikedSlugs,
      maxCount: 50,
    );

    final hasLowSleep =
        healthSnapshot?.sleep != null &&
        healthSnapshot!.sleep!.totalMinutes > 0 &&
        healthSnapshot.sleep!.totalMinutes < 360;
    final effectiveEnergy = hasLowSleep
        ? (parsed.energyLevel > 2 ? 2 : parsed.energyLevel)
        : parsed.energyLevel;

    final planningContext = WorkoutPlanningContext(
      profile: profileModel,
      parsedCheckIn: parsed.copyWith(energyLevel: effectiveEnergy),
      daysSinceLastWorkout: daysSinceLast,
      memories: memories,
      capabilities: capabilities,
      muscleStates: muscleStates,
      exercisePresets: exercisePresets,
      frequentSlugs: exercisePrefs.frequentSlugs,
      dislikedSlugs: exercisePrefs.dislikedSlugs,
      fallbackNotice: '当前网络不可用，已切换离线模式生成今日安排。',
    );

    try {
      final token = await _token();
      final response = await _client
          .post(
            Uri.parse('$baseUrl/v1/coach/plans'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode({
              'request_id': 'req_${DateTime.now().microsecondsSinceEpoch}',
              'locale': 'zh-CN',
              'timezone': 'Asia/Shanghai',
              'catalog_version': 2,
              'profile': profileContext,
              'checkin': parsed.toCheckInJson(daysSinceLast),
              'muscle_states': muscleStates
                  .map((state) => state.toApiJson(now))
                  .toList(),
              'exercise_capabilities': _buildApiCapabilities(
                capabilities,
                exercisePresets,
                now,
              ),
              if (healthSnapshot != null && healthSnapshot.hasAnyData)
                'health_context': healthSnapshot.toApiContext(),
              if (exercisePrefs.frequentSlugsOrdered.isNotEmpty)
                'frequent_exercise_slugs': exercisePrefs.frequentSlugsOrdered
                    .take(30)
                    .toList(),
              if (exercisePrefs.dislikedSlugs.isNotEmpty)
                'disliked_exercise_slugs': exercisePrefs.dislikedSlugs
                    .take(100)
                    .toList(),
              'preferred_sets_per_exercise': defaultStrengthSets,
              'preferred_reps_per_set': defaultStrengthReps,
              'available_exercise_slugs': candidateSlugs,
            }),
          )
          .timeout(const Duration(seconds: 35));

      if (response.statusCode != 200) {
        throw ApiException('计划生成失败', response.statusCode);
      }
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      if (body['result_type'] == 'stop_and_seek_help') {
        return StopGuidanceResult(
          reasonCode: (body['reason_code'] as String?) ?? 'safety_stop',
          message:
              (body['message'] as String?) ?? '今天先不要训练。持续不适请咨询医生或康复师。',
        );
      }
      final plan = WorkoutPlan.fromEnvelope(body);
      final hasDisliked = plan.exercises.any(
        (ex) => exercisePrefs.dislikedSlugs.contains(ex.slug),
      );
      if ((plan.source != 'ai' && plan.source != 'repaired_ai') || hasDisliked) {
        final fallback = await _localPlanner.generate(planningContext);
        onFallback?.call(
          ApiException(
            hasDisliked ? '生成结果包含已屏蔽动作，已重新安排' : '生成结果未通过安全校验，已切换离线方案',
            503,
          ),
        );
        return fallback;
      }
      return WorkoutPlanResult(
        applyExercisePresetsToPlan(
          plan,
          presets: exercisePresets,
          capabilities: capabilities,
        ),
      );
    } catch (error) {
      onFallback?.call(error);
      return _localPlanner.generate(planningContext);
    }
  }

  Future<WorkoutPlan> generatePlan(String rawText) async {
    final result = await generatePlanResult(rawText);
    return switch (result) {
      WorkoutPlanResult(:final plan) => plan,
      StopGuidanceResult(:final message) => throw ApiException(message, 422),
    };
  }

  Future<Map<String, dynamic>> createSummary({
    required int seconds,
    required int completedSets,
    Map<String, double> muscleCoverage = const {},
    int skippedItems = 0,
    int cardioMinutes = 0,
    List<Map<String, String>> comparableHistory = const [],
    List<String> notes = const [],
  }) async {
    try {
      final token = await _token();
      final response = await _client
          .post(
            Uri.parse('$baseUrl/v1/coach/summaries'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode({
              'request_id': 'req_${DateTime.now().microsecondsSinceEpoch}',
              'session': {
                'actual_duration_seconds': seconds,
                'completed_sets': completedSets,
                'skipped_items': skippedItems,
                'cardio_minutes': cardioMinutes,
                'muscle_coverage': muscleCoverage,
                if (notes.isNotEmpty) 'notes': notes,
              },
              'comparable_history': comparableHistory,
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode == 200) {
        return jsonDecode(response.body) as Map<String, dynamic>;
      }
    } catch (error) {
      onFallback?.call(error);
    }
    final localFact = comparableHistory.isNotEmpty
        ? (comparableHistory.first['fact'] ?? '本次实际完成 $completedSets 个有效组。')
        : '本次实际完成 $completedSets 个有效组。';
    return {
      'headline': completedSets <= 0
          ? '今天先到这里。'
          : '完成 $completedSets 个有效组，训练已记录。',
      'factual_message': localFact,
      'grounded_facts': [localFact],
      'memory_candidates': const [],
      'source': 'local_fallback',
    };
  }

  Future<WorkoutPlan> adjustPlan(
    WorkoutPlan current, {
    required String type,
    int? remainingMinutes,
    String? avoidArea,
    String? targetItemId,
    String? rawText,
    List<String> completedItemIds = const [],
    Set<int> completedExerciseIndices = const {},
  }) async {
    final profileModel = await _store.loadProfile();
    final memories = await _store.confirmedMemories();
    final capabilities = await _store.loadCapabilities();
    final exercisePresets = await _store.loadExercisePresets();
    final exercisePrefs = await _store.loadExercisePreferences();
    final constraints = <String>{
      if (profileModel.limitation != '暂无' &&
          profileModel.limitation.isNotEmpty)
        profileModel.limitation,
      ...memories
          .where((m) => m.type == MemoryType.constraint)
          .map((m) => m.content),
    };
    final candidateSlugs = selectCandidateExerciseSlugs(
      avoidedAreas: avoidArea != null && avoidArea.isNotEmpty
          ? {avoidArea}
          : const {},
      constraints: constraints,
      preferences: const [],
      wantedFocus: const [],
      avoidedFocus: const [],
      frequentSlugs: exercisePrefs.frequentSlugs,
      dislikedSlugs: exercisePrefs.dislikedSlugs,
      maxCount: 40,
    );

    try {
      final token = await _token();
      final response = await _client
          .post(
            Uri.parse('$baseUrl/v1/coach/adjustments'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode({
              'request_id': 'req_${DateTime.now().microsecondsSinceEpoch}',
              'catalog_version': 2,
              'current_plan': current.toJson(),
              'completed_item_ids': completedItemIds,
              'exercise_capabilities': _buildApiCapabilities(
                capabilities,
                exercisePresets,
                DateTime.now(),
              ),
              'preferred_sets_per_exercise': defaultStrengthSets,
              'preferred_reps_per_set': defaultStrengthReps,
              if (exercisePrefs.frequentSlugsOrdered.isNotEmpty)
                'frequent_exercise_slugs': exercisePrefs.frequentSlugsOrdered
                    .take(30)
                    .toList(),
              if (exercisePrefs.dislikedSlugs.isNotEmpty)
                'disliked_exercise_slugs': exercisePrefs.dislikedSlugs
                    .take(100)
                    .toList(),
              'available_exercise_slugs': candidateSlugs,
              'adjustment': {
                'type': type,
                'remaining_minutes': ?remainingMinutes,
                'target_item_id': ?targetItemId,
                if (avoidArea != null && avoidArea.isNotEmpty)
                  'avoid_area': avoidArea,
                if (rawText != null && rawText.isNotEmpty) 'raw_text': rawText,
              },
            }),
          )
          .timeout(const Duration(seconds: 25));
      if (response.statusCode == 200) {
        final body = jsonDecode(response.body) as Map<String, dynamic>;
        final plan = WorkoutPlan.fromEnvelope(body);
        final completedSet = completedItemIds.toSet();
        final introducedDisliked = plan.exercises.any(
          (ex) =>
              !completedSet.contains(ex.itemId) &&
              exercisePrefs.dislikedSlugs.contains(ex.slug),
        );
        if ((plan.source == 'ai' || plan.source == 'repaired_ai') &&
            !introducedDisliked) {
          if (type != 'shorten' && type != 'reduce_intensity') {
            return applyExercisePresetsToPlan(
              plan,
              presets: exercisePresets,
              capabilities: capabilities,
              skipSlugs: current.exercises.map((e) => e.slug).toSet(),
            );
          }
          return plan;
        }
      }
    } catch (error) {
      onFallback?.call(error);
    }

    return _localPlanner.adjust(
      current,
      WorkoutAdjustmentRequest(
        type: type,
        remainingMinutes: remainingMinutes,
        targetItemId: targetItemId,
        avoidArea: avoidArea,
        rawText: rawText,
      ),
      completedExerciseIndices: completedExerciseIndices,
      constraints: constraints,
      capabilities: capabilities,
      exercisePresets: exercisePresets,
      frequentSlugs: exercisePrefs.frequentSlugs,
      dislikedSlugs: exercisePrefs.dislikedSlugs,
    );
  }

  Future<WorkoutPlan> shortenPlan(WorkoutPlan current, int minutes) =>
      adjustPlan(
        current,
        type: 'shorten',
        remainingMinutes: minutes,
        rawText: '临时只剩 $minutes 分钟。',
      );

  @override
  Future<List<WorkoutCoursePack>> fetchCoursePacks() async {
    final token = await _token();
    final response = await _client
        .get(
          Uri.parse('$baseUrl/v1/course-packs'),
          headers: {'Authorization': 'Bearer $token'},
        )
        .timeout(const Duration(seconds: 12));
    if (response.statusCode != 200) {
      throw ApiException('无法读取云端课程包', response.statusCode);
    }
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    final rawList = (decoded['course_packs'] as List<dynamic>?) ?? const [];
    return rawList
        .whereType<Map<String, dynamic>>()
        .map(WorkoutCoursePack.fromJson)
        .where((p) => p.exercises.isNotEmpty)
        .toList();
  }

  @override
  Future<WorkoutCoursePack> upsertCoursePack(WorkoutCoursePack pack) async {
    final token = await _token();
    final response = await _client
        .put(
          Uri.parse('$baseUrl/v1/course-packs/${Uri.encodeComponent(pack.id)}'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
          body: jsonEncode(pack.toJson()),
        )
        .timeout(const Duration(seconds: 12));
    if (response.statusCode != 200) {
      throw ApiException('无法保存课程包到云端', response.statusCode);
    }
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    return WorkoutCoursePack.fromJson(
      decoded['course_pack'] as Map<String, dynamic>,
    );
  }

  @override
  Future<WorkoutCoursePack?> patchCoursePack(
    String id, {
    String? name,
    bool recordUse = false,
  }) async {
    final token = await _token();
    final response = await _client
        .patch(
          Uri.parse('$baseUrl/v1/course-packs/${Uri.encodeComponent(id)}'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
          body: jsonEncode({
            'name': ?name,
            if (recordUse) 'record_use': true,
          }),
        )
        .timeout(const Duration(seconds: 12));
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) {
      throw ApiException('无法更新云端课程包', response.statusCode);
    }
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    return WorkoutCoursePack.fromJson(
      decoded['course_pack'] as Map<String, dynamic>,
    );
  }

  @override
  Future<void> deleteCoursePack(String id) async {
    final token = await _token();
    final response = await _client
        .delete(
          Uri.parse('$baseUrl/v1/course-packs/${Uri.encodeComponent(id)}'),
          headers: {'Authorization': 'Bearer $token'},
        )
        .timeout(const Duration(seconds: 12));
    if (response.statusCode != 200 && response.statusCode != 404) {
      throw ApiException('无法删除云端课程包', response.statusCode);
    }
  }

  @override
  Future<Map<String, ExerciseTrainingPreset>> fetchExercisePresets() async {
    final token = await _token();
    final response = await _client
        .get(
          Uri.parse('$baseUrl/v1/exercise-presets'),
          headers: {'Authorization': 'Bearer $token'},
        )
        .timeout(const Duration(seconds: 12));
    if (response.statusCode != 200) {
      throw ApiException('无法读取云端动作预设', response.statusCode);
    }
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    final rawMap =
        (decoded['exercise_presets'] as Map<String, dynamic>?) ?? const {};
    final result = <String, ExerciseTrainingPreset>{};
    for (final entry in rawMap.entries) {
      if (entry.value is Map<String, dynamic>) {
        final preset = ExerciseTrainingPreset.fromJson(
          entry.value as Map<String, dynamic>,
        );
        if (preset.hasAny) {
          result[entry.key] = preset;
        }
      }
    }
    return result;
  }

  @override
  Future<ExerciseTrainingPreset?> upsertExercisePreset(
    String slug, {
    double? loadKg,
    int? sets,
    int? restSeconds,
    bool clearLoadKg = false,
    bool clearSets = false,
    bool clearRestSeconds = false,
    int? updatedAtMs,
  }) async {
    final token = await _token();
    final response = await _client
        .put(
          Uri.parse('$baseUrl/v1/exercise-presets/${Uri.encodeComponent(slug)}'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
          body: jsonEncode({
            'load_kg': ?loadKg,
            'sets': ?sets,
            'rest_seconds': ?restSeconds,
            if (clearLoadKg) 'clear_load_kg': true,
            if (clearSets) 'clear_sets': true,
            if (clearRestSeconds) 'clear_rest_seconds': true,
            'updated_at_ms': ?updatedAtMs,
          }),
        )
        .timeout(const Duration(seconds: 12));
    if (response.statusCode != 200) {
      throw ApiException('无法保存动作预设到云端', response.statusCode);
    }
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    final raw = decoded['exercise_preset'];
    if (raw is Map<String, dynamic>) {
      return ExerciseTrainingPreset.fromJson(raw);
    }
    return null;
  }

  @override
  Future<void> deleteExercisePreset(String slug) async {
    final token = await _token();
    final response = await _client
        .delete(
          Uri.parse('$baseUrl/v1/exercise-presets/${Uri.encodeComponent(slug)}'),
          headers: {'Authorization': 'Bearer $token'},
        )
        .timeout(const Duration(seconds: 12));
    if (response.statusCode != 200 && response.statusCode != 404) {
      throw ApiException('无法删除云端动作预设', response.statusCode);
    }
  }

  static Map<String, dynamic> _profileContext(
    dynamic profileModel,
    List<CoachMemory> memories,
  ) {
    final experience = profileModel.experience as String;
    final limitation = profileModel.limitation as String;
    final note = (profileModel.spokenIntroduction as String?) ?? '';
    final env = (profileModel.defaultEnvironment as String?) ?? '商业健身房';
    final profilePreferences = <String>{};
    if (note.contains('器械')) profilePreferences.add('machine_training');
    if (note.contains('有氧')) profilePreferences.add('cardio_after_strength');
    if (note.contains('不喜欢跑步')) profilePreferences.add('avoid_running');
    for (final memory in memories) {
      if (memory.type == MemoryType.preference && memory.content.isNotEmpty) {
        profilePreferences.add(memory.content);
      }
    }
    if (profilePreferences.isEmpty) {
      profilePreferences.add('balanced_full_body');
    }

    final constraints = <String>{
      if (limitation.isNotEmpty && limitation != '暂无') limitation,
      for (final memory in memories)
        if (memory.type == MemoryType.constraint && memory.content.isNotEmpty)
          memory.content,
    };

    return {
      'primary_goal': note.contains('增肌')
          ? 'gradual_muscle_gain'
          : 'maintain_muscle',
      'experience_level': experience == '比较熟悉'
          ? 'experienced'
          : 'some_experience',
      'environment': env.contains('家')
          ? 'home'
          : env.contains('健身房')
          ? 'commercial_gym'
          : 'other',
      'coaching_tone': 'warm_specific',
      'preferences': profilePreferences.take(30).toList(),
      'constraints': constraints.take(30).toList(),
    };
  }

  static List<Map<String, dynamic>> _buildApiCapabilities(
    Map<String, ExerciseCapability> capabilities,
    Map<String, ExerciseTrainingPreset> presets,
    DateTime now,
  ) {
    final orderedSlugs = <String>[
      ...presets.keys,
      ...capabilities.keys.where((slug) => !presets.containsKey(slug)),
    ].take(60);

    final result = <Map<String, dynamic>>[];
    for (final slug in orderedSlugs) {
      final cap = capabilities[slug];
      final preset = presets[slug];
      final item = cap != null
          ? cap.toApiJson(now)
          : <String, dynamic>{
              'exercise_slug': slug,
              'days_since_last_performed': 0,
              'confidence': 1.0,
            };
      if (preset?.loadKg != null && preset!.loadKg! > 0) {
        item['last_load_kg'] = preset.loadKg;
        item['source'] = 'user_preset';
      }
      if (preset?.sets != null) {
        item['preferred_sets'] = preset!.sets;
      }
      if (preset?.restSeconds != null) {
        item['preferred_rest_seconds'] = preset!.restSeconds;
      }
      item.putIfAbsent('last_reps', () => defaultStrengthReps);
      result.add(item);
    }
    return result;
  }

  static int _daysSinceLastWorkout(List<WorkoutRecord> history, DateTime now) {
    if (history.isEmpty) return 30;
    return now
        .difference(history.first.completedAt)
        .inDays
        .clamp(0, 365);
  }
}

class ApiException implements Exception {
  const ApiException(this.message, this.statusCode);
  final String message;
  final int statusCode;

  @override
  String toString() => message;
}

WorkoutPlan fallbackPlan(int minutes) {
  final exercises = [
    const WorkoutExercise(
      itemId: 'item_1',
      slug: 'leg_press',
      name: '腿举',
      sets: 3,
      repsMin: 10,
      repsMax: 12,
      restSeconds: 90,
      loadKg: 65,
      loadBasis: 'conservative_adjustment',
      cue: '腰臀贴紧靠背，膝盖与脚尖方向一致。',
    ),
    const WorkoutExercise(
      itemId: 'item_2',
      slug: 'machine_chest_press',
      name: '器械推胸',
      sets: 3,
      repsMin: 8,
      repsMax: 12,
      restSeconds: 90,
      loadKg: 30,
      loadBasis: 'explore',
      cue: '肩胛稳定，不耸肩。',
    ),
    const WorkoutExercise(
      itemId: 'item_3',
      slug: 'lat_pulldown',
      name: '高位下拉',
      sets: 3,
      repsMin: 10,
      repsMax: 12,
      restSeconds: 90,
      loadKg: 40,
      loadBasis: 'previous_session',
      cue: '拉向锁骨附近，避免大幅后仰。',
    ),
    const WorkoutExercise(
      itemId: 'item_4',
      slug: 'machine_leg_curl',
      name: '坐姿腿弯举',
      sets: 2,
      repsMin: 10,
      repsMax: 15,
      restSeconds: 75,
      loadKg: 25,
      loadBasis: 'explore',
      cue: '控制回程，不要让配重快速弹回。',
    ),
    const WorkoutExercise(
      itemId: 'item_5',
      slug: 'incline_treadmill_walk',
      name: '跑步机快走',
      blockType: 'cardio',
      sets: 1,
      repsMin: 15,
      repsMax: 15,
      targetDurationSeconds: 900,
      restSeconds: 0,
      loadKg: 5,
      loadBasis: 'explore',
      cue: '保持自然步幅和稳定呼吸。',
    ),
  ];
  final exerciseCount = minutes <= 20
      ? 2
      : minutes <= 45
      ? 3
      : exercises.length;
  return WorkoutPlan(
    id: 'local_${DateTime.now().millisecondsSinceEpoch}',
    title: '恢复型全身训练',
    sessionType: 'recovery_full_body',
    goalSummary: '重新覆盖主要肌群，找回动作节奏。',
    coachMessage: '今天动作稳定优先，每组保留约 3 次余力。',
    estimatedMinutes: exerciseCount == exercises.length && minutes > 68
        ? 68
        : minutes,
    intensityGuidance: '每组保留约 3 次余力；动作稳定优先。',
    source: 'local_fallback',
    exercises: exercises.take(exerciseCount).toList(),
  );
}
