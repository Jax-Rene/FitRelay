import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/coach_chat.dart';
import '../models/coach_memory.dart';
import '../models/course_import.dart';
import '../models/course_pack.dart';
import '../models/exercise_catalog.dart';
import '../models/exercise_preset.dart';
import '../models/user_profile.dart';
import '../models/workout_plan.dart';
import '../models/workout_record.dart';
import '../widgets/coach_companion.dart';
import 'account_preferences.dart';
import 'checkin_parser.dart';
import 'credential_store.dart';
import 'deep_core.dart';
import 'health_connect_service.dart';
import 'live_adjustment.dart';
import 'local_planner.dart';
import 'local_store.dart';
import 'training_remote_sync.dart';

class ApiClient implements TrainingRemoteSync, CoachRemoteSync {
  static const productionBaseUrl =
      'https://fitrelay-api.43-155-164-131.sslip.io';

  ApiClient({
    http.Client? client,
    String? baseUrl,
    this.onFallback,
    this.onUnauthorized,
    FitRelayStore? store,
    WorkoutPlanner? localPlanner,
    CredentialStore? credentialStore,
    this._healthService,
    this._appVersionReader,
    this._appVersionTimeout = _defaultAppVersionTimeout,
  }) : _client = client ?? http.Client(),
       baseUrl =
           baseUrl ??
           const String.fromEnvironment(
             'API_BASE_URL',
             defaultValue: productionBaseUrl,
           ),
       _store = store ?? FitRelayStore(),
       _localPlanner = localPlanner ?? const LocalWorkoutPlanner(),
       credentialStore = credentialStore ?? CredentialStore.instance;

  static const _keyAccessTokenOrigin = CredentialStore.prefKeyOrigin;
  static const _fallbackAppVersion = 'unknown';
  static const _defaultAppVersionTimeout = Duration(seconds: 2);
  // A sign-out from any HTTP client also invalidates the visible session.
  static final _expired = StreamController<void>.broadcast(sync: true);
  static Stream<void> get sessionExpired => _expired.stream;
  static const _keyLocalSessionActive = 'local_session_active';

  final http.Client _client;
  final String baseUrl;
  final void Function(Object error)? onFallback;
  final void Function()? onUnauthorized;
  final FitRelayStore _store;
  final WorkoutPlanner _localPlanner;
  final CredentialStore credentialStore;
  final HealthConnectService? _healthService;
  final Future<String?> Function()? _appVersionReader;
  final Duration _appVersionTimeout;
  int _authEpoch = 0;

  static const Map<String, String> _healthNumericFieldPermissions = {
    'sleep_minutes': HealthConnectStatus.readSleep,
    'deep_sleep_minutes': HealthConnectStatus.readSleep,
    'rem_sleep_minutes': HealthConnectStatus.readSleep,
    'workouts_last_7_days_count': HealthConnectStatus.readExercise,
    'workouts_last_7_days_minutes': HealthConnectStatus.readExercise,
    'steps_today': HealthConnectStatus.readSteps,
    'active_calories_today': HealthConnectStatus.readActiveCaloriesBurned,
    'resting_heart_rate_bpm': HealthConnectStatus.readRestingHeartRate,
  };

  /// Evaluates current-account Health Connect access immediately before use.
  /// Cloud sharing requires active session, per-account opt-in, valid consent,
  /// live OS grant, and per-metric permission authorization; raw workout titles
  /// are always stripped.
  Future<({bool localSleep, Map<String, dynamic>? Function()? cloud})>
  _resolveHealthForRequest(
    Map<String, dynamic>? rawContext, {
    HealthConnectService? healthService,
  }) async {
    final epoch = AccountPreferences.currentEpoch;
    if (rawContext == null || rawContext.isEmpty) {
      return (localSleep: false, cloud: null);
    }
    final prefs = await SharedPreferences.getInstance();
    final acct = await AccountPreferences.resolve(prefs);
    const consentKey = MethodChannelHealthConnectService.consentKey;
    if (acct.isSignedOut ||
        !acct.isStillActive(prefs) ||
        (acct.isScoped && acct.getBool(consentKey) != true)) {
      return (localSleep: false, cloud: null);
    }
    final service = healthService ?? _healthService;
    HealthConnectStatus? liveStatus;
    if (service != null) {
      try {
        liveStatus = await service.getStatus();
      } catch (_) {
        liveStatus = HealthConnectStatus.unavailable;
      }
    } else {
      liveStatus = await MethodChannelHealthConnectService.checkLiveStatus(
        prefs: prefs,
        accountPrefs: acct,
      );
    }
    final live = liveStatus == null
        ? null
        : (liveStatus.isAvailable && liveStatus.granted);
    final consent = acct.getBool(consentKey) == true;
    final localOk =
        (live ?? (!acct.isScoped || consent)) &&
        acct.isStillActive(prefs) &&
        (!acct.isScoped || consent) &&
        epoch == AccountPreferences.currentEpoch;
    if (!localOk) return (localSleep: false, cloud: null);
    final localSleep =
        liveStatus == null ||
        liveStatus.allowsPermission(HealthConnectStatus.readSleep);
    bool mayShare() =>
        live == true &&
        acct.isScoped &&
        acct.isStillActive(prefs) &&
        epoch == AccountPreferences.currentEpoch &&
        acct.getBool(consentKey) == true &&
        acct.getBool(FitRelayStore.healthCloudSharingEnabledKey) == true;
    if (!mayShare() || liveStatus == null) {
      return (localSleep: localSleep, cloud: null);
    }

    // Restrict outbound shape and enforce per-permission grants even for a
    // caller-provided greeting context; unknown partial sets fail closed.
    final summary = <String, dynamic>{
      for (final entry in _healthNumericFieldPermissions.entries)
        if (liveStatus.allowsPermission(entry.value) &&
            rawContext[entry.key] is num)
          entry.key: rawContext[entry.key],
    };
    if (liveStatus.allowsPermission(HealthConnectStatus.readExercise)) {
      final workout = rawContext['latest_workout'];
      if (workout is Map) {
        final latest = <String, dynamic>{
          for (final key in const ['duration_minutes', 'hours_ago'])
            if (workout[key] is num) key: workout[key],
        };
        if (latest.isNotEmpty) summary['latest_workout'] = latest;
      }
    }
    // Recheck after the async credential lookup, right before encoding.
    return (
      localSleep: localSleep,
      cloud: summary.isEmpty ? null : () => mayShare() ? summary : null,
    );
  }

  static String _normalizeOrigin(String url) =>
      CredentialStore.normalizeOrigin(url);

  Uri _endpointUri(
    List<String> pathSegments, {
    Map<String, String>? queryParameters,
  }) {
    final baseUri = CredentialStore.tryParseOriginUri(baseUrl);
    if (baseUri == null) {
      throw const FormatException('Invalid HTTP(S) base URL');
    }
    return Uri(
      scheme: baseUri.scheme,
      host: baseUri.host,
      port: baseUri.hasPort ? baseUri.port : null,
      pathSegments: [...baseUri.pathSegments, ...pathSegments],
      queryParameters: queryParameters,
    );
  }

  /// Clears stored credentials for this client and cancels any in-flight login
  /// from persisting stale state after logout.
  Future<void> clearLocalCredentials() async {
    _authEpoch++;
    _courseArt.clear();
    final preferences = await SharedPreferences.getInstance();
    await AccountPreferences.signOut(
      preferences,
      credentialStore: credentialStore,
    );
  }

  Future<({String token, String tokenRef})> _readAuthCredential() async {
    final preferences = await SharedPreferences.getInstance();
    if (preferences.getBool(_keyLocalSessionActive) == false ||
        preferences.getString(AccountIdentity.sessionStatePrefKey) ==
            AccountPreferences.signedOutState) {
      throw const ApiException('当前未登录，请先输入访问密钥登录', 401);
    }
    if (!CredentialStore.hasCredentialMarker(preferences)) {
      throw const ApiException('缺少访问凭证，请先输入访问密钥登录', 401);
    }
    final cachedOrigin = preferences.getString(_keyAccessTokenOrigin)?.trim();
    final normalizedCached = cachedOrigin == null
        ? ''
        : _normalizeOrigin(cachedOrigin);
    final normalizedBase = _normalizeOrigin(baseUrl);
    if (normalizedCached.isEmpty ||
        normalizedBase.isEmpty ||
        normalizedCached != normalizedBase) {
      throw const ApiException('当前登录凭证与服务器不匹配，请重新登录', 401);
    }
    final result = await credentialStore.readToken(
      preferences,
      expectedOrigin: baseUrl,
    );
    if (result.status == CredentialReadStatus.storageError) {
      throw const ApiException('安全存储暂不可用，请重新登录', 401);
    }
    if (!result.hasToken) {
      throw const ApiException('缺少访问凭证，请先输入访问密钥登录', 401);
    }
    return (token: result.token!, tokenRef: result.tokenRef!);
  }

  Future<String> _token() async => (await _readAuthCredential()).token;

