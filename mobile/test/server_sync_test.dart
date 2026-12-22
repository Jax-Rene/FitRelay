import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/models/course_pack.dart';
import 'package:suilian_ai/models/exercise_preset.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_store.dart';

class _InMemorySyncServer {
  bool online = true;
  final Map<String, Map<String, dynamic>> coursePacks = {};
  final Map<String, Map<String, dynamic>> presets = {};
  final List<String> calls = [];

  MockClient client() => MockClient((request) async {
    calls.add('${request.method} ${request.url.path}');
    if (!online) {
      throw http.ClientException('offline');
    }
    final path = request.url.path;

    if (request.method == 'GET' && path == '/v1/course-packs') {
      return _json(200, {'course_packs': coursePacks.values.toList()});
    }
    if (path.startsWith('/v1/course-packs/')) {
      final id = Uri.decodeComponent(path.substring('/v1/course-packs/'.length));
      if (request.method == 'PUT') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        body['id'] = id;
        coursePacks[id] = body;
        return _json(200, {'course_pack': body});
      }
      if (request.method == 'PATCH') {
        final existing = coursePacks[id];
        if (existing == null) return _json(404, {'error': 'not_found'});
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (body['name'] is String) existing['name'] = body['name'];
        if (body['record_use'] == true) {
          existing['usage_count'] = ((existing['usage_count'] as int?) ?? 0) + 1;
          existing['last_used_at_ms'] = DateTime.now().millisecondsSinceEpoch;
        }
        return _json(200, {'course_pack': existing});
      }
      if (request.method == 'DELETE') {
        coursePacks.remove(id);
        return _json(200, {'deleted': true, 'id': id});
      }
    }

    if (request.method == 'GET' && path == '/v1/exercise-presets') {
      return _json(200, {'exercise_presets': presets});
    }
    if (path.startsWith('/v1/exercise-presets/')) {
      final slug = Uri.decodeComponent(
        path.substring('/v1/exercise-presets/'.length),
      );
      if (request.method == 'PUT') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final existing = presets[slug] ?? {'exercise_slug': slug};
        if (body['load_kg'] != null) existing['load_kg'] = body['load_kg'];
        if (body['sets'] != null) existing['sets'] = body['sets'];
        existing['updated_at_ms'] =
            body['updated_at_ms'] ?? DateTime.now().millisecondsSinceEpoch;
        presets[slug] = existing;
        return _json(200, {'exercise_preset': existing});
      }
      if (request.method == 'DELETE') {
        presets.remove(slug);
        return _json(200, {'deleted': true, 'exercise_slug': slug});
      }
    }

