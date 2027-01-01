import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/credential_store.dart';
import 'package:suilian_ai/services/health_connect_service.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/services/update_service.dart';

class _SyncSendSpyClient extends http.BaseClient {
  _SyncSendSpyClient(this._inner);

  final http.Client _inner;
  int syncSendCalls = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    syncSendCalls++;
    return _inner.send(request);
  }
}

class _ToggleHealthService implements HealthConnectService {
  _ToggleHealthService({
    this.granted = true,
    this.grantedAll,
    this.grantedPermissions,
  });
  bool granted;
  bool? grantedAll;
  Set<String>? grantedPermissions;

  @override
  Future<HealthConnectStatus> getStatus() async => HealthConnectStatus(
    availability: HealthConnectAvailability.available,
    granted: granted,
    grantedAll: granted && (grantedAll ?? grantedPermissions == null),
    grantedPermissions: granted ? grantedPermissions : null,
  );

  @override
  Future<bool> requestPermissions() async => granted;
  @override
  Future<HealthSnapshot?> readRecentSummary() async => null;
  @override
  Future<HealthSnapshot?> cachedSummary() async => null;
  @override
  Future<void> openSettings() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('installs, authenticates and parses a server generated plan', () async {
    SharedPreferences.setMockInitialValues({});
    var installationCalled = false;
    String? sentInviteCode;
    var authorizationSeen = false;
    Object? fallbackError;
    Map<String, dynamic>? planRequest;
    final client = MockClient((request) async {
      if (request.url.path == '/v1/installations') {
        installationCalled = true;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        sentInviteCode = body['invite_code'] as String?;
        return http.Response(
          jsonEncode({
            'installation_id': 'ins_test',
            'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
          }),
          201,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      authorizationSeen =
          request.headers['Authorization'] ==
          'Bearer abcdefghijklmnopqrstuvwxyz1234567890';
      planRequest = jsonDecode(request.body) as Map<String, dynamic>;
      return http.Response(
        jsonEncode({
          'result_type': 'workout_plan',
          'request_id': 'req_test',
          'source': 'ai',
          'plan': {
            'plan_id': 'plan_test',
            'title': '恢复型全身训练',
            'goal_summary': '找回节奏',
            'coach_message': '动作稳定优先',
            'estimated_minutes': 40,
            'exercises': [
              {
                'exercise_slug': 'leg_press',
                'sets': 3,
                'reps_min': 10,
                'reps_max': 12,
                'rest_seconds': 90,
                'suggested_load_kg': 65,
                'cue': '保持稳定',
              },
            ],
          },
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });

    final api = ApiClient(
      client: client,
      baseUrl: 'http://api.test',
      onFallback: (error) => fallbackError = error,
    );
    await api.loginWithApiKey('TEST-API-KEY');
    final plan = await api.generatePlan('今天 40 分钟');

    expect(installationCalled, isTrue);
    expect(sentInviteCode, 'TEST-API-KEY');
    expect(authorizationSeen, isTrue);
    expect(fallbackError, isNull);
    expect(plan.estimatedMinutes, 40);
    expect(plan.exercises.single.name, '腿举');
    // Brand-new users with zero workout history omit days_since_last_workout
    // rather than fabricating a fake "30 days" gap.
    expect(
      (planRequest?['checkin']
          as Map<String, dynamic>)['days_since_last_workout'],
      isNull,
    );
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('access_token'), isNull);
    expect(preferences.getString('saved_api_key'), isNull);
    expect(preferences.getString(CredentialStore.prefKeyTokenRef), isNotEmpty);
    expect(
      preferences.getString(CredentialStore.prefKeyOrigin),
      'http://api.test',
    );
    expect(await api.authToken(), 'abcdefghijklmnopqrstuvwxyz1234567890');
  });

  test('uses saved onboarding context in plan requests', () async {
    SharedPreferences.setMockInitialValues({
      'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
      'access_token_origin': 'http://api.test',
      'profile_experience': '比较熟悉',
      'profile_limitation': '膝盖',
      'profile_note': '想增肌，偏好器械，不喜欢跑步。',
    });
    Map<String, dynamic>? planRequest;
    final client = MockClient((request) async {
      planRequest = jsonDecode(request.body) as Map<String, dynamic>;
      return http.Response(
        jsonEncode({
          'result_type': 'workout_plan',
          'request_id': 'req_profile',
          'source': 'repaired_ai',
          'plan': {
            'plan_id': 'plan_profile',
            'title': '个性化训练',
            'goal_summary': '安全完成训练',
            'coach_message': '动作稳定优先',
            'estimated_minutes': 30,
            'exercises': [
              {
                'exercise_slug': 'leg_press',
                'sets': 2,
                'reps_min': 10,
                'reps_max': 12,
                'rest_seconds': 90,
                'suggested_load_kg': 50,
                'cue': '保持稳定',
              },
            ],
          },
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });

    await ApiClient(
      client: client,
      baseUrl: 'http://api.test',
    ).generatePlan('今天 30 分钟');

    final profile = planRequest?['profile'] as Map<String, dynamic>;
    expect(profile['primary_goal'], 'gradual_muscle_gain');
    expect(profile['experience_level'], 'experienced');
    expect(profile['constraints'], contains('膝盖'));
    expect(
      profile['preferences'],
      containsAll(['machine_training', 'avoid_running']),
    );
  });

  test(
    'falls back to local planner when server returns deterministic fallback',
    () async {
      SharedPreferences.setMockInitialValues({
        'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
        'access_token_origin': 'https://api.test',
      });
      Object? reportedError;
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'result_type': 'workout_plan',
            'request_id': 'req_fallback',
            'source': 'deterministic_fallback',
            'plan': {
              'plan_id': 'plan_fallback',
              'title': '固定计划',
              'goal_summary': '固定内容',
              'coach_message': '固定内容',
              'estimated_minutes': 30,
              'exercises': [
                {
                  'exercise_slug': 'leg_press',
                  'sets': 3,
                  'reps_min': 10,
                  'reps_max': 12,
                  'rest_seconds': 90,
                  'cue': '保持稳定',
                },
              ],
            },
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );

      final plan = await ApiClient(
        client: client,
        baseUrl: 'https://api.test',
        onFallback: (error) => reportedError = error,
      ).generatePlan('今天 30 分钟');
      expect(plan.source, 'local_fallback');
      expect(plan.fallbackNotice, isNotNull);
      expect(plan.fallbackNotice, contains('本地规则'));
      expect(plan.fallbackNotice, isNot(contains('网络')));
      expect(plan.fallbackNotice, isNot(contains('离线')));
      expect(plan.fallbackNotice, isNot(contains('失败')));
      expect(plan.estimatedMinutes, lessThanOrEqualTo(30));
      expect(reportedError, isA<ApiException>());
    },
  );

  test(
    'returns StopGuidanceResult for high-risk input without calling network',
    () async {
      SharedPreferences.setMockInitialValues({});
      var networkCalled = false;
      final client = MockClient((_) async {
        networkCalled = true;
        return http.Response('{}', 500);
      });

      final result = await ApiClient(
        client: client,
        baseUrl: 'https://api.test',
      ).generatePlanResult('今天胸痛还有点眩晕，想练30分钟');

      expect(networkCalled, isFalse);
      expect(result, isA<StopGuidanceResult>());
    },
  );

  test(
    'sends rich candidate pool and parses stop_and_seek_help from server',
    () async {
      SharedPreferences.setMockInitialValues({
        'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
        'access_token_origin': 'https://api.test',
      });
      Map<String, dynamic>? sentBody;
      final client = MockClient((request) async {
        sentBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            'result_type': 'stop_and_seek_help',
            'request_id': 'req_stop',
            'reason_code': 'severe_pain_signal',
            'message': '建议先休息并咨询医生。',
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final result = await ApiClient(
        client: client,
        baseUrl: 'https://api.test',
      ).generatePlanResult('今天 40 分钟，想练全身');

      final slugs = sentBody?['available_exercise_slugs'] as List<dynamic>;
      expect(slugs.length, greaterThanOrEqualTo(20));
      expect(result, isA<StopGuidanceResult>());
      expect((result as StopGuidanceResult).reasonCode, 'severe_pain_signal');
    },
  );

  test('loginWithApiKey saves token and surfaces server errors', () async {
    SharedPreferences.setMockInitialValues({});
    final okClient = MockClient((request) async {
      expect(request.url.path, '/v1/installations');
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['invite_code'], 'MY-TEST-KEY');
      return http.Response(
        jsonEncode({
          'installation_id': 'ins_ok',
          'access_token': 'tok_saved_123456789012345678901234',
        }),
        201,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    await ApiClient(
      client: okClient,
      baseUrl: 'https://api.test',
    ).loginWithApiKey('  MY-TEST-KEY  ');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('access_token'), isNull);
    expect(prefs.getString('saved_api_key'), isNull);
    expect(prefs.getString('access_key_hint'), '••••-KEY');
    expect(prefs.getString(CredentialStore.prefKeyTokenRef), isNotEmpty);
    expect(prefs.getBool('local_session_active'), isTrue);

    final badClient = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'error': {'code': 'invalid_installation', 'message': 'API Key 无效'},
        }),
        400,
        headers: {'content-type': 'application/json; charset=utf-8'},
      ),
    );
    await expectLater(
      ApiClient(
        client: badClient,
        baseUrl: 'https://api.test',
      ).loginWithApiKey('WRONG'),
      throwsA(
        isA<ApiException>()
            .having((e) => e.statusCode, 'statusCode', 400)
            .having((e) => e.message, 'message', 'API Key 无效'),
      ),
    );
  });

  test('transcribeAudio returns text and surfaces 503 message', () async {
    SharedPreferences.setMockInitialValues({
      'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
      'access_token_origin': 'https://api.test',
    });
    final okClient = MockClient((request) async {
      expect(request.url.path, '/v1/coach/transcribe');
      return http.Response(
        jsonEncode({'transcript': '今天40分钟练背'}),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final text = await ApiClient(
      client: okClient,
      baseUrl: 'https://api.test',
    ).transcribeAudio(base64Encode([1, 2, 3]));
    expect(text, '今天40分钟练背');

    final unconfClient = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'error': {
            'code': 'voice_not_configured',
            'message': '服务端尚未配置 Gemini 语音密钥（GEMINI_API_KEY）',
          },
        }),
        503,
        headers: {'content-type': 'application/json; charset=utf-8'},
      ),
    );
    await expectLater(
      ApiClient(
        client: unconfClient,
        baseUrl: 'https://api.test',
      ).transcribeAudio(base64Encode([1, 2, 3])),
      throwsA(
        isA<ApiException>()
            .having((e) => e.statusCode, 'statusCode', 503)
            .having((e) => e.message, 'message', contains('GEMINI_API_KEY')),
      ),
    );
  });

  test(
    'fails locally without demo fallback or re-activation when signed out, missing token, or wrong origin',
    () async {
      final cases = <String, Map<String, Object>>{
        'empty credentials': {},
        'saved_api_key without access_token': {
          'saved_api_key': 'SOMEONE-ELSE-KEY',
          'local_session_active': true,
        },
        'signed out session': {
          'access_token': 'tok_signed_out',
          'access_token_origin': 'https://api.test',
          'saved_api_key': 'OLD-KEY',
          'local_session_active': false,
        },
        'mismatched origin': {
          'access_token': 'tok_other_origin',
          'access_token_origin': 'https://other.api',
          'saved_api_key': 'OTHER-KEY',
          'local_session_active': true,
        },
      };

      for (final entry in cases.entries) {
        SharedPreferences.setMockInitialValues(entry.value);
        var networkCalls = 0;
        Object? fallbackErr;
        final client = MockClient((_) async {
          networkCalls++;
          return http.Response('{}', 500);
        });
        final api = ApiClient(
          client: client,
          baseUrl: 'https://api.test',
          onFallback: (err) => fallbackErr = err,
        );

        await expectLater(
          api.authToken(),
          throwsA(
            isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401),
          ),
          reason: entry.key,
        );
        await expectLater(
          api.fetchCoursePacks(),
          throwsA(
            isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401),
          ),
          reason: entry.key,
        );
        final plan = await api.generatePlan('今天 30 分钟');
        expect(plan.source, 'local_fallback', reason: entry.key);
        expect(fallbackErr, isA<ApiException>(), reason: entry.key);
        expect(networkCalls, 0, reason: entry.key);
      }
    },
  );

  test(
    'handles 401 by invalidating stale token once without looping re-activation or clobbering newer login',
    () async {
      SharedPreferences.setMockInitialValues({
        'access_token': 'stale_token_1',
        'access_token_origin': 'https://api.test',
        'saved_api_key': 'REVOKED-KEY',
        'local_session_active': true,
      });

      final paths = <String>[];
      var unauthorizedCount = 0;
      final client = MockClient((request) async {
        paths.add(request.url.path);
        return http.Response(
          jsonEncode({
            'error': {'code': 'unauthorized', 'message': '访问凭证无效。'},
          }),
          401,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final api = ApiClient(
        client: client,
        baseUrl: 'https://api.test',
        onUnauthorized: () => unauthorizedCount++,
      );

      await expectLater(
        api.fetchCoursePacks(),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401),
        ),
      );
      expect(paths, ['/v1/course-packs']);
      expect(unauthorizedCount, 1);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('access_token'), isNull);
      expect(prefs.getString(CredentialStore.prefKeyTokenRef), isNull);
      expect(prefs.getString('access_token_origin'), isNull);
      expect(prefs.getBool('local_session_active'), isFalse);

      // Subsequent request fails locally without hitting network or /v1/installations.
      await expectLater(
        api.fetchCoursePacks(),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401),
        ),
      );
      expect(paths, ['/v1/course-packs']);
      expect(unauthorizedCount, 1);

      // Stale in-flight 401 must not wipe a newer login token.
      SharedPreferences.setMockInitialValues({
        'access_token': 'old_token',
        'access_token_origin': 'https://api.test',
        'local_session_active': true,
      });
      final requestStarted = Completer<void>();
      final staleGate = Completer<http.Response>();
      var newUnauthorizedCount = 0;
      final raceClient = MockClient((_) {
        if (!requestStarted.isCompleted) {
          requestStarted.complete();
        }
        return staleGate.future;
      });
      final raceApi = ApiClient(
        client: raceClient,
        baseUrl: 'https://api.test',
        onUnauthorized: () => newUnauthorizedCount++,
      );
      final pending = raceApi.fetchCoursePacks();
      await requestStarted.future;

      final racePrefs = await SharedPreferences.getInstance();
      await CredentialStore.instance.saveToken(
        racePrefs,
        token: 'newer_token',
        origin: 'https://api.test',
      );
      await racePrefs.setBool('local_session_active', true);

      staleGate.complete(http.Response('{}', 401));
      await expectLater(
        pending,
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401),
        ),
      );
      expect(racePrefs.getString('access_token'), isNull);
      expect(await raceApi.authToken(), 'newer_token');
      expect(racePrefs.getBool('local_session_active'), isTrue);
      expect(newUnauthorizedCount, 0);
    },
  );

  test(
    'clearLocalCredentials aborts an in-flight login from resurrecting credentials',
    () async {
      SharedPreferences.setMockInitialValues({});
      final loginStarted = Completer<void>();
      final loginGate = Completer<http.Response>();
      final client = MockClient((_) {
        if (!loginStarted.isCompleted) {
          loginStarted.complete();
        }
        return loginGate.future;
      });
      final api = ApiClient(client: client, baseUrl: 'https://api.test');

      final loginFuture = api.loginWithApiKey('MY-KEY');
      await loginStarted.future;
      await api.clearLocalCredentials();

      loginGate.complete(
        http.Response(
          jsonEncode({
            'installation_id': 'ins_race',
            'access_token': 'should_not_be_saved',
          }),
          201,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );

      await expectLater(
        loginFuture,
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 409),
        ),
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('access_token'), isNull);
      expect(prefs.getString(CredentialStore.prefKeyTokenRef), isNull);
      expect(prefs.getBool('local_session_active'), isFalse);
      await expectLater(
        api.authToken(),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401),
        ),
      );
    },
  );

  test(
    'liveTranscribeWebSocketUri omits token and passes Bearer in headers',
    () {
      final api = ApiClient(baseUrl: 'https://api.test:8443');
      final uri = api.liveTranscribeWebSocketUri();
      expect(uri.toString(), 'wss://api.test:8443/v1/coach/transcribe/live');
      expect(uri.hasQuery, isFalse);
      expect(uri.queryParameters, isEmpty);
      expect(api.liveTranscribeWebSocketHeaders('tok_secret'), {
        'Authorization': 'Bearer tok_secret',
      });
    },
  );

  test(
    'liveTranscribeWebSocketUri preserves base path prefix and strips userInfo, query, and fragment',
    () {
      final prodWs = ApiClient(
        baseUrl: ApiClient.productionBaseUrl,
      ).liveTranscribeWebSocketUri();
      expect(
        prodWs.toString(),
        'wss://fitrelay-api.43-155-164-131.sslip.io/v1/coach/transcribe/live',
      );

      final prefixedHttps = ApiClient(
        baseUrl:
            'https://user:secret@API.TEST:443/fitrelay/staging///?token=leak#section',
      ).liveTranscribeWebSocketUri();
      expect(
        prefixedHttps.toString(),
        'wss://api.test/fitrelay/staging/v1/coach/transcribe/live',
      );
      expect(prefixedHttps.userInfo, isEmpty);
      expect(prefixedHttps.hasQuery, isFalse);
      expect(prefixedHttps.hasFragment, isFalse);
      expect(prefixedHttps.hasPort, isFalse);

      final prefixedHttp = ApiClient(
        baseUrl: 'http://user:pass@api.test:8080/sub/?foo=bar#baz',
      ).liveTranscribeWebSocketUri();
      expect(
        prefixedHttp.toString(),
        'ws://api.test:8080/sub/v1/coach/transcribe/live',
      );
      expect(prefixedHttp.userInfo, isEmpty);
      expect(prefixedHttp.hasQuery, isFalse);
      expect(prefixedHttp.hasFragment, isFalse);

      final defaultHttpPort = ApiClient(
        baseUrl: 'http://api.test:80/sub/',
      ).liveTranscribeWebSocketUri();
      expect(
        defaultHttpPort.toString(),
        'ws://api.test/sub/v1/coach/transcribe/live',
      );

      expect(
        () => ApiClient(
          baseUrl: 'ftp://api.test/sub',
        ).liveTranscribeWebSocketUri(),
        throwsFormatException,
      );
    },
  );

  test(
    'resolves subpath HTTP URLs cleanly and isolates same-host different-path credentials',
    () async {
      SharedPreferences.setMockInitialValues({});
      final requestedUrls = <String>[];
      final client = MockClient((request) async {
        requestedUrls.add(request.url.toString());
        if (request.url.path == '/staging/v1/installations') {
          return http.Response(
            jsonEncode({
              'installation_id': 'ins_sub',
              'access_token': 'tok_staging_subpath',
            }),
            201,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (request.url.path == '/staging/v1/course-packs') {
          return http.Response(
            jsonEncode({'course_packs': []}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('{}', 404);
      });

      final stagingLoginApi = ApiClient(
        client: client,
        baseUrl: 'https://user:pass@API.TEST:443/staging///?debug=1#frag',
      );
      await stagingLoginApi.loginWithApiKey('STAGING-KEY');
      expect(requestedUrls, ['https://api.test/staging/v1/installations']);

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString(CredentialStore.prefKeyOrigin),
        'https://api.test/staging',
      );

      // Equivalent trailing-slash subpath client succeeds.
      final stagingApi = ApiClient(
        client: client,
        baseUrl: 'https://api.test/staging/',
      );
      await stagingApi.fetchCoursePacks();
      expect(requestedUrls.last, 'https://api.test/staging/v1/course-packs');

      // Same-host different-path and root-path clients fail closed locally.
      final beforeCalls = requestedUrls.length;
      for (final otherBase in ['https://api.test/prod', 'https://api.test']) {
        final otherApi = ApiClient(client: client, baseUrl: otherBase);
        await expectLater(
          otherApi.fetchCoursePacks(),
          throwsA(
            isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401),
          ),
          reason: otherBase,
        );
      }
      expect(requestedUrls.length, beforeCalls);
    },
  );

  for (final blocked in ['leg_press', 'ex_sled_45_leg_press']) {
    test(
      'reports truthful local-rule notice for a disliked movement ($blocked)',
      () async {
        SharedPreferences.setMockInitialValues({
          'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
          'access_token_origin': 'https://api.test',
        });
        final store = FitRelayStore();
        await store.setDislikedExercise(blocked, true);

        final client = MockClient(
          (_) async => http.Response(
            jsonEncode({
              'result_type': 'workout_plan',
              'request_id': 'req_disliked',
              'source': 'ai',
              'plan': {
                'plan_id': 'plan_disliked',
                'title': '下肢训练',
                'goal_summary': '下肢力量',
                'coach_message': '控制节奏',
                'estimated_minutes': 35,
                'exercises': [
                  {
                    'exercise_slug': 'leg_press',
                    'sets': 4,
                    'reps_min': 10,
                    'reps_max': 12,
                    'rest_seconds': 90,
                    'cue': '保持稳定',
                  },
                ],
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        );

        final plan = await ApiClient(
          client: client,
          baseUrl: 'https://api.test',
          store: store,
        ).generatePlan('今天 35 分钟');

        expect(plan.source, 'local_fallback');
        expect(
          plan.exercises.any(
            (e) => e.slug == 'leg_press' || e.slug == 'ex_sled_45_leg_press',
          ),
          isFalse,
        );
        expect(plan.fallbackNotice, contains('已屏蔽'));
        expect(plan.fallbackNotice, contains('本地规则'));
        expect(plan.fallbackNotice, isNot(contains('网络')));
        expect(plan.fallbackNotice, isNot(contains('离线')));
      },
    );
  }

  test(
    'reports friendly connection and service notices without technical error details',
    () async {
      SharedPreferences.setMockInitialValues({
        'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
        'access_token_origin': 'https://api.test',
      });

      final connClient = MockClient(
        (_) async => throw http.ClientException(
          'SocketException: Connection refused (errno = 111)',
        ),
      );
      final connPlan = await ApiClient(
        client: connClient,
        baseUrl: 'https://api.test',
      ).generatePlan('今天 30 分钟');
      expect(connPlan.source, 'local_fallback');
      expect(connPlan.fallbackNotice, contains('暂时无法连接'));
      expect(connPlan.fallbackNotice, contains('本地规则'));
      expect(connPlan.fallbackNotice, isNot(contains('SocketException')));
      expect(connPlan.fallbackNotice, isNot(contains('Connection refused')));

      final serviceClient = MockClient(
        (_) async => http.Response('error', 503),
      );
      final servicePlan = await ApiClient(
        client: serviceClient,
        baseUrl: 'https://api.test',
      ).generatePlan('今天 30 分钟');
      expect(servicePlan.source, 'local_fallback');
      expect(servicePlan.fallbackNotice, contains('服务暂不可用'));
      expect(servicePlan.fallbackNotice, isNot(contains('网络')));
      expect(servicePlan.fallbackNotice, isNot(contains('503')));
    },
  );

  test(
    'does not swallow server 401 login-expired into a fake plan in generatePlanResult or adjustPlan',
    () async {
      SharedPreferences.setMockInitialValues({
        'access_token': 'expired_token_12345678901234567890',
        'access_token_origin': 'https://api.test',
        'local_session_active': true,
      });
      var fallbackCalls = 0;
      var unauthorizedCalls = 0;
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'error': {'code': 'unauthorized', 'message': '访问凭证无效。'},
          }),
          401,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      final api = ApiClient(
        client: client,
        baseUrl: 'https://api.test',
        onFallback: (_) => fallbackCalls++,
        onUnauthorized: () => unauthorizedCalls++,
      );

      await expectLater(
        api.generatePlanResult('今天 30 分钟'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 401)
              .having((e) => e.message, 'message', contains('登录凭证已失效')),
        ),
      );
      expect(fallbackCalls, 0);
      expect(unauthorizedCalls, 1);

      // Re-seed an active token to verify adjustPlan also propagates server 401.
      SharedPreferences.setMockInitialValues({
        'access_token': 'expired_token_adjust_1234567890123',
        'access_token_origin': 'https://api.test',
        'local_session_active': true,
      });
      const currentPlan = WorkoutPlan(
        id: 'plan_1',
        title: '今日全身训练',
        goalSummary: '稳步训练',
        coachMessage: '控制节奏',
        estimatedMinutes: 40,
        source: 'ai',
        exercises: [
          WorkoutExercise(
            itemId: 'item_1',
            slug: 'leg_press',
            name: '腿举',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 60,
            cue: '保持稳定',
          ),
        ],
      );

      await expectLater(
        api.adjustPlan(currentPlan, type: 'shorten', remainingMinutes: 25),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 401)
              .having((e) => e.message, 'message', contains('登录凭证已失效')),
        ),
      );
      expect(fallbackCalls, 0);
      expect(unauthorizedCalls, 2);
    },
  );

  test(
    'adjustPlan sets accurate local-rule provenance notice on non-AI server fallback',
    () async {
      SharedPreferences.setMockInitialValues({
        'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
        'access_token_origin': 'https://api.test',
      });
      const currentPlan = WorkoutPlan(
        id: 'plan_2',
        title: '今日全身训练',
        goalSummary: '稳步训练',
        coachMessage: '控制节奏',
        estimatedMinutes: 40,
        source: 'ai',
        exercises: [
          WorkoutExercise(
            itemId: 'item_1',
            slug: 'leg_press',
            name: '腿举',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 60,
            cue: '保持稳定',
          ),
        ],
      );
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'result_type': 'workout_plan',
            'request_id': 'req_adj_rule',
            'source': 'deterministic_fallback',
            'plan': currentPlan.toJson(),
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );

      final adjusted = await ApiClient(
        client: client,
        baseUrl: 'https://api.test',
      ).adjustPlan(currentPlan, type: 'reduce_intensity');

      expect(adjusted.source, 'local_fallback');
      expect(adjusted.fallbackNotice, contains('本地规则'));
      expect(adjusted.fallbackNotice, isNot(contains('网络')));
      expect(adjusted.fallbackNotice, isNot(contains('离线')));
    },
  );

  group('adjustPlan completed slots', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({
        'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
        'access_token_origin': 'https://api.test',
      });
    });

    WorkoutPlan current(List<String> slugs) => WorkoutPlan(
      id: 'plan_current',
      title: '今日全身训练',
      goalSummary: '稳步训练',
      coachMessage: '控制节奏',
      estimatedMinutes: 35,
      source: 'ai',
      exercises: [
        for (final (i, slug) in slugs.indexed)
          WorkoutExercise(
            itemId: 'item_${i + 1}',
            slug: slug,
            name: slug,
            sets: 3,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 40,
            cue: '保持稳定',
          ),
      ],
    );

    Map<String, dynamic> exJson(String slug, {String? itemId}) => {
      'item_id': ?itemId,
      'exercise_slug': slug,
      'sets': 3,
      'reps_min': 10,
      'reps_max': 12,
      'rest_seconds': 90,
      'suggested_load_kg': 40,
      'cue': '保持稳定',
    };
    http.Response aiAdjustResponse(List<Map<String, dynamic>> exercises) =>
        http.Response(
          jsonEncode({
            'result_type': 'workout_plan',
            'request_id': 'req_adj_reuse',
            'source': 'ai',
            'plan': {
              'plan_id': 'plan_adj_remote',
              'title': '远端调整训练',
              'goal_summary': '调整剩余动作',
              'coach_message': '已按要求调整',
              'estimated_minutes': 30,
              'exercises': exercises,
            },
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );

    Future<WorkoutPlan> adjust(
      WorkoutPlan plan,
      List<Map<String, dynamic>> response, {
      required int done,
      FitRelayStore? store,
      bool idOnly = false,
    }) =>
        ApiClient(
          client: MockClient((_) async => aiAdjustResponse(response)),
          baseUrl: 'https://api.test',
          store: store,
        ).adjustPlan(
          plan,
          type: store == null ? 'avoid_area' : 'shorten',
          avoidArea: store == null ? '膝' : null,
          remainingMinutes: store == null ? null : 25,
          completedItemIds: ['item_${done + 1}'],
          completedExerciseIndices: idOnly ? const {} : {done},
        );

    test(
      'rejects restricted or disliked exercises that reuse a completed item_id',
      () async {
        final currentPlan = current(['lat_pulldown', 'machine_chest_press']);

        // Completed item_2 (chest_press) reused directly as restricted leg_press.
        final reusedIdPlan = await adjust(currentPlan, [
          exJson('lat_pulldown', itemId: 'item_1'),
          exJson('leg_press', itemId: 'item_2'),
        ], done: 1);
        expect(reusedIdPlan.source, 'local_fallback');
        expect(reusedIdPlan.fallbackNotice, contains('本地规则'));
        expect(
          reusedIdPlan.exercises.any((e) => e.slug == 'leg_press'),
          isFalse,
        );
        expect(
          reusedIdPlan.exercises.any((e) => e.slug == 'machine_chest_press'),
          isTrue,
        );

        // Completed item_2 shifted to item_1 while item_2 is reused for restricted leg_press.
        final renumberedReusePlan = await adjust(currentPlan, [
          exJson('machine_chest_press', itemId: 'item_1'),
          exJson('leg_press', itemId: 'item_2'),
        ], done: 1);
        expect(renumberedReusePlan.source, 'local_fallback');
        expect(
          renumberedReusePlan.exercises.any((e) => e.slug == 'leg_press'),
          isFalse,
        );

        // Disliked leg_press reusing completed item_2 (completedItemIds-only caller).
        final store = FitRelayStore();
        await store.setDislikedExercise('leg_press', true);
        final dislikedReusePlan = await adjust(
          currentPlan,
          [
            exJson('lat_pulldown', itemId: 'item_1'),
            exJson('leg_press', itemId: 'item_2'),
          ],
          done: 1,
          store: store,
          idOnly: true,
        );
        expect(dislikedReusePlan.source, 'local_fallback');
        expect(dislikedReusePlan.fallbackNotice, contains('已屏蔽'));
        expect(
          dislikedReusePlan.exercises.any((e) => e.slug == 'leg_press'),
          isFalse,
        );
      },
    );

    test('rejects duplicate blocked items and uncompleted same-slug slots', () async {
      final oneDonePlan = current(['leg_press', 'machine_chest_press']);

      // Duplicate completed item_id, extra duplicate with new item_id, and omitted-ID duplicates
      // must all fail validation so only the single completed slot is exempt.
      final duplicateResponses = <String, List<Map<String, dynamic>>>{
        'duplicate completed item_id': [
          exJson('leg_press', itemId: 'item_1'),
          exJson('leg_press', itemId: 'item_1'),
        ],
        'extra duplicate with another item_id': [
          exJson('leg_press', itemId: 'item_1'),
          exJson('leg_press', itemId: 'item_2'),
        ],
        'duplicate omitted item_id': [exJson('leg_press'), exJson('leg_press')],
      };
      for (final entry in duplicateResponses.entries) {
        final adjusted = await adjust(oneDonePlan, entry.value, done: 0);
        expect(adjusted.source, 'local_fallback', reason: entry.key);
        expect(
          adjusted.exercises.where((e) => e.slug == 'leg_press').length,
          1,
          reason: entry.key,
        );
      }

      // Same slug across two slots: slot 0 (item_1) completed, slot 1 (item_2) uncompleted.
      final twoSlotPlan = current([
        'leg_press',
        'leg_press',
        'machine_chest_press',
      ]);

      // Keeping uncompleted item_2 shifted into index 0 must NOT be exempted by old index + slug.
      final shiftedUncompleted = await adjust(twoSlotPlan, [
        exJson('leg_press', itemId: 'item_2'),
        exJson('machine_chest_press', itemId: 'item_3'),
      ], done: 0);
      expect(shiftedUncompleted.source, 'local_fallback');

      // Keeping both completed item_1 and uncompleted item_2 must also fail validation.
      final keptBoth = await adjust(twoSlotPlan, [
        exJson('leg_press', itemId: 'item_1'),
        exJson('leg_press', itemId: 'item_2'),
        exJson('machine_chest_press', itemId: 'item_3'),
      ], done: 0);
      expect(keptBoth.source, 'local_fallback');
      expect(keptBoth.exercises.where((e) => e.slug == 'leg_press').length, 1);
    });

    test(
      'exempts exclusively matched completed exercises across stable IDs, renumbering, omitted IDs, and duplicate-slug plans',
      () async {
        // 1. Exact stable item_id preserved while uncompleted blocked slot is replaced.
        final stablePlan = current(['leg_press', 'machine_leg_curl']);
        final stableResult = await adjust(stablePlan, [
          exJson('leg_press', itemId: 'item_1'),
          exJson('lat_pulldown', itemId: 'item_2'),
        ], done: 0);
        expect(stableResult.source, 'ai');
        expect(stableResult.exercises.map((e) => e.slug).toList(), [
          'leg_press',
          'lat_pulldown',
        ]);

        // 2. Remote drops leading uncompleted blocked slot and renumbers completed leg_press item_2 -> item_1.
        final renumberPlan = current([
          'machine_leg_curl',
          'leg_press',
          'machine_chest_press',
        ]);
        final renumberedResult = await adjust(renumberPlan, [
          exJson('leg_press', itemId: 'item_1'),
          exJson('machine_chest_press', itemId: 'item_2'),
        ], done: 1);
        expect(renumberedResult.source, 'ai');
        expect(renumberedResult.exercises.map((e) => e.slug).toList(), [
          'leg_press',
          'machine_chest_press',
        ]);

        // 3. Remote omits item_id on a single preserved completed disliked exercise.
        final store = FitRelayStore();
        await store.setDislikedExercise('leg_press', true);
        final omittedIdPlan = current(['leg_press', 'machine_chest_press']);
        final omittedResult = await adjust(
          omittedIdPlan,
          [exJson('leg_press'), exJson('machine_chest_press')],
          done: 0,
          store: store,
        );
        expect(omittedResult.source, 'ai');
        expect(omittedResult.exercises.map((e) => e.slug).toList(), [
          'leg_press',
          'machine_chest_press',
        ]);

        // 4. Same slug across two slots: completed item_1 kept while uncompleted item_2 is replaced.
        final twoSlotPlan = current([
          'leg_press',
          'leg_press',
          'machine_chest_press',
        ]);
        final twoSlotResult = await adjust(
          twoSlotPlan,
          [
            exJson('leg_press', itemId: 'item_1'),
            exJson('lat_pulldown', itemId: 'item_2'),
            exJson('machine_chest_press', itemId: 'item_3'),
          ],
          done: 0,
          store: store,
        );
        expect(twoSlotResult.source, 'ai');
        expect(twoSlotResult.exercises.map((e) => e.slug).toList(), [
          'leg_press',
          'lat_pulldown',
          'machine_chest_press',
        ]);
      },
    );
  });

  test(
    'gates cloud health_context on per-account opt-in, HC consent, revocation, and account switch while preserving local fallback and stripping raw titles',
    () async {
      SharedPreferences.setMockInitialValues({});
      final planBodies = <Map<String, dynamic>>[];
      final greetBodies = <Map<String, dynamic>>[];
      var failRequests = false;
      final healthService = _ToggleHealthService(
        granted: true,
        grantedAll: true,
      );
      final client = MockClient((req) async {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        expect(
          req.headers['X-FitRelay-Health-AI'],
          body.containsKey('health_context') ? '1' : null,
        );
        const headers = {'content-type': 'application/json; charset=utf-8'};
        if (req.url.path == '/v1/installations') {
          return http.Response(
            jsonEncode({
              'installation_id': 'ins_${body['invite_code']}',
              'access_token': 'tok_${body['invite_code']}_12345678901234567890',
            }),
            201,
            headers: headers,
          );
        }
        if (req.url.path == '/v1/coach/plans') {
          planBodies.add(body);
          if (failRequests) return http.Response('err', 503);
          return http.Response(
            jsonEncode({
              'result_type': 'workout_plan',
              'request_id': 'req_h',
              'source': 'ai',
              'plan': {
                'plan_id': 'p_h',
                'title': '今日全身训练',
                'goal_summary': '稳步',
                'coach_message': '控制节奏',
                'estimated_minutes': 35,
                'exercises': [
                  {
                    'exercise_slug': 'leg_press',
                    'sets': 3,
                    'reps_min': 10,
                    'reps_max': 12,
                    'rest_seconds': 90,
                    'cue': '稳定',
                  },
                ],
              },
            }),
            200,
            headers: headers,
          );
        }
        if (req.url.path == '/v1/coach/greeting') {
          greetBodies.add(body);
          if (failRequests) return http.Response('err', 503);
          return http.Response(
            jsonEncode({
              'greeting': '云端问候',
              'mood': 'wave',
              'tag': '陪练中',
              'source': 'ai',
            }),
            200,
            headers: headers,
          );
        }
        return http.Response('{}', 404);
      });

      final store = FitRelayStore();
      final api = ApiClient(
        client: client,
        baseUrl: 'https://api.test',
        store: store,
        healthService: healthService,
      );
      const snap = HealthSnapshot(
        sleep: HealthSleepSummary(totalMinutes: 300),
        latestWorkout: HealthWorkoutSummary(
          title: '私人康复训练',
          durationMinutes: 40,
          hoursAgo: 5,
        ),
        workoutsLast7DaysCount: 2,
        workoutsLast7DaysMinutes: 80,
        stepsToday: 7300,
        updatedAtMs: 1000,
      );
      final rawGreetCtx = {
        ...snap.toApiContext(),
        'private_note': '本地备注',
        'active_calories_today': 'invalid',
        'latest_workout': {
          'title': '私人康复训练',
          'duration_minutes': 40,
          'hours_ago': 5,
        },
      };

      await api.loginWithApiKey('HEALTH-KEY-A');
      final acctA = await AccountPreferences.resolve(
        await SharedPreferences.getInstance(),
      );

      // Opt-in ON without HC consent still omits health_context.
      await store.saveHealthCloudSharingEnabled(true);
      await api.generatePlanResult('今天 35 分钟', healthSnapshot: snap);
      expect(planBodies.last.containsKey('health_context'), isFalse);

      // HC consent ON + cloud opt-in OFF: omits cloud health_context, preserves local fallback.
      await acctA.setBool(MethodChannelHealthConnectService.consentKey, true);
      await store.saveHealthCloudSharingEnabled(false);
      await api.generatePlanResult('今天 35 分钟', healthSnapshot: snap);
      await api.fetchCoachGreeting(
        localHour: 14,
        hasTodayWorkout: false,
        healthContext: rawGreetCtx,
      );
      expect(planBodies.last.containsKey('health_context'), isFalse);
      expect(greetBodies.last.containsKey('health_context'), isFalse);

      failRequests = true;
      final localGreet = await api.fetchCoachGreeting(
        localHour: 14,
        hasTodayWorkout: false,
        healthContext: snap.toApiContext(),
      );
      expect(localGreet.source, 'local');
      expect(localGreet.greeting, contains('5.0 小时'));
      failRequests = false;

      // Opt-in ON + HC consent: sends health_context without raw workout title.
      await store.saveHealthCloudSharingEnabled(true);
      await api.generatePlanResult('今天 35 分钟', healthSnapshot: snap);
      await api.fetchCoachGreeting(
        localHour: 14,
        hasTodayWorkout: false,
        healthContext: rawGreetCtx,
      );
      for (final body in [planBodies.last, greetBodies.last]) {
        final ctx = body['health_context'] as Map<String, dynamic>;
        expect(ctx['sleep_minutes'], 300);
        expect(ctx['steps_today'], 7300);
        expect(ctx.containsKey('private_note'), isFalse);
        expect(ctx.containsKey('active_calories_today'), isFalse);
        final lw = ctx['latest_workout'] as Map<String, dynamic>;
        expect(lw.containsKey('title'), isFalse);
        expect(lw['duration_minutes'], 40);
      }

      // Toggle OFF or OS permission revoke stops next send immediately.
      await store.saveHealthCloudSharingEnabled(false);
      await api.generatePlanResult('今天 35 分钟', healthSnapshot: snap);
      expect(planBodies.last.containsKey('health_context'), isFalse);
      await store.saveHealthCloudSharingEnabled(true);
      healthService.granted = false;
      await api.generatePlanResult('今天 35 分钟', healthSnapshot: snap);
      expect(planBodies.last.containsKey('health_context'), isFalse);

      // Cross-account switch resets opt-in/consent and blocks stale snapshot from Account A.
      healthService.granted = true;
      await api.clearLocalCredentials();
      await api.loginWithApiKey('HEALTH-KEY-B');
      expect(await store.loadHealthCloudSharingEnabled(), isFalse);
      await api.generatePlanResult('今天 35 分钟', healthSnapshot: snap);
      expect(planBodies.last.containsKey('health_context'), isFalse);
    },
  );

  test(
    'enforces per-permission health allowlist, omits empty context/header, and ignores revoked sleep',
    () async {
      SharedPreferences.setMockInitialValues({});
      final plans = <Map<String, dynamic>>[];
      final greets = <Map<String, dynamic>>[];
      final hc = _ToggleHealthService(
        grantedPermissions: {'android.permission.health.READ_EXERCISE'},
      );
      final client = MockClient((req) async {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        expect(
          req.headers['X-FitRelay-Health-AI'],
          body.containsKey('health_context') ? '1' : null,
        );
        if (req.url.path == '/v1/installations') {
          return http.Response(
            jsonEncode({
              'installation_id': 'ins_p',
              'access_token': 'tok_perm_123456789012345678901234',
            }),
            201,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (req.url.path == '/v1/coach/plans') plans.add(body);
        if (req.url.path == '/v1/coach/greeting') greets.add(body);
        return http.Response('err', 503);
      });
      final store = FitRelayStore();
      final api = ApiClient(
        client: client,
        baseUrl: 'https://api.test',
        store: store,
        healthService: hc,
      );
      const snap = HealthSnapshot(
        sleep: HealthSleepSummary(
          totalMinutes: 300,
          deepMinutes: 60,
          remMinutes: 70,
        ),
        latestWorkout: HealthWorkoutSummary(
          title: '私密记录',
          durationMinutes: 40,
          hoursAgo: 5,
        ),
        workoutsLast7DaysCount: 2,
        workoutsLast7DaysMinutes: 80,
        stepsToday: 7300,
        activeCaloriesToday: 420,
        updatedAtMs: 1000,
      );
      const exerciseOnly = {
        'workouts_last_7_days_count': 2,
        'workouts_last_7_days_minutes': 80,
        'latest_workout': {'duration_minutes': 40, 'hours_ago': 5},
      };
      await api.loginWithApiKey('HEALTH-PERM-A');
      final acct = await AccountPreferences.resolve(
        await SharedPreferences.getInstance(),
      );
      await acct.setBool(MethodChannelHealthConnectService.consentKey, true);
      await store.saveHealthCloudSharingEnabled(true);

      Future<CoachGreetingResult> sendBoth(ApiClient t) async {
        await t.generatePlanResult('今天 35 分钟', healthSnapshot: snap);
        return t.fetchCoachGreeting(
          localHour: 14,
          hasTodayWorkout: false,
          healthContext: snap.toApiContext(),
        );
      }

      // Narrowed to EXERCISE only: strips sleep/steps/calories and ignores sleep locally.
      expect((await sendBoth(api)).greeting, isNot(contains('5.0 小时')));
      expect(plans.last['health_context'], exerciseOnly);
      expect(greets.last['health_context'], exerciseOnly);

      // Short form keeps steps only; unmatched grant and unknown partial set omit context & header.
      hc.grantedPermissions = {'READ_STEPS'};
      await api.generatePlanResult('今天 35 分钟', healthSnapshot: snap);
      expect(plans.last['health_context'], {'steps_today': 7300});

      hc.grantedPermissions = {'READ_RESTING_HEART_RATE'};
      await sendBoth(api);
      expect(plans.last.containsKey('health_context'), isFalse);
      expect(greets.last.containsKey('health_context'), isFalse);

      hc
        ..grantedAll = false
        ..grantedPermissions = null;
      expect((await sendBoth(api)).greeting, isNot(contains('5.0 小时')));
      expect(plans.last.containsKey('health_context'), isFalse);
      expect(greets.last.containsKey('health_context'), isFalse);

      // Native MethodChannel exposes grantedPermissions via getStatus and checkLiveStatus.
      const ch = MethodChannel('ai.suilian.suilian_ai/health_connect');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        ch,
        (c) async => c.method == 'getStatus'
            ? <String, Object?>{
                'status': 'available',
                'granted': true,
                'granted_all': false,
                'granted_permissions': [
                  'android.permission.health.READ_EXERCISE',
                ],
              }
            : null,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(ch, null));
      expect(
        (await const MethodChannelHealthConnectService().getStatus())
            .grantedPermissions,
        {'android.permission.health.READ_EXERCISE'},
      );
      expect(
        (await sendBoth(
          ApiClient(client: client, baseUrl: 'https://api.test', store: store),
        )).greeting,
        isNot(contains('5.0 小时')),
      );
      expect(plans.last['health_context'], exerciseOnly);
      expect(greets.last['health_context'], exerciseOnly);
    },
  );

  group('loginWithApiKey app_version', () {
    http.Response installOk(String token) => http.Response(
      jsonEncode({'installation_id': 'ins_ver', 'access_token': token}),
      201,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

    test(
      'sends trimmed version from appVersionReader and MethodChannelUpdatePlatform',
      () async {
        SharedPreferences.setMockInitialValues({});
        final sentVersions = <String?>[];
        final client = MockClient((request) async {
          expect(request.url.path, '/v1/installations');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          sentVersions.add(body['app_version'] as String?);
          return installOk('tok_ver_123456789012345678901234');
        });

        final customApi = ApiClient(
          client: client,
          baseUrl: 'https://api.test',
          appVersionReader: () async => ' 1.0.37 ',
        );
        await customApi.loginWithApiKey('VERSION-KEY-1');
        expect(sentVersions.last, '1.0.37');
        expect(await customApi.authToken(), 'tok_ver_123456789012345678901234');

        // Verify composition-root wiring via UpdateService.currentVersion().
        const ch = MethodChannel('ai.suilian.suilian_ai/update');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          ch,
          (call) async => call.method == 'getAppVersion'
              ? <String, Object?>{
                  'version_name': '1.0.37',
                  'version_code': 2037,
                }
              : null,
        );
        addTearDown(() => messenger.setMockMethodCallHandler(ch, null));

        final updateService = UpdateService(baseUrl: 'https://api.test');
        final platformApi = ApiClient(
          client: client,
          baseUrl: 'https://api.test',
          appVersionReader: () async =>
              (await updateService.currentVersion())?.versionName,
        );
        await platformApi.loginWithApiKey('VERSION-KEY-2');
        expect(sentVersions, ['1.0.37', '1.0.37']);
      },
    );

    test(
      'defaults to unknown without awaiting extra futures when appVersionReader is null',
      () async {
        SharedPreferences.setMockInitialValues({});
        Map<String, dynamic>? sentBody;
        final spyClient = _SyncSendSpyClient(
          MockClient((request) async {
            sentBody = jsonDecode(request.body) as Map<String, dynamic>;
            return installOk('tok_noreader_12345678901234567890');
          }),
        );
        final api = ApiClient(client: spyClient, baseUrl: 'https://api.test');

        final loginFuture = api.loginWithApiKey('NO-READER-KEY');
        // Must invoke the HTTP client synchronously with no intermediate await.
        expect(spyClient.syncSendCalls, 1);

        await loginFuture;
        expect(sentBody?['app_version'], 'unknown');
        expect(sentBody?['app_version'], isNot('0.3.0'));
        expect(await api.authToken(), 'tok_noreader_12345678901234567890');
      },
    );

    test(
      'falls back to unknown when version lookup is missing, empty, throws, or times out',
      () async {
        final cases = <String, Future<String?> Function()>{
          'null': () async => null,
          'empty': () async => '',
          'whitespace': () async => '  \t\n ',
          'async error': () async => throw Exception('platform error'),
          'sync error': () => throw StateError('sync failure'),
          'timeout': () => Completer<String?>().future,
        };

        for (final entry in cases.entries) {
          SharedPreferences.setMockInitialValues({});
          Map<String, dynamic>? sentBody;
          final token = 'tok_${entry.key.replaceAll(' ', '_')}_12345678901234';
          final client = MockClient((request) async {
            sentBody = jsonDecode(request.body) as Map<String, dynamic>;
            return installOk(token);
          });
          final api = ApiClient(
            client: client,
            baseUrl: 'https://api.test',
            appVersionReader: entry.value,
            appVersionTimeout: const Duration(milliseconds: 20),
          );

          await api.loginWithApiKey('FALLBACK-KEY');
          expect(sentBody?['app_version'], 'unknown', reason: entry.key);
          expect(await api.authToken(), token, reason: entry.key);
        }
      },
    );

    test(
      'aborts login with 409 before network send when invalidated while awaiting appVersionReader',
      () async {
        // 1. clearLocalCredentials invalidates login while awaiting version read.
        SharedPreferences.setMockInitialValues({});
        final versionStarted = Completer<void>();
        final versionGate = Completer<String?>();
        var networkCalls = 0;
        final client = MockClient((_) async {
          networkCalls++;
          return installOk('should_not_be_saved_12345678901234');
        });
        final api = ApiClient(
          client: client,
          baseUrl: 'https://api.test',
          appVersionReader: () {
            if (!versionStarted.isCompleted) versionStarted.complete();
            return versionGate.future;
          },
        );

        final loginFuture = api.loginWithApiKey('RACE-KEY');
        await versionStarted.future;
        expect(networkCalls, 0);

        await api.clearLocalCredentials();
        versionGate.complete('1.0.37');

        await expectLater(
          loginFuture,
          throwsA(
            isA<ApiException>().having((e) => e.statusCode, 'statusCode', 409),
          ),
        );
        expect(networkCalls, 0);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString(CredentialStore.prefKeyTokenRef), isNull);
        expect(prefs.getBool('local_session_active'), isFalse);

        // 2. A newer login supersedes an older login still awaiting version read.
        SharedPreferences.setMockInitialValues({});
        final firstStarted = Completer<void>();
        final firstGate = Completer<String?>();
        final sentRequests = <Map<String, dynamic>>[];
        var readCount = 0;
        final raceClient = MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          sentRequests.add(body);
          return installOk('tok_${body['invite_code']}_12345678901234567890');
        });
        final raceApi = ApiClient(
          client: raceClient,
          baseUrl: 'https://api.test',
          appVersionReader: () {
            final call = ++readCount;
            if (call == 1) {
              firstStarted.complete();
              return firstGate.future;
            }
            return Future<String?>.value('1.0.37');
          },
        );

        final firstLogin = raceApi.loginWithApiKey('FIRST-KEY');
        await firstStarted.future;

        await raceApi.loginWithApiKey('SECOND-KEY');
        firstGate.complete('1.0.36');

        await expectLater(
          firstLogin,
          throwsA(
            isA<ApiException>().having((e) => e.statusCode, 'statusCode', 409),
          ),
        );
        expect(sentRequests.length, 1);
        expect(sentRequests.single['invite_code'], 'SECOND-KEY');
        expect(sentRequests.single['app_version'], '1.0.37');
        expect(
          await raceApi.authToken(),
          'tok_SECOND-KEY_12345678901234567890',
        );

        // 3. Invalidated hung version lookup also aborts with 409 after timeout.
        SharedPreferences.setMockInitialValues({});
        final hangStarted = Completer<void>();
        var hangNetworkCalls = 0;
        final hangApi = ApiClient(
          client: MockClient((_) async {
            hangNetworkCalls++;
            return installOk('should_not_be_saved_hang_1234567890');
          }),
          baseUrl: 'https://api.test',
          appVersionTimeout: const Duration(milliseconds: 80),
          appVersionReader: () {
            if (!hangStarted.isCompleted) hangStarted.complete();
            return Completer<String?>().future;
          },
        );

        final hangLogin = hangApi.loginWithApiKey('HANG-KEY');
        final hangExpectation = expectLater(
          hangLogin,
          throwsA(
            isA<ApiException>().having((e) => e.statusCode, 'statusCode', 409),
          ),
        );
        await hangStarted.future;
        await hangApi.clearLocalCredentials();
        await hangExpectation;
        expect(hangNetworkCalls, 0);
      },
    );
  });
}
