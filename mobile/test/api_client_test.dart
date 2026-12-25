import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/services/api_client.dart';

void main() {
  test('installs, authenticates and parses a server generated plan', () async {
    SharedPreferences.setMockInitialValues({});
    var installationCalled = false;
    var authorizationSeen = false;
    Object? fallbackError;
    Map<String, dynamic>? planRequest;
    final client = MockClient((request) async {
      if (request.url.path == '/v1/installations') {
        installationCalled = true;
        return http.Response(
          jsonEncode({
            'installation_id': 'ins_test',
            'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
          }),
          201,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      authorizationSeen = request.headers.values.any(
        (value) => value.startsWith('Bearer '),
      );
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

    final plan = await ApiClient(
      client: client,
      baseUrl: 'http://api.test',
      onFallback: (error) => fallbackError = error,
    ).generatePlan('今天 40 分钟');

    expect(installationCalled, isTrue);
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
    expect(preferences.getString('access_token'), isNotNull);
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
    expect(prefs.getString('saved_api_key'), 'MY-TEST-KEY');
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
}
