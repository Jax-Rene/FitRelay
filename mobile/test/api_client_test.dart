import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/credential_store.dart';
import 'package:suilian_ai/services/local_store.dart';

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

  test('returns StopGuidanceResult for high-risk input without calling network', () async {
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
  });

  test('sends rich candidate pool and parses stop_and_seek_help from server', () async {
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
  });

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

  test('liveTranscribeWebSocketUri omits token and passes Bearer in headers', () {
    final api = ApiClient(baseUrl: 'https://api.test:8443');
    final uri = api.liveTranscribeWebSocketUri();
    expect(uri.toString(), 'wss://api.test:8443/v1/coach/transcribe/live');
    expect(uri.hasQuery, isFalse);
    expect(uri.queryParameters, isEmpty);
    expect(api.liveTranscribeWebSocketHeaders('tok_secret'), {
      'Authorization': 'Bearer tok_secret',
    });
  });

  test(
    'reports truthful local-rule notice when server plan includes disliked movement',
    () async {
      SharedPreferences.setMockInitialValues({
        'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
        'access_token_origin': 'https://api.test',
      });
      final store = FitRelayStore();
      await store.setDislikedExercise('leg_press', true);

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
      expect(plan.exercises.any((e) => e.slug == 'leg_press'), isFalse);
      expect(plan.fallbackNotice, contains('已屏蔽'));
      expect(plan.fallbackNotice, contains('本地规则'));
      expect(plan.fallbackNotice, isNot(contains('网络')));
      expect(plan.fallbackNotice, isNot(contains('离线')));
    },
  );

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

      final serviceClient = MockClient((_) async => http.Response('error', 503));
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
}