  Future<void> _handleUnauthorized(
    String rejectedToken,
    String rejectedRef,
  ) async {
    final startEpoch = _authEpoch;
    final preferences = await SharedPreferences.getInstance();
    // Only invalidate if the rejected token/ref is still active for this
    // origin, preventing stale 401 responses from wiping a newer login session.
    final invalidated = await credentialStore.clearTokenIfMatches(
      preferences,
      expectedToken: rejectedToken,
      expectedRef: rejectedRef,
      expectedOrigin: baseUrl,
      isCancelled: () => startEpoch != _authEpoch,
    );
    if (!invalidated || startEpoch != _authEpoch) {
      return;
    }
    _authEpoch++;
    await AccountPreferences.signOut(
      preferences,
      credentialStore: credentialStore,
      clearCredentials: false,
    );
    _expired.add(null);
    onUnauthorized?.call();
  }

  Future<http.Response> _sendAuthed(
    Future<http.Response> Function(String token) request,
  ) async {
    final cred = await _readAuthCredential();
    final response = await request(cred.token);
    if (response.statusCode == 401) {
      await _handleUnauthorized(cred.token, cred.tokenRef);
    }
    return response;
  }

  Future<String> _resolveAppVersion(Future<String?> Function() reader) async {
    try {
      final version = (await reader().timeout(_appVersionTimeout))?.trim();
      if (version != null && version.isNotEmpty) {
        return version;
      }
    } catch (_) {
      // Version lookup is best-effort and must not block login.
    }
    return _fallbackAppVersion;
  }