    return _json(404, {'error': 'unhandled'});
  });

  http.Response _json(int status, Map<String, dynamic> data) => http.Response(
    jsonEncode(data),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  setUp(
    () => SharedPreferences.setMockInitialValues({
      'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
      'access_token_origin': 'http://api.test',
    }),
  );

  const sampleExercises = [
    WorkoutExercise(
      itemId: 'item_1',
      slug: 'machine_chest_press',
      name: '器械推胸',
      sets: 4,
      repsMin: 12,
      repsMax: 12,
      restSeconds: 90,
      loadKg: 40,
      loadBasis: 'user_input',
      cue: '沉肩',
    ),
  ];

  test('online course pack CRUD syncs immediately to server', () async {
    final server = _InMemorySyncServer();
    final store = FitRelayStore();
    final api = ApiClient(
      client: server.client(),
      baseUrl: 'http://api.test',
      store: store,
    );
    store.attachRemoteSync(api);

    await store.saveCoursePack(
      const WorkoutCoursePack(
        id: 'pack_1',
        name: '推胸日',
        exercises: sampleExercises,
        createdAtMs: 1000,
        updatedAtMs: 1000,
      ),
    );
    expect(store.lastMutationSynced, isTrue);
    expect(server.coursePacks['pack_1']?['name'], '推胸日');

    await store.renameCoursePack('pack_1', '上肢推胸');
    expect(server.coursePacks['pack_1']?['name'], '上肢推胸');

    await store.recordCoursePackUsed('pack_1');
    expect(server.coursePacks['pack_1']?['usage_count'], 1);

    await store.deleteCoursePack('pack_1');
    expect(server.coursePacks, isEmpty);
  });

  test('fresh install pulls course packs and presets from server', () async {
    final server = _InMemorySyncServer();
    server.coursePacks['remote_p1'] = const WorkoutCoursePack(
      id: 'remote_p1',
      name: '云端腿部',
      exercises: sampleExercises,
      createdAtMs: 1000,
      updatedAtMs: 2000,
    ).toJson();
    server.presets['machine_chest_press'] = const ExerciseTrainingPreset(
      exerciseSlug: 'machine_chest_press',
      loadKg: 45,
      sets: 5,
      updatedAtMs: 3000,
    ).toJson();

    final store = FitRelayStore();
    final api = ApiClient(
      client: server.client(),
      baseUrl: 'http://api.test',
      store: store,
    );
    store.attachRemoteSync(api);

    final ok = await store.syncWithRemote();
    expect(ok, isTrue);
    expect(store.lastSyncSucceeded.value, isTrue);

    final packs = await store.loadCoursePacks();
    expect(packs.map((p) => p.name).toList(), ['云端腿部']);

    final presets = await store.loadExercisePresets();
    expect(presets['machine_chest_press']?.loadKg, 45);
    expect(presets['machine_chest_press']?.sets, 5);
  });

  test('offline saves and deletes queue locally and flush on reconnect without resurrecting deleted packs', () async {
    final server = _InMemorySyncServer();
    server.coursePacks['to_delete'] = const WorkoutCoursePack(
      id: 'to_delete',
      name: '待删除云端包',
      exercises: sampleExercises,
      createdAtMs: 1000,
      updatedAtMs: 1000,
    ).toJson();

    final store = FitRelayStore();
    final api = ApiClient(
      client: server.client(),
      baseUrl: 'http://api.test',
      store: store,
    );
    store.attachRemoteSync(api);
    await store.syncWithRemote();
    expect(await store.loadCoursePacks(), hasLength(1));

    // Go offline: save a new pack and delete the old one.
    server.online = false;
    await store.saveCoursePack(
      const WorkoutCoursePack(
        id: 'offline_new',
        name: '离线新增',
        exercises: sampleExercises,
        createdAtMs: 2000,
        updatedAtMs: 2000,
      ),
    );
    expect(store.lastMutationSynced, isFalse);
    await store.deleteCoursePack('to_delete');

    // Reconnect and sync.
    server.online = true;
    final synced = await store.syncWithRemote();
    expect(synced, isTrue);
    expect(server.coursePacks.containsKey('offline_new'), isTrue);
    expect(server.coursePacks.containsKey('to_delete'), isFalse);

    final finalPacks = await store.loadCoursePacks();
    expect(finalPacks.map((p) => p.id).toList(), ['offline_new']);
  });

  test('one-time migration uploads pre-existing local data to server on first sync', () async {
    // Seed pre-upgrade local data before attaching remote sync (not yet bootstrapped).
    final offlineStore = FitRelayStore();
    await offlineStore.saveCoursePack(
      const WorkoutCoursePack(
        id: 'legacy_pack',
        name: '本地旧包',
        exercises: sampleExercises,
        createdAtMs: 500,
        updatedAtMs: 500,
      ),
    );
    await offlineStore.saveExercisePreset(
      slug: 'lat_pulldown',
      loadKg: 50,
      sets: 4,
    );

    final server = _InMemorySyncServer();
    final syncedStore = FitRelayStore();
    final api = ApiClient(
      client: server.client(),
      baseUrl: 'http://api.test',
      store: syncedStore,
    );
    syncedStore.attachRemoteSync(api);

    expect(await syncedStore.syncWithRemote(), isTrue);
    expect(server.coursePacks.containsKey('legacy_pack'), isTrue);
    expect(server.presets['lat_pulldown']?['load_kg'], 50);
    expect(server.presets['lat_pulldown']?['sets'], 4);
  });

  test('rapid preset updates coalesce into a single PUT request on flush', () async {
    final server = _InMemorySyncServer();
    final store = FitRelayStore();
    final api = ApiClient(
      client: server.client(),
      baseUrl: 'http://api.test',
      store: store,
    );
    store.attachRemoteSync(api);

    await store.saveExercisePreset(slug: 'leg_press', loadKg: 60);
    await store.saveExercisePreset(slug: 'leg_press', loadKg: 65);
    await store.saveExercisePreset(slug: 'leg_press', loadKg: 70);
    await store.flushPendingPresetSyncs();

    final putCalls = server.calls
        .where((c) => c == 'PUT /v1/exercise-presets/leg_press')
        .toList();
    expect(putCalls, hasLength(1));
    expect(server.presets['leg_press']?['load_kg'], 70);
  });
}