  Future<void> loginWithApiKey(String apiKey) async {
    final trimmed = apiKey.trim();
    if (trimmed.isEmpty) {
      throw const ApiException('请输入访问密钥', 400);
    }
    final loginEpoch = ++_authEpoch;
    final reader = _appVersionReader;
    final appVersion = reader == null
        ? _fallbackAppVersion
        : await _resolveAppVersion(reader);
    if (loginEpoch != _authEpoch) {
      throw const ApiException('登录状态已变更，请重试', 409);
    }
    http.Response response;
    try {
      response = await _client
          .post(
            _endpointUri(const ['v1', 'installations']),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'invite_code': trimmed,
              'platform': 'android',
              'app_version': appVersion,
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
    final token = (payload['access_token'] as String?)?.trim() ?? '';
    if (token.isEmpty) {
      throw const ApiException('服务器未返回有效访问凭证，请重试', 502);
    }
    if (loginEpoch != _authEpoch) {
      throw const ApiException('登录状态已变更，请重试', 409);
    }
    final preferences = await SharedPreferences.getInstance();
    if (loginEpoch != _authEpoch) {
      throw const ApiException('登录状态已变更，请重试', 409);
    }
    final String? savedRef;
    try {
      savedRef = await credentialStore.saveToken(
        preferences,
        token: token,
        origin: baseUrl,
        beforeCommit: () async {
          // Read and attribute legacy ownership while the old markers still
          // belong together. Never pair a new token with the previous profile.
          await AccountPreferences.attributeProvablyOwnedLegacyData(
            preferences,
            expectedOrigin: baseUrl,
          );
          if (loginEpoch != _authEpoch) return;
          if (!await preferences.setBool(_keyLocalSessionActive, false)) {
            await preferences.reload();
            throw const CredentialStorageException('无法更新登录状态');
          }
        },
        isCancelled: () => loginEpoch != _authEpoch,
      );
    } on CredentialStorageException {
      throw const ApiException('安全存储暂不可用，无法保存登录凭证，请重试', 500);
    }
    if (savedRef == null || loginEpoch != _authEpoch) {
      if (savedRef != null) {
        await credentialStore.clearTokenIfRefMatches(
          preferences,
          expectedRef: savedRef,
        );
      }
      throw const ApiException('登录状态已变更，请重试', 409);
    }
    await AccountPreferences.activateForLogin(
      preferences,
      origin: baseUrl,
      apiKey: trimmed,
    );
    if (loginEpoch != _authEpoch) {
      final cleared = await credentialStore.clearTokenIfRefMatches(
        preferences,
        expectedRef: savedRef,
      );
      if (cleared) {
        await AccountPreferences.signOut(
          preferences,
          credentialStore: credentialStore,
          clearCredentials: false,
        );
      }
      throw const ApiException('登录状态已变更，请重试', 409);
    }
  }

  Future<String> transcribeAudio(
    String audioBase64, {
    String mimeType = 'audio/m4a',
  }) async {
    final cred = await _readAuthCredential();
    http.Response response;
    try {
      response = await _client
          .post(
            _endpointUri(const ['v1', 'coach', 'transcribe']),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer ${cred.token}',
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
    if (response.statusCode == 401) {
      await _handleUnauthorized(cred.token, cred.tokenRef);
    }
    if (response.statusCode != 200) {
      String message = response.statusCode == 401
          ? '登录凭证已失效，请重新登录'
          : '语音识别暂时不可用，请先使用文字输入';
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

  Uri liveTranscribeWebSocketUri() {
    final baseUri = CredentialStore.tryParseOriginUri(baseUrl);
    if (baseUri == null) {
      throw const FormatException('Invalid HTTP(S) base URL');
    }
    final wsScheme = baseUri.scheme == 'https' ? 'wss' : 'ws';
    return Uri(
      scheme: wsScheme,
      host: baseUri.host,
      port: baseUri.hasPort ? baseUri.port : null,
      pathSegments: [
        ...baseUri.pathSegments,
        'v1',
        'coach',
        'transcribe',
        'live',
      ],
    );
  }

  Map<String, String> liveTranscribeWebSocketHeaders(String token) => {
    'Authorization': 'Bearer $token',
  };

  Future<PlanGenerationResult> generatePlanResult(
    String rawText, {
    int? overrideMinutes,
    int? overrideEnergy,
    List<String>? wantedFocus,
    List<String>? avoidedFocus,
    List<String>? painAreas,
    HealthSnapshot? healthSnapshot,
    HealthConnectService? healthService,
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
    final exercisePrefs = await _store.loadExercisePreferences(
      records: history,
    );
    final daysSinceLast = _daysSinceLastWorkout(history, now);

    final profileContext = _profileContext(profileModel, memories);
    final homeOnly = isHomeTrainingEnvironment(profileModel.defaultEnvironment);
    // Compute full untruncated constraints and preferences locally so the
    // 30-item outbound profileContext cap never drops real safety constraints.
    final constraints = collectProfileConstraints(profileModel, memories);
    final preferences = collectProfilePreferences(profileModel, memories);
    final sessionAvoidRunning = isAvoidRunningPreference(parsed.rawText);
    final avoidRunning =
        hasAvoidRunningInPreferences(preferences) || sessionAvoidRunning;
    final sessionAvoidCardio =
        parsed.avoidedFocus.contains('cardio') ||
        isAvoidCardioPreference(parsed.rawText);
    final constraintAvoidsCardio = hasAvoidCardioInConstraints(constraints);
    final preferenceAvoidsCardio = hasAvoidCardioInPreferences(preferences);
    final explicitCardio =
        !sessionAvoidCardio &&
        !constraintAvoidsCardio &&
        parsed.wantedFocus.contains('cardio');
    final effectiveAvoidCardio =
        sessionAvoidCardio ||
        constraintAvoidsCardio ||
        (preferenceAvoidsCardio && !explicitCardio);
    final effectivePreferences = explicitCardio && preferenceAvoidsCardio
        ? preferences.where((p) => !isAvoidCardioPreference(p)).toList()
        : preferences;
    if (explicitCardio && preferenceAvoidsCardio) {
      profileContext['preferences'] =
          (effectivePreferences.isEmpty
                  ? ['balanced_full_body']
                  : effectivePreferences)
              .take(30)
              .toList();
    }
    final candidatePreferences =
        avoidRunning && !effectivePreferences.contains('avoid_running')
        ? [...effectivePreferences, 'avoid_running']
        : effectivePreferences;
    final sessionAvoidedFocus = normalizeSessionAvoidedFocus([
      ...parsed.avoidedFocus,
      if (sessionAvoidCardio) 'cardio',
    ]);
    final sessionBlockedRiskTags = normalizeSessionBlockedRiskTags(
      parsed.painAreas,
    );
    final sessionMaxMinutes = normalizeSessionMaxMinutes(
      parsed.availableMinutes,
    );
    final effectiveAvoidedFocus = <String>[
      ...sessionAvoidedFocus,
      if (effectiveAvoidCardio && !sessionAvoidedFocus.contains('cardio'))
        'cardio',
    ];
    var outboundCheckIn = parsed;
    if (constraintAvoidsCardio) {
      final wanted = parsed.wantedFocus
          .where((area) => area != 'cardio')
          .toList();
      outboundCheckIn = parsed.copyWith(
        wantedFocus: wanted.isEmpty ? const ['full_body'] : wanted,
        avoidedFocus: {...parsed.avoidedFocus, 'cardio'}.toList(),
      );
    }
    final blockedTags = normalizeAreaToRiskTags([
      ...constraints,
      ...sessionBlockedRiskTags,
    ]);
    final avoidedMuscles = normalizeMusclesForAreas(effectiveAvoidedFocus);

    final frequent = exercisePrefs.frequentSlugsOrdered.where((slug) {
      if (homeOnly && !isHomeBodyweightExerciseSlug(slug)) return false;
      if (avoidRunning && isRunningText(slug)) return false;
      final muscle = isCardioExercise(slug) ? '有氧' : muscleForExercise(slug);
      if (avoidedMuscles.contains(muscle)) return false;
      if (blockedTags.intersection(riskTagsForSlug(slug)).isNotEmpty) {
        return false;
      }
      return true;
    }).toList();

    final healthGate = await _resolveHealthForRequest(
      healthSnapshot != null && healthSnapshot.hasAnyData
          ? healthSnapshot.toApiContext()
          : null,
      healthService: healthService,
    );

    final hasLowSleep =
        healthGate.localSleep &&
        healthSnapshot?.sleep != null &&
        healthSnapshot!.sleep!.totalMinutes > 0 &&
        healthSnapshot.sleep!.totalMinutes < 360;
    final effectiveEnergy = hasLowSleep
        ? (parsed.energyLevel > 2 ? 2 : parsed.energyLevel)
        : parsed.energyLevel;
    final style = trainingStyleFor(parsed);
    final candidateSlugs = style != null
        ? deepCoreCandidates(
            blockedTags: blockedTags,
            avoidedMuscles: avoidedMuscles,
            excluded: exercisePrefs.dislikedSlugs,
            gentle: effectiveEnergy <= 2 || (daysSinceLast ?? 0) >= 7,
          )
        : selectCandidateExerciseSlugs(
            avoidedAreas: parsed.painAreas.toSet(),
            constraints: constraints,
            preferences: candidatePreferences,
            wantedFocus: outboundCheckIn.wantedFocus,
            avoidedFocus: effectiveAvoidedFocus,
            frequentSlugs: frequent.toSet(),
            dislikedSlugs: exercisePrefs.dislikedSlugs,
            homeOnly: homeOnly,
            maxCount: 50,
          );

    WorkoutPlanningContext buildPlanningContext(String notice) =>
        WorkoutPlanningContext(
          profile: profileModel,
          parsedCheckIn: parsed.copyWith(energyLevel: effectiveEnergy),
          daysSinceLastWorkout: daysSinceLast,
          memories: memories,
          capabilities: capabilities,
          muscleStates: muscleStates,
          exercisePresets: exercisePresets,
          frequentSlugs: frequent.toSet(),
          dislikedSlugs: exercisePrefs.dislikedSlugs,
          fallbackNotice: notice,
        );

    if (style != null && !hasCoreMovement(candidateSlugs)) {
      return _localPlanner.generate(buildPlanningContext('当前限制下没有匹配的深层核心动作。'));
    }
    var serverResponded = false;
    try {
      final response = await _sendAuthed((token) {
        final health = healthGate.cloud?.call();
        return _client
            .post(
              _endpointUri(const ['v1', 'coach', 'plans']),
              headers: {
                'Content-Type': 'application/json',
                'Authorization': 'Bearer $token',
                if (health != null) 'X-FitRelay-Health-AI': '1',
              },
              body: jsonEncode({
                'request_id': 'req_${DateTime.now().microsecondsSinceEpoch}',
                'locale': 'zh-CN',
                'timezone': 'Asia/Shanghai',
                'catalog_version': 2,
                'profile': profileContext,
                'checkin': {
                  ...outboundCheckIn.toCheckInJson(daysSinceLast),
                  'training_style': ?style?.code,
                },
                'muscle_states': muscleStates
                    .map((state) => state.toApiJson(now))
                    .toList(),
                'exercise_capabilities': style != null
                    ? []
                    : _buildApiCapabilities(capabilities, exercisePresets, now),
                'health_context': ?health,
                if (style == null && frequent.isNotEmpty)
                  'frequent_exercise_slugs': frequent.take(30).toList(),
                if (exercisePrefs.dislikedSlugs.isNotEmpty)
                  'disliked_exercise_slugs': exercisePrefs.dislikedSlugs
                      .take(100)
                      .toList(),
                if (style == null) ...{
                  'preferred_sets_per_exercise': defaultStrengthSets,
                  'preferred_reps_per_set': defaultStrengthReps,
                },
                'available_exercise_slugs': candidateSlugs,
              }),
            )
            .timeout(const Duration(seconds: 35));
      });
      serverResponded = true;

      if (response.statusCode == 401) {
        throw const ApiException('登录凭证已失效，请重新登录', 401);
      }
      if (response.statusCode != 200) {
        throw ApiException('计划生成失败', response.statusCode);
      }
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      if (body['result_type'] == 'stop_and_seek_help') {
        return StopGuidanceResult(
          reasonCode: (body['reason_code'] as String?) ?? 'safety_stop',
          message: (body['message'] as String?) ?? '今天先不要训练。持续不适请咨询医生或康复师。',
        );
      }
      final plan = WorkoutPlan.fromEnvelope(body);
      if (plan.source != 'ai' && plan.source != 'repaired_ai') {
        final notice = _localPlanNotice('rule');
        final fallback = await _localPlanner.generate(
          buildPlanningContext(notice),
        );
        onFallback?.call(ApiException(notice, 200));
        return fallback;
      }
      if (style != null && !matchesDeepCorePlan(plan, candidateSlugs)) {
        const notice = '云端动作与本次深层核心目标不符，已改用垫上专项方案。';
        onFallback?.call(const ApiException(notice, 200));
        return _localPlanner.generate(buildPlanningContext(notice));
      }
      final hydrated = style != null
          ? plan.copyWith(
              title: style.title,
              trainingStyle: style,
              estimatedMinutes: estimatePlanMinutes(plan.exercises),
            )
          : applyExercisePresetsToPlan(
              plan,
              presets: exercisePresets,
              capabilities: capabilities,
            );
      final violation = _planViolationKind(
        hydrated,
        dislikedSlugs: exercisePrefs.dislikedSlugs,
        blockedTags: blockedTags,
        avoidedMuscles: avoidedMuscles,
        homeOnly: homeOnly,
        avoidRunning: avoidRunning,
        maxMinutes: parsed.availableMinutes,
      );
      if (violation != null) {
        final notice = _localPlanNotice(violation);
        final fallback = await _localPlanner.generate(
          buildPlanningContext(notice),
        );
        onFallback?.call(ApiException(notice, 200));
        return fallback;
      }
      // Defensive guard: never claim "距离上次训练已有 X 天" when user has zero history.
      final sanitized =
          daysSinceLast == null &&
              (hydrated.coachMessage.contains('距离上次训练') ||
                  hydrated.coachMessage.contains('久休') ||
                  hydrated.title.contains('久休'))
          ? hydrated.copyWith(
              title: hydrated.title
                  .replaceAll('久休重启·', '')
                  .replaceAll('久休', ''),
              coachMessage: '结合你今天的时间与状态，先以稳定可控的动作找到发力节奏，每组留有余力。',
            )
          : hydrated;
      return WorkoutPlanResult(
        sanitized.copyWith(
          sessionAvoidedFocus: sessionAvoidedFocus,
          sessionBlockedRiskTags: sessionBlockedRiskTags,
          sessionMaxMinutes: sessionMaxMinutes,
          sessionAvoidRunning: sessionAvoidRunning,
        ),
      );
    } catch (error) {
      // Do not swallow server-reported 401 login-expired errors into a fake plan.
      if (serverResponded && error is ApiException && error.statusCode == 401) {
        rethrow;
      }
      onFallback?.call(error);
      final kind =
          !serverResponded && error is ApiException && error.statusCode == 401
          ? 'unauthenticated'
          : serverResponded
          ? 'service'
          : 'connection';
      return _localPlanner.generate(
        buildPlanningContext(_localPlanNotice(kind)),
      );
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
    String? moodTag,
    String? selfNote,
    String? planTitle,
  }) async {
    final localComment = buildLocalCoachComment(
      completedSets: completedSets,
      moodTag: moodTag,
      selfNote: selfNote,
    );
    try {
      final response = await _sendAuthed(
        (token) => _client
            .post(
              _endpointUri(const ['v1', 'coach', 'summaries']),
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
                  if (moodTag != null && moodTag.isNotEmpty)
                    'mood_tag': moodTag,
                  if (selfNote != null && selfNote.isNotEmpty)
                    'self_note': selfNote,
                  if (planTitle != null && planTitle.isNotEmpty)
                    'plan_title': planTitle,
                },
                'comparable_history': comparableHistory,
              }),
            )
            .timeout(const Duration(seconds: 15)),
      );
      if (response.statusCode == 401) {
        throw const ApiException('登录凭证已失效，请重新登录', 401);
      }
      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final comment = (decoded['coach_comment'] as String?)?.trim();
        if (comment == null || comment.isEmpty) {
          decoded['coach_comment'] = localComment;
        }
        return decoded;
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
      'coach_comment': localComment,
      'grounded_facts': [localFact],
      'memory_candidates': const [],
      'source': 'local_fallback',
    };
  }

  /// Evaluates current-account weather opt-in immediately before use so a
  /// greeting never transmits or renders weather after opt-out or account switch.
  Future<String? Function()> _resolveWeatherForRequest(
    String? rawWeather, {
    int? expectedEpoch,
  }) async {
    final trimmed = rawWeather?.trim();
    if (trimmed == null || trimmed.isEmpty) return () => null;
    final epoch = expectedEpoch ?? AccountPreferences.currentEpoch;
    if (epoch != AccountPreferences.currentEpoch) return () => null;
    final prefs = await SharedPreferences.getInstance();
    final acct = await AccountPreferences.resolve(prefs);
    return () =>
        !acct.isSignedOut &&
            acct.isStillActive(prefs) &&
            epoch == AccountPreferences.currentEpoch &&
            acct.getBool(FitRelayStore.weatherSyncEnabledKey) == true
        ? trimmed
        : null;
  }

  Future<CoachGreetingResult> fetchCoachGreeting({
    required int localHour,
    required bool hasTodayWorkout,
    int? daysSinceLastWorkout,
    String? weather,
    Map<String, dynamic>? healthContext,
    Map<String, dynamic>? lastWorkout,
    HealthConnectService? healthService,
  }) async {
    final startEpoch = AccountPreferences.currentEpoch;
    bool isStaleEpoch() => startEpoch != AccountPreferences.currentEpoch;
    CoachGreetingResult buildNeutralFallback() =>
        buildLocalCoachGreeting(localHour: localHour, hasTodayWorkout: false);
    final healthGate = await _resolveHealthForRequest(
      healthContext,
      healthService: healthService,
    );
    if (isStaleEpoch()) return buildNeutralFallback();
    final weatherGate = await _resolveWeatherForRequest(
      weather,
      expectedEpoch: startEpoch,
    );
    CoachGreetingResult buildFallback() => isStaleEpoch()
        ? buildNeutralFallback()
        : buildLocalCoachGreeting(
            localHour: localHour,
            hasTodayWorkout: hasTodayWorkout,
            daysSinceLastWorkout: daysSinceLastWorkout,
            weather: weatherGate(),
            sleepMinutes: healthGate.localSleep
                ? (healthContext?['sleep_minutes'] as num?)?.toInt()
                : null,
            lastSelfNote: lastWorkout?['self_note'] as String?,
            topExercise: lastWorkout?['top_exercise'] as String?,
            topLoadKg: (lastWorkout?['top_load_kg'] as num?)?.toDouble(),
          );
    if (isStaleEpoch()) return buildNeutralFallback();
    try {
      final response = await _sendAuthed((token) async {
        // Recheck synchronously on every attempt (including token-refresh
        // retries) so a switched account never sends the previous user's data.
        if (isStaleEpoch()) {
          throw const _StaleAccountEpochException();
        }
        final health = healthGate.cloud?.call();
        final effectiveWeather = weatherGate();
        return _client
            .post(
              _endpointUri(const ['v1', 'coach', 'greeting']),
              headers: {
                'Content-Type': 'application/json',
                'Authorization': 'Bearer $token',
                if (health != null) 'X-FitRelay-Health-AI': '1',
              },
              body: jsonEncode({
                'request_id': 'greet_${DateTime.now().microsecondsSinceEpoch}',
                'local_hour': localHour,
                'has_today_workout': hasTodayWorkout,
                'days_since_last_workout': ?daysSinceLastWorkout,
                'weather': ?effectiveWeather,
                'health_context': ?health,
                'last_workout': ?lastWorkout,
              }),
            )
            .timeout(const Duration(seconds: 8));
      });
      if (isStaleEpoch()) return buildNeutralFallback();
      if (response.statusCode == 401) {
        throw const ApiException('登录凭证已失效，请重新登录', 401);
      }
      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final greeting = (decoded['greeting'] as String?)?.trim() ?? '';
        if (greeting.isNotEmpty) {
          final tag = (decoded['tag'] as String?)?.trim();
          return CoachGreetingResult(
            greeting: greeting,
            mood: CoachMood.fromCode(decoded['mood'] as String?),
            tag: tag != null && tag.isNotEmpty ? tag : buildFallback().tag,
            source: (decoded['source'] as String?) ?? 'ai',
          );
        }
      }
    } on _StaleAccountEpochException {
      return buildNeutralFallback();
    } catch (error) {
      if (isStaleEpoch()) return buildNeutralFallback();
      onFallback?.call(error);
    }
    return buildFallback();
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
    final homeOnly = isHomeTrainingEnvironment(profileModel.defaultEnvironment);
    final memories = await _store.confirmedMemories();
    final capabilities = await _store.loadCapabilities();
    final exercisePresets = await _store.loadExercisePresets();
    final exercisePrefs = await _store.loadExercisePreferences();
    final parsedRaw = (rawText != null && rawText.trim().isNotEmpty)
        ? CheckInParser.parse(rawText)
        : null;
    final thisAvoidedAreas = <String>{
      if (avoidArea != null && avoidArea.trim().isNotEmpty) avoidArea.trim(),
      ...?parsedRaw?.painAreas,
    };
    final thisAvoidedFocus = <String>[
      if (avoidArea != null && avoidArea.trim().isNotEmpty)
        ...CheckInParser.parse('不练${avoidArea.trim()}').avoidedFocus,
      ...?parsedRaw?.avoidedFocus,
    ];
    final mergedSessionAvoidedFocus = normalizeSessionAvoidedFocus([
      ...current.sessionAvoidedFocus,
      ...thisAvoidedFocus,
    ]);
    final mergedSessionBlockedRiskTags = normalizeSessionBlockedRiskTags([
      ...current.sessionBlockedRiskTags,
      ...thisAvoidedAreas,
    ]);
    final constraints = collectProfileConstraints(profileModel, memories);
    final blockedTags = normalizeAreaToRiskTags([
      ...constraints,
      ...mergedSessionBlockedRiskTags,
    ]);
    final preferences = collectProfilePreferences(profileModel, memories);
    final mergedSessionAvoidRunning =
        current.sessionAvoidRunning ||
        (rawText != null && isAvoidRunningPreference(rawText));
    final avoidRunning =
        hasAvoidRunningInPreferences(preferences) || mergedSessionAvoidRunning;
    final constraintAvoidsCardio = hasAvoidCardioInConstraints(constraints);
    final preferenceAvoidsCardio = hasAvoidCardioInPreferences(preferences);
    final explicitCardioInAdjust =
        !mergedSessionAvoidedFocus.contains('cardio') &&
        !constraintAvoidsCardio &&
        (parsedRaw?.wantedFocus.contains('cardio') ?? false);
    final effectiveAvoidCardio =
        mergedSessionAvoidedFocus.contains('cardio') ||
        constraintAvoidsCardio ||
        (preferenceAvoidsCardio && !explicitCardioInAdjust);
    final effectiveAvoidedFocus = <String>[
      ...mergedSessionAvoidedFocus,
      if (effectiveAvoidCardio && !mergedSessionAvoidedFocus.contains('cardio'))
        'cardio',
    ];
    final avoidedMuscles = normalizeMusclesForAreas(effectiveAvoidedFocus);
    final effectivePreferences =
        explicitCardioInAdjust && preferenceAvoidsCardio
        ? preferences.where((p) => !isAvoidCardioPreference(p)).toList()
        : preferences;
    final candidatePreferences =
        avoidRunning && !effectivePreferences.contains('avoid_running')
        ? [...effectivePreferences, 'avoid_running']
        : effectivePreferences;
    final effectiveCompletedIndices = <int>{
      for (final i in completedExerciseIndices)
        if (i >= 0 && i < current.exercises.length) i,
    };
    if (completedItemIds.isNotEmpty) {
      final completedIdSet = <String>{
        for (final id in completedItemIds)
          if (id.trim().isNotEmpty) id.trim(),
      };
      final coveredIds = <String>{};
      for (final i in effectiveCompletedIndices) {
        final id = current.exercises[i].itemId?.trim();
        if (id != null && id.isNotEmpty) coveredIds.add(id);
      }
      for (var i = 0; i < current.exercises.length; i++) {
        final id = current.exercises[i].itemId?.trim();
        if (id != null &&
            id.isNotEmpty &&
            completedIdSet.contains(id) &&
            coveredIds.add(id)) {
          effectiveCompletedIndices.add(i);
        }
      }
    }

    final explicitMaxMinutes = resolveAdjustmentMaxMinutes(
      type: type,
      remainingMinutes: remainingMinutes,
      rawText: rawText,
      currentExercises: current.exercises,
      completedExerciseIndices: effectiveCompletedIndices,
      currentSessionMaxMinutes: current.sessionMaxMinutes,
    );
    final nextSessionMaxMinutes =
        explicitMaxMinutes ??
        normalizeSessionMaxMinutes(current.sessionMaxMinutes);
    final isShortenRequest = type == 'shorten' || explicitMaxMinutes != null;
    // Keep timed mat exercises and completed slots intact during edits. The
    // generic adjustment API accepts the entire strength catalog.
    if (current.trainingStyle != null || trainingStyleFor(parsedRaw) != null) {
      return _localPlanner.adjust(
        current,
        WorkoutAdjustmentRequest(
          type: type,
          remainingMinutes: explicitMaxMinutes ?? remainingMinutes,
          targetItemId: targetItemId,
          avoidArea: avoidArea,
          rawText: rawText,
        ),
        completedExerciseIndices: effectiveCompletedIndices,
        constraints: constraints,
        dislikedSlugs: exercisePrefs.dislikedSlugs,
      );
    }
    final frequent = exercisePrefs.frequentSlugsOrdered.where((slug) {
      if (homeOnly && !isHomeBodyweightExerciseSlug(slug)) return false;
      if (avoidRunning && isRunningText(slug)) return false;
      final muscle = isCardioExercise(slug) ? '有氧' : muscleForExercise(slug);
      if (avoidedMuscles.contains(muscle)) return false;
      if (blockedTags.intersection(riskTagsForSlug(slug)).isNotEmpty) {
        return false;
      }
      return true;
    }).toList();
    final candidateSlugs = selectCandidateExerciseSlugs(
      avoidedAreas: {...thisAvoidedAreas, ...mergedSessionBlockedRiskTags},
      constraints: constraints,
      preferences: candidatePreferences,
      wantedFocus: const [],
      avoidedFocus: effectiveAvoidedFocus,
      frequentSlugs: frequent.toSet(),
      dislikedSlugs: exercisePrefs.dislikedSlugs,
      homeOnly: homeOnly,
      maxCount: 40,
    );

    var serverResponded = false;
    var fallbackKind = 'rule';
    try {
      final response = await _sendAuthed(
        (token) => _client
            .post(
              _endpointUri(const ['v1', 'coach', 'adjustments']),
              headers: {
                'Content-Type': 'application/json',
                'Authorization': 'Bearer $token',
              },
              body: jsonEncode({
                'request_id': 'req_${DateTime.now().microsecondsSinceEpoch}',
                'catalog_version': 2,
                'current_plan': current.toJson(includeLocal: false),
                'completed_item_ids': completedItemIds,
                'exercise_capabilities': _buildApiCapabilities(
                  capabilities,
                  exercisePresets,
                  DateTime.now(),
                ),
                'preferred_sets_per_exercise': defaultStrengthSets,
                'preferred_reps_per_set': defaultStrengthReps,
                if (frequent.isNotEmpty)
                  'frequent_exercise_slugs': frequent.take(30).toList(),
                if (exercisePrefs.dislikedSlugs.isNotEmpty)
                  'disliked_exercise_slugs': exercisePrefs.dislikedSlugs
                      .take(100)
                      .toList(),
                'available_exercise_slugs': candidateSlugs,
                'adjustment': {
                  'type': type,
                  'remaining_minutes': ?explicitMaxMinutes,
                  'target_item_id': ?targetItemId,
                  if (avoidArea != null && avoidArea.isNotEmpty)
                    'avoid_area': avoidArea,
                  if (rawText != null && rawText.isNotEmpty)
                    'raw_text': rawText,
                },
              }),
            )
            .timeout(const Duration(seconds: 25)),
      );
      serverResponded = true;
      if (response.statusCode == 401) {
        throw const ApiException('登录凭证已失效，请重新登录', 401);
      }
      if (response.statusCode == 200) {
        final body = jsonDecode(response.body) as Map<String, dynamic>;
        final plan = WorkoutPlan.fromEnvelope(body);
        if (plan.source == 'ai' || plan.source == 'repaired_ai') {
          final hydrated = (!isShortenRequest && type != 'reduce_intensity')
              ? applyExercisePresetsToPlan(
                  plan,
                  presets: exercisePresets,
                  capabilities: capabilities,
                  skipSlugs: current.exercises.map((e) => e.slug).toSet(),
                )
              : plan;
          final preservedCompletedSlots = matchPreservedCompletedSlots(
            sentExercises: current.exercises,
            adjustedExercises: hydrated.exercises,
            oldCompletedIndices: effectiveCompletedIndices,
            isLocalFallback: false,
          );
          final violation = _planViolationKind(
            hydrated,
            dislikedSlugs: exercisePrefs.dislikedSlugs,
            blockedTags: blockedTags,
            avoidedMuscles: avoidedMuscles,
            homeOnly: homeOnly,
            avoidRunning: avoidRunning,
            maxMinutes: nextSessionMaxMinutes,
            checkNominalMinutes: preservedCompletedSlots.isEmpty,
            skip: (i, _) => preservedCompletedSlots.contains(i),
          );
          if (violation == null) {
            return hydrated.copyWith(
              sessionAvoidedFocus: mergedSessionAvoidedFocus,
              sessionBlockedRiskTags: mergedSessionBlockedRiskTags,
              sessionMaxMinutes: nextSessionMaxMinutes,
              clearSessionMaxMinutes: nextSessionMaxMinutes == null,
              sessionAvoidRunning: mergedSessionAvoidRunning,
            );
          }
          fallbackKind = violation;
        } else {
          fallbackKind = 'rule';
        }
        onFallback?.call(
          ApiException(_localPlanNotice(fallbackKind, isAdjust: true), 200),
        );
      } else {
        throw ApiException('计划调整失败', response.statusCode);
      }
    } catch (error) {
      if (serverResponded && error is ApiException && error.statusCode == 401) {
        rethrow;
      }
      onFallback?.call(error);
      fallbackKind =
          !serverResponded && error is ApiException && error.statusCode == 401
          ? 'unauthenticated'
          : serverResponded
          ? 'service'
          : 'connection';
    }

    final adjusted = await _localPlanner.adjust(
      current,
      WorkoutAdjustmentRequest(
        type: type,
        remainingMinutes: explicitMaxMinutes ?? remainingMinutes,
        targetItemId: targetItemId,
        avoidArea: avoidArea,
        rawText: rawText,
        homeOnly: homeOnly,
        avoidRunning: avoidRunning,
        avoidCardio: effectiveAvoidCardio,
      ),
      completedExerciseIndices: effectiveCompletedIndices,
      constraints: {
        ...constraints,
        ...thisAvoidedAreas,
        ...mergedSessionBlockedRiskTags,
      },
      capabilities: capabilities,
      exercisePresets: exercisePresets,
      frequentSlugs: frequent.toSet(),
      dislikedSlugs: exercisePrefs.dislikedSlugs,
    );
    return adjusted.copyWith(
      fallbackNotice: _localPlanNotice(fallbackKind, isAdjust: true),
      sessionAvoidedFocus: mergedSessionAvoidedFocus,
      sessionBlockedRiskTags: mergedSessionBlockedRiskTags,
      sessionMaxMinutes: nextSessionMaxMinutes,
      clearSessionMaxMinutes: nextSessionMaxMinutes == null,
      sessionAvoidRunning: mergedSessionAvoidRunning,
    );
  }

  Future<WorkoutPlan> shortenPlan(WorkoutPlan current, int minutes) =>
      adjustPlan(
        current,
        type: 'shorten',
        remainingMinutes: minutes,
        rawText: '临时只剩 $minutes 分钟。',
      );

  /// Only transcribe. A later user action saves individual reviewed drafts.
  Future<List<ImportDraft>> recognizeCourses({
    required String text,
    required List<String> jpegImages,
  }) async {
    final epoch = AccountPreferences.currentEpoch;
    final cred = await _readAuthCredential();
    if (epoch != AccountPreferences.currentEpoch) {
      throw const ApiException('登录账号已变化，请重新导入', 401);
    }
    http.Response response;
    try {
      response = await _client
          .post(
            _endpointUri(const ['v1', 'course-packs', 'preview']),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer ${cred.token}',
            },
            body: jsonEncode({
              'text': text.trim(),
              'images': [
                for (final data in jpegImages)
                  {'mime_type': 'image/jpeg', 'data': data},
              ],
            }),
          )
          .timeout(const Duration(seconds: 55));
    } catch (_) {
      throw const ApiException('识别超时或网络不可用，可保留内容重试', 0);
    }
    if (epoch != AccountPreferences.currentEpoch) {
      throw const ApiException('登录账号已变化，请重新导入', 401);
    }
    if (response.statusCode == 401) {
      await _handleUnauthorized(cred.token, cred.tokenRef);
      throw const ApiException('登录已失效，请重新登录', 401);
    }
    if (response.statusCode != 200) {
      final message = switch (response.statusCode) {
        413 => '图片过大，请裁剪后重试',
        429 => '识别请求较多，请稍后重试',
        404 || 405 => '服务端暂未支持导入，请更新服务后重试',
        _ => '本次识别未完成，请重试或分次导入',
      };
      String? hint;
      try {
        final body = jsonDecode(utf8.decode(response.bodyBytes));
        if (body['error']['message'] is String) hint = body['error']['message'];
      } catch (_) {}
      throw ApiException(
        hint != null && hint.isNotEmpty && hint.length < 160 ? hint : message,
        response.statusCode,
      );
    }
    try {
      return ImportDraft.parse(jsonDecode(utf8.decode(response.bodyBytes)));
    } catch (_) {
      throw const ApiException('识别结果不完整，请重试或换一张截图', 502);
    }
  }

  // Match the server's JSON encoding of ordered slugs, including the
  // HTML-sensitive characters that Go escapes in JSON strings.
  static String coverSource(WorkoutCoursePack pack) {
    final slugs = jsonEncode(pack.exercises.map((e) => e.slug).toList())
        .replaceAll('&', r'\u0026')
        .replaceAll('<', r'\u003c')
        .replaceAll('>', r'\u003e')
        .replaceAll('\u2028', r'\u2028')
        .replaceAll('\u2029', r'\u2029');
    return sha256.convert(utf8.encode(slugs)).toString();
  }

  final _courseArt = <(int, String, String), Future<Uint8List?>>{};
  int _coverRevision = 0;

  // A queued offline save keeps the original timestamp and movement list.
  // Revisit a missing photo on the store rebuild that follows a successful PUT.
  int get courseCoverRevision => _coverRevision;

  /// Shares pending downloads between Home and Courses. A missing cover
  /// must be retriable after offline edits have synced.
  Future<Uint8List?> fetchCourseCover(WorkoutCoursePack pack) {
    if (pack.isBuiltIn ||
        pack.exercises.isEmpty ||
        AccountPreferences.isTransitioning) {
      return Future.value(null);
    }
    final epoch = AccountPreferences.currentEpoch;
    final key = (epoch, pack.id, coverSource(pack));
    _courseArt.removeWhere((other, _) => other.$1 != epoch);
    final cached = _courseArt.remove(key);
    if (cached != null) return _courseArt[key] = cached;
    if (_courseArt.length >= 20) _courseArt.remove(_courseArt.keys.first);
    late final Future<Uint8List?> request;
    request = _readCourseCover(key).then((bytes) {
      if (bytes == null && identical(_courseArt[key], request)) {
        _courseArt.remove(key);
      }
      return bytes;
    });
    return _courseArt[key] = request;
  }

  Future<Uint8List?> _readCourseCover((int, String, String) key) async {
    final (epoch, id, signature) = key;
    bool active() =>
        epoch == AccountPreferences.currentEpoch &&
        !AccountPreferences.isTransitioning;
    try {
      for (var attempt = 0; attempt < 5 && active(); attempt++) {
        final response = await _sendAuthed((token) {
          if (!active()) throw StateError('Account changed');
          return _client
              .get(
                _endpointUri(['v1', 'course-packs', id, 'cover']),
                headers: {'Authorization': 'Bearer $token'},
              )
              .timeout(const Duration(seconds: 21));
        });
        if (!active()) return null;
        if (response.statusCode == 202 && attempt < 4) {
          await Future<void>.delayed(const Duration(seconds: 2));
          continue;
        }
        final bytes = response.bodyBytes;
        if (response.statusCode != 200 ||
            response.headers['x-cover-source'] != signature ||
            response.headers['content-type'] != 'image/jpeg' ||
            bytes.length > 1 << 20 ||
            bytes.length < 4 ||
            bytes[0] != 0xff ||
            bytes[1] != 0xd8) {
          return null;
        }
        return bytes;
      }
    } catch (_) {
      // A missing photo never prevents opening or starting a course.
    }
    return null;
  }

  @override
  Future<List<WorkoutCoursePack>> fetchCoursePacks() async {
    final response = await _sendAuthed(
      (token) => _client
          .get(
            _endpointUri(const ['v1', 'course-packs']),
            headers: {'Authorization': 'Bearer $token'},
          )
          .timeout(const Duration(seconds: 12)),
    );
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
    final epoch = AccountPreferences.currentEpoch;
    final response = await _sendAuthed(
      (token) => _client
          .put(
            _endpointUri(['v1', 'course-packs', pack.id]),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode(pack.toJson()),
          )
          .timeout(const Duration(seconds: 12)),
    );
    if (response.statusCode != 200) {
      throw ApiException('无法保存课程包到云端', response.statusCode);
    }
    if (epoch == AccountPreferences.currentEpoch) {
      _courseArt.removeWhere((key, _) => key.$1 == epoch && key.$2 == pack.id);
      _coverRevision++;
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
    final response = await _sendAuthed(
      (token) => _client
          .patch(
            _endpointUri(['v1', 'course-packs', id]),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode({
              'name': ?name,
              if (recordUse) 'record_use': true,
            }),
          )
          .timeout(const Duration(seconds: 12)),
    );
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
    final response = await _sendAuthed(
      (token) => _client
          .delete(
            _endpointUri(['v1', 'course-packs', id]),
            headers: {'Authorization': 'Bearer $token'},
          )
          .timeout(const Duration(seconds: 12)),
    );
    if (response.statusCode != 200 && response.statusCode != 404) {
      throw ApiException('无法删除云端课程包', response.statusCode);
    }
  }

  @override
  Future<Map<String, ExerciseTrainingPreset>> fetchExercisePresets() async {
    final response = await _sendAuthed(
      (token) => _client
          .get(
            _endpointUri(const ['v1', 'exercise-presets']),
            headers: {'Authorization': 'Bearer $token'},
          )
          .timeout(const Duration(seconds: 12)),
    );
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
    final response = await _sendAuthed(
      (token) => _client
          .put(
            _endpointUri(['v1', 'exercise-presets', slug]),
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
          .timeout(const Duration(seconds: 12)),
    );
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
    final response = await _sendAuthed(
      (token) => _client
          .delete(
            _endpointUri(['v1', 'exercise-presets', slug]),
            headers: {'Authorization': 'Bearer $token'},
          )
          .timeout(const Duration(seconds: 12)),
    );
    if (response.statusCode != 200 && response.statusCode != 404) {
      throw ApiException('无法删除云端动作预设', response.statusCode);
    }
  }

  @override
  Future<({List<CoachChatMessage> messages, List<CoachMemory> memories})>
  fetchCoachChat({int limit = 60}) async {
    final response = await _sendAuthed(
      (token) => _client
          .get(
            _endpointUri(
              const ['v1', 'coach', 'chat'],
              queryParameters: {'limit': '$limit'},
            ),
            headers: {'Authorization': 'Bearer $token'},
          )
          .timeout(const Duration(seconds: 12)),
    );
    if (response.statusCode != 200) {
      throw ApiException('无法读取 Kimo 对话记录', response.statusCode);
    }
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    final rawMsgs = (decoded['messages'] as List<dynamic>?) ?? const [];
    final rawMems = (decoded['memories'] as List<dynamic>?) ?? const [];
    return (
      messages: rawMsgs
          .whereType<Map<String, dynamic>>()
          .map(CoachChatMessage.fromJson)
          .where((m) => m.content.trim().isNotEmpty)
          .toList(),
      memories: rawMems
          .whereType<Map<String, dynamic>>()
          .map(CoachMemory.fromJson)
          .where((m) => m.content.trim().isNotEmpty)
          .toList(),
    );
  }

  @override
  Future<KimoChatTurnResult> sendCoachChat({
    required String message,
    required String clientMessageId,
    Map<String, dynamic>? context,
    List<CoachMemory> clientMemories = const [],
  }) async {
    try {
      final response = await _sendAuthed(
        (token) => _client
            .post(
              _endpointUri(const ['v1', 'coach', 'chat']),
              headers: {
                'Content-Type': 'application/json',
                'Authorization': 'Bearer $token',
              },
              body: jsonEncode({
                'request_id': 'chat_${DateTime.now().microsecondsSinceEpoch}',
                'client_message_id': clientMessageId,
                'message': message,
                'context': ?context,
                if (clientMemories.isNotEmpty)
                  'client_memories': clientMemories
                      .map((m) => m.toJson())
                      .toList(),
              }),
            )
            .timeout(const Duration(seconds: 18)),
      );
      if (response.statusCode == 401) {
        throw const ApiException('登录凭证已失效，请重新登录', 401);
      }
      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final userMap = decoded['user_message'] as Map<String, dynamic>?;
        final assistantMap =
            decoded['assistant_message'] as Map<String, dynamic>?;
        if (userMap != null && assistantMap != null) {
          final rawNew =
              (decoded['new_memories'] as List<dynamic>?) ?? const [];
          final rawAll = (decoded['memories'] as List<dynamic>?) ?? const [];
          return KimoChatTurnResult(
            userMessage: CoachChatMessage.fromJson(userMap),
            assistantMessage: CoachChatMessage.fromJson(assistantMap),
            newMemories: rawNew
                .whereType<Map<String, dynamic>>()
                .map(CoachMemory.fromJson)
                .toList(),
            memories: rawAll
                .whereType<Map<String, dynamic>>()
                .map(CoachMemory.fromJson)
                .toList(),
            source: (decoded['source'] as String?) ?? 'ai',
          );
        }
      }
    } catch (error) {
      onFallback?.call(error);
    }
    return buildLocalKimoChatReply(
      message: message,
      clientMessageId: clientMessageId,
      existingMemories: clientMemories,
    );
  }

  @override
  Future<void> clearCoachChat() async {
    final response = await _sendAuthed(
      (token) => _client
          .delete(
            _endpointUri(const ['v1', 'coach', 'chat']),
            headers: {'Authorization': 'Bearer $token'},
          )
          .timeout(const Duration(seconds: 12)),
    );
    if (response.statusCode != 200 && response.statusCode != 404) {
      throw ApiException('无法清空云端对话记录', response.statusCode);
    }
  }

  @override
  Future<List<CoachMemory>> fetchCoachMemories() async {
    final response = await _sendAuthed(
      (token) => _client
          .get(
            _endpointUri(const ['v1', 'coach', 'memories']),
            headers: {'Authorization': 'Bearer $token'},
          )
          .timeout(const Duration(seconds: 12)),
    );
    if (response.statusCode != 200) {
      throw ApiException('无法读取云端记忆', response.statusCode);
    }
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    final raw = (decoded['memories'] as List<dynamic>?) ?? const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(CoachMemory.fromJson)
        .where((m) => m.content.trim().isNotEmpty)
        .toList();
  }

  @override
  Future<CoachMemory> upsertCoachMemory(CoachMemory memory) async {
    final response = await _sendAuthed(
      (token) => _client
          .put(
            _endpointUri(['v1', 'coach', 'memories', memory.id]),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode(memory.toJson()),
          )
          .timeout(const Duration(seconds: 12)),
    );
    if (response.statusCode != 200) {
      throw ApiException('无法保存记忆到云端', response.statusCode);
    }
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    return CoachMemory.fromJson(decoded['memory'] as Map<String, dynamic>);
  }

  @override
  Future<void> deleteCoachMemory(String id) async {
    final response = await _sendAuthed(
      (token) => _client
          .delete(
            _endpointUri(['v1', 'coach', 'memories', id]),
            headers: {'Authorization': 'Bearer $token'},
          )
          .timeout(const Duration(seconds: 12)),
    );
    if (response.statusCode != 200 && response.statusCode != 404) {
      throw ApiException('无法删除云端记忆', response.statusCode);
    }
  }

  static Map<String, dynamic> _profileContext(
    UserProfile profileModel,
    List<CoachMemory> memories,
  ) {
    final experience = profileModel.experience;
    final note = profileModel.spokenIntroduction ?? '';
    final env = profileModel.defaultEnvironment;
    final profilePreferences = collectProfilePreferences(
      profileModel,
      memories,
    );
    if (profilePreferences.isEmpty) {
      profilePreferences.add('balanced_full_body');
    }

    final constraints = collectProfileConstraints(profileModel, memories);

    return {
      'primary_goal': note.contains('增肌')
          ? 'gradual_muscle_gain'
          : 'maintain_muscle',
      'experience_level': experience == '比较熟悉'
          ? 'experienced'
          : 'some_experience',
      'environment': isHomeTrainingEnvironment(env)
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

  static String? _planViolationKind(
    WorkoutPlan plan, {
    required Set<String> dislikedSlugs,
    required Set<String> blockedTags,
    required Set<String> avoidedMuscles,
    bool homeOnly = false,
    bool avoidRunning = false,
    int? maxMinutes,
    bool checkNominalMinutes = true,
    bool Function(int index, WorkoutExercise ex)? skip,
  }) {
    if (plan.exercises.isEmpty) return 'constraint';
    var hasBlocked = false;
    var hasEnvironmentMismatch = false;
    final checkedExercises = <WorkoutExercise>[];
    for (var i = 0; i < plan.exercises.length; i++) {
      final ex = plan.exercises[i];
      if (skip != null && skip(i, ex)) continue;
      checkedExercises.add(ex);
      if (containsExerciseSlug(dislikedSlugs, ex.slug)) return 'disliked';
      if ((avoidRunning && isRunningExercise(ex)) ||
          isExerciseBlocked(
            ex,
            blockedTags: blockedTags,
            avoidedMuscles: avoidedMuscles,
          )) {
        hasBlocked = true;
      }
      if (homeOnly && !isHomeBodyweightExerciseSlug(ex.slug)) {
        hasEnvironmentMismatch = true;
      }
    }
    if (hasBlocked) return 'constraint';
    if (hasEnvironmentMismatch) return 'environment';
    if (maxMinutes != null && maxMinutes > 0) {
      if (checkNominalMinutes && plan.estimatedMinutes > maxMinutes) {
        return 'duration';
      }
      if (checkedExercises.isNotEmpty &&
          estimatePlanMinutes(checkedExercises) > maxMinutes) {
        return 'duration';
      }
    }
    return null;
  }

  // Returns concise, truthful provenance copy for local rule-based plans.
  static String _localPlanNotice(String kind, {bool isAdjust = false}) {
    final action = isAdjust ? '调整今日安排' : '生成今日安排';
    return switch (kind) {
      'unauthenticated' => '当前未连接云端账号，已按本地规则为你$action。',
      'connection' => '暂时无法连接训练服务，已按本地规则为你$action。',
      'service' => '云端排课服务暂不可用，已按本地规则为你$action。',
      'disliked' => '原方案包含你已屏蔽的动作，已按你的偏好改为本地规则重新安排。',
      'constraint' => '原方案包含与你的关注部位或偏好冲突的动作，已按本地规则重新安排。',
      'environment' => '已用本地规则重新安排，居家训练无需专用器械。',
      'duration' =>
        isAdjust
            ? '原调整方案剩余用时超出本次目标时长，已按本地规则为你调整今日安排。'
            : '原方案预计用时超出本次可用时长，已按本地规则重新安排。',
      _ => isAdjust ? '当前由本地规则按你的要求完成本次调整。' : '当前由本地规则结合你的训练记录与偏好生成今日安排。',
    };
  }

  static int? _daysSinceLastWorkout(List<WorkoutRecord> history, DateTime now) {
    if (history.isEmpty) return null;
    return history.first.daysSinceCompletion(now);
  }
}

class _StaleAccountEpochException implements Exception {
  const _StaleAccountEpochException();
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

class CoachGreetingResult {
  const CoachGreetingResult({
    required this.greeting,
    required this.mood,
    required this.tag,
    this.source = 'local',
  });

  final String greeting;
  final CoachMood mood;
  final String tag;
  final String source;

  Map<String, dynamic> toJson() => {
    'greeting': greeting,
    'mood': mood.code,
    'tag': tag,
    'source': source,
  };

  factory CoachGreetingResult.fromJson(Map<String, dynamic> json) =>
      CoachGreetingResult(
        greeting: (json['greeting'] as String?)?.trim() ?? '',
        mood: CoachMood.fromCode(json['mood'] as String?),
        tag: (json['tag'] as String?)?.trim() ?? '陪练中',
        source: (json['source'] as String?) ?? 'local',
      );
}

CoachGreetingResult buildLocalCoachGreeting({
  required int localHour,
  required bool hasTodayWorkout,
  int? daysSinceLastWorkout,
  String? weather,
  int? sleepMinutes,
  String? lastSelfNote,
  String? topExercise,
  double? topLoadKg,
}) {
  if (hasTodayWorkout) {
    return const CoachGreetingResult(
      greeting: '今天已经把训练拿下了，剩下的时间安心吃饭休息就好。',
      mood: CoachMood.proud,
      tag: '已打卡',
    );
  }
  if (localHour >= 22 || localHour < 5) {
    return const CoachGreetingResult(
      greeting: '这么晚还准备动一动？别硬冲极限，活动开出点汗就挺好。',
      mood: CoachMood.night,
      tag: '深夜陪练',
    );
  }
  final note = lastSelfNote?.trim() ?? '';
  if (note.isNotEmpty) {
    final clipped = note.length > 18 ? '${note.substring(0, 18)}…' : note;
    return CoachGreetingResult(
      greeting: '上次你留了纸条「$clipped」，今天开练前记得先留意一下。',
      mood: CoachMood.ready,
      tag: '上次纸条',
    );
  }
  if (sleepMinutes != null && sleepMinutes > 0 && sleepMinutes < 360) {
    final hours = (sleepMinutes / 60).toStringAsFixed(1);
    return CoachGreetingResult(
      greeting: '昨晚只睡了约 $hours 小时，今天重量咱们先稳住，不拼极限。',
      mood: CoachMood.rest,
      tag: '轻一点练',
    );
  }
  if (daysSinceLastWorkout != null && daysSinceLastWorkout >= 5) {
    return CoachGreetingResult(
      greeting: '隔了 $daysSinceLastWorkout 天又见面啦，今天先拿轻一点的重量找找发力感。',
      mood: CoachMood.cheer,
      tag: '欢迎回来',
    );
  }
  if (topExercise != null &&
      topExercise.isNotEmpty &&
      topLoadKg != null &&
      topLoadKg > 0) {
    final loadText = topLoadKg % 1 == 0
        ? topLoadKg.toStringAsFixed(0)
        : topLoadKg.toStringAsFixed(1);
    return CoachGreetingResult(
      greeting: '上次 $topExercise 做到 $loadText kg，今天状态好咱们稳稳冲完 4 组。',
      mood: CoachMood.ready,
      tag: '状态在线',
    );
  }
  if (weather != null && weather.contains('雨')) {
    return const CoachGreetingResult(
      greeting: '外面下雨懒得出门也正常，真去了就先从热身慢慢活动开。',
      mood: CoachMood.wave,
      tag: '雨天开练',
    );
  }
  if (localHour < 11) {
    return const CoachGreetingResult(
      greeting: '早安！早起活动开，一整天状态都会顺很多。',
      mood: CoachMood.cheer,
      tag: '元气开练',
    );
  }
  if (localHour < 18) {
    return const CoachGreetingResult(
      greeting: '下午好，准备抽点时间给身体充个电吗？今天想练啥跟我说。',
      mood: CoachMood.wave,
      tag: '随时开练',
    );
  }
  return const CoachGreetingResult(
    greeting: '忙完一天来出点汗最解压了，跟我说说今晚有多少时间？',
    mood: CoachMood.wave,
    tag: '今晚陪练',
  );
}

String buildLocalCoachComment({
  required int completedSets,
  String? moodTag,
  String? selfNote,
}) {
  if (completedSets <= 0) {
    return '来都来了就已经赢一半，歇够了下次再接着练。';
  }
  final String base = switch (moodTag?.trim()) {
    'great' || '爽到了' => '听得出来今天练得很通透，回去好好吃一顿、早点睡。',
    'pumped' || '泵感拉满' => '这充血感值回票价了！拉伸一下肩背，让恢复更快点。',
    'steady' || '稳稳拿下' => '节奏稳稳当当就是最厉害的进步，下次继续保持这股劲儿。',
    'tough' || '勉强撑完' => '不太顺的一天也能扛完，这种日子其实最攒底气，记得多喝水早休息。',
    'light' || '活动了一下' => '不用每次都拼尽全力，把身体活动开、出点汗就已经很棒啦。',
    _ =>
      completedSets >= 12
          ? '今天这训练量挺足的，练完放松一下，明天会感觉身体更轻。'
          : '踏实把今天这一练落袋了，不着急，咱们一次次慢慢来。',
  };
  if (selfNote != null && selfNote.trim().isNotEmpty) {
    return '$base 小纸条我帮你收好啦，下次开练前会提醒你。';
  }
  return base;
}

String _normalizeMemoryKey(String value) =>
    value.toLowerCase().replaceAll(RegExp(r'[\s，。！？、；：,.!?;:]+'), '').trim();

KimoChatTurnResult buildLocalKimoChatReply({
  required String message,
  required String clientMessageId,
  List<CoachMemory> existingMemories = const [],
}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  final trimmed = message.trim();
  final userMsg = CoachChatMessage(
    id: clientMessageId,
    role: 'user',
    content: trimmed,
    createdAtMs: now,
  );

  // Recall branch
  if (trimmed.contains('记得') ||
      trimmed.contains('记忆') ||
      trimmed.contains('忘了')) {
    final reply = existingMemories.isEmpty
        ? '我目前还没有存下你的专属记忆呢～你可以直接告诉我喜欢的动作、不喜欢什么，或者哪儿需要多热身，Kimo 立刻帮你记好！'
        : '当然记得！Kimo 小本本上记着 ${existingMemories.length} 件事：${existingMemories.take(5).map((m) => m.content).join('、')}。以后聊天和排课我都会放在心上。';
    final assistantMsg = CoachChatMessage(
      id: 'msg_a_${now + 1}',
      role: 'assistant',
      content: reply,
      mood: existingMemories.isEmpty ? CoachMood.wave : CoachMood.proud,
      createdAtMs: now + 1,
    );
    return KimoChatTurnResult(
      userMessage: userMsg,
      assistantMessage: assistantMsg,
      newMemories: const [],
      memories: existingMemories,
      source: 'local_fallback',
    );
  }

  // Deterministic memory extraction from Chinese clauses
  final seenKeys = existingMemories
      .map((m) => _normalizeMemoryKey(m.content))
      .where((k) => k.isNotEmpty)
      .toSet();
  final extracted = <CoachMemory>[];
  void addMemory(MemoryType type, String raw) {
    if (extracted.length >= 3) return;
    var cleaned = raw.trim().replaceFirst(RegExp(r'^[：:,，、\s]+'), '');
    if (cleaned.length > 40) cleaned = cleaned.substring(0, 40).trim();
    if (cleaned.length < 3) return;
    final key = _normalizeMemoryKey(cleaned);
    if (key.isEmpty || seenKeys.contains(key)) return;
    if (key.length >= 4 &&
        seenKeys.any(
          (k) => k.length >= 4 && (k.contains(key) || key.contains(k)),
        )) {
      return;
    }
    seenKeys.add(key);
    final idx = extracted.length;
    extracted.add(
      CoachMemory(
        id: 'mem_kimo_${now}_$idx',
        type: type,
        content: cleaned,
        source: 'chat',
        confidence: 0.9,
        status: 'confirmed',
        createdAtMs: now,
        updatedAtMs: now,
      ),
    );
  }

  final constraintRe = RegExp(
    r'(膝盖|腰|右肩|左肩|肩膀|肩|手腕|脚踝|脖子|颈|背|胳膊|肘)[^，。！？,!?;；]*',
  );
  final dislikeRe = RegExp(r'(不喜欢|讨厌|不想做|不想练|别排|跳过)[^，。！？,!?;；]*');
  final habitRe = RegExp(
    r'(每周|一周|平时|习惯|通常|一般)[^，。！？,!?;；]*(练|健身|去|点|次|天)[^，。！？,!?;；]*',
  );
  final rememberRe = RegExp(
    r'(帮我记住|帮我记一下|帮我记|记住|记一下|记下来|别忘了)[：:,，\s]*([^。！？!?]+)',
  );

  for (final rawClause in trimmed.split(RegExp(r'[，。！？；,!?;]+'))) {
    final c = rawClause.trim();
    if (c.isEmpty) continue;
    final cm = constraintRe.firstMatch(c);
    if (cm != null &&
        (RegExp(r'[疼紧痛酸伤适热护久]').hasMatch(c) ||
            c.contains('注意') ||
            c.contains('热身'))) {
      addMemory(MemoryType.constraint, cm.group(0)!);
      continue;
    }
    final dm = dislikeRe.firstMatch(c);
    if (dm != null) {
      addMemory(MemoryType.preference, dm.group(0)!);
      continue;
    }
    final hm = habitRe.firstMatch(c);
    if (hm != null) {
      addMemory(MemoryType.habit, hm.group(0)!);
      continue;
    }
    final rm = rememberRe.firstMatch(c);
    if (rm != null && rm.group(2) != null) {
      addMemory(MemoryType.preference, rm.group(2)!);
      continue;
    }
  }

  String reply;
  CoachMood mood;
  if (extracted.isNotEmpty) {
    final summary = extracted.map((m) => m.content).join('、');
    if (trimmed.contains('疼') ||
        trimmed.contains('痛') ||
        trimmed.contains('不舒服') ||
        trimmed.contains('紧')) {
      mood = CoachMood.rest;
      reply = '收到，身体第一！Kimo 帮你记下「$summary」。今天训练前多活动一下，要是明显发疼就果断换动作或先休息。';
    } else {
      mood = CoachMood.cheer;
      reply = '好嘞，Kimo 已经拿小本本记下来啦：「$summary」。下次安排动作或者开练前我都会提醒你的！';
    }
  } else if (trimmed.contains('累') ||
      trimmed.contains('困') ||
      trimmed.contains('不想动')) {
    mood = CoachMood.rest;
    reply = '累的时候别硬扛啦～咱们可以减掉 1 组或者做个 20 分钟轻快版，活动开了就赚到；实在困就早点睡，恢复也是训练的一部分。';
  } else if (trimmed.contains('热身')) {
    mood = CoachMood.ready;
    reply = '简单高效的 3 分钟热身：先做 1 分钟肩/髋绕环，再拿很轻的重量做 1 组 12 次慢速找感觉，身体暖起来再加重量最稳！';
  } else if (trimmed.contains('晚安') || trimmed.contains('睡觉')) {
    mood = CoachMood.night;
    reply = '晚安呀～好好睡一觉让肌肉长一长，明天醒来精神满满再找 Kimo 玩。';
  } else if (existingMemories.isNotEmpty) {
    mood = CoachMood.wave;
    reply =
        '收到啦！Kimo 在听着呢（我还记得「${existingMemories.first.content}」）。想聊今天怎么练或调整动作，随时跟我说。';
  } else {
    mood = CoachMood.wave;
    reply = '收到啦！Kimo 在听着呢。想聊今天的训练节奏、动作替换，或者告诉我你的偏好让我记住，随时开口就好。';
  }

  final assistantMsg = CoachChatMessage(
    id: 'msg_a_${now + 1}',
    role: 'assistant',
    content: reply,
    mood: mood,
    extractedMemories: extracted,
    createdAtMs: now + 1,
  );
  return KimoChatTurnResult(
    userMessage: userMsg,
    assistantMessage: assistantMsg,
    newMemories: extracted,
    memories: [...extracted, ...existingMemories],
    source: 'local_fallback',
  );
}
