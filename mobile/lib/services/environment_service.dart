import 'dart:async';
import 'dart:convert';

import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'account_preferences.dart';
import 'local_store.dart';

class EnvironmentSnapshot {
  const EnvironmentSnapshot({
    required this.locationLabel,
    required this.weatherLabel,
    required this.humidity,
    required this.updatedAt,
  });

  final String locationLabel;
  final String weatherLabel;
  final int humidity;
  final DateTime updatedAt;

  String get humidityLabel => '湿度 $humidity%';
}

abstract interface class EnvironmentService {
  Future<EnvironmentSnapshot?> cached();

  Future<EnvironmentSnapshot> refresh();
}

typedef LocationCoordinates = ({double latitude, double longitude});

class LiveEnvironmentService implements EnvironmentService {
  LiveEnvironmentService({
    http.Client? client,
    Future<bool> Function()? isLocationServiceEnabled,
    Future<LocationPermission> Function()? checkPermission,
    Future<LocationCoordinates?> Function(LocationSettings settings)?
    readCoordinates,
    Future<List<Placemark>> Function(double latitude, double longitude)?
    placemarkFromCoordinates,
  }) : _client = client ?? http.Client(),
       _isLocationServiceEnabled =
           isLocationServiceEnabled ?? Geolocator.isLocationServiceEnabled,
       _checkPermission = checkPermission ?? Geolocator.checkPermission,
       _readCoordinates = readCoordinates ?? _defaultReadCoordinates,
       _placemarkFromCoordinates =
           placemarkFromCoordinates ?? _defaultPlacemarkFromCoordinates;

  static const _locationKey = 'environment_location';
  static const _weatherKey = 'environment_weather';
  static const _humidityKey = 'environment_humidity';
  static const _updatedAtKey = 'environment_updated_at_ms';
  static const _locationSettings = LocationSettings(
    accuracy: LocationAccuracy.low,
    timeLimit: Duration(seconds: 10),
  );

  final http.Client _client;
  final Future<bool> Function() _isLocationServiceEnabled;
  final Future<LocationPermission> Function() _checkPermission;
  final Future<LocationCoordinates?> Function(LocationSettings settings)
  _readCoordinates;
  final Future<List<Placemark>> Function(double latitude, double longitude)
  _placemarkFromCoordinates;

  static bool _isPermissionGranted(LocationPermission permission) =>
      permission == LocationPermission.whileInUse ||
      permission == LocationPermission.always;

  static bool _isPermissionRevoked(LocationPermission permission) =>
      permission == LocationPermission.denied ||
      permission == LocationPermission.deniedForever;

  /// Quietly checks OS location permission without prompting or inspecting
  /// location-service availability. Returns true only on explicit revocation
  /// (`denied` or `deniedForever`), never on transient check failures.
  Future<bool> isPermissionExplicitlyRevoked() async {
    try {
      return _isPermissionRevoked(await _checkPermission());
    } catch (_) {
      return false;
    }
  }

  /// Rounds coordinates to 2 decimal places (~1 km) before geocoding or
  /// weather queries so exact locations are never sent off-device.
  static double coarsenCoordinate(double value) {
    final rounded = (value * 100).roundToDouble() / 100;
    return rounded == 0 ? 0.0 : rounded;
  }

  /// Checks location service and permission state; only prompts the OS
  /// permission dialog when [requestPermission] is true and access is denied.
  static Future<void> ensureLocationAccess({
    bool requestPermission = false,
    Future<bool> Function()? isLocationServiceEnabled,
    Future<LocationPermission> Function()? checkPermission,
    Future<LocationPermission> Function()? requestLocationPermission,
  }) async {
    final serviceEnabled =
        await (isLocationServiceEnabled ??
            Geolocator.isLocationServiceEnabled)();
    if (!serviceEnabled) {
      throw const EnvironmentException('请先开启系统定位');
    }
    var permission = await (checkPermission ?? Geolocator.checkPermission)();
    if (permission == LocationPermission.denied && requestPermission) {
      permission =
          await (requestLocationPermission ?? Geolocator.requestPermission)();
    }
    if (permission == LocationPermission.deniedForever) {
      throw const EnvironmentException(
        '定位权限已关闭，请在系统设置中开启',
        permissionRevoked: true,
      );
    }
    if (!_isPermissionGranted(permission)) {
      throw EnvironmentException(
        '未获得定位权限',
        permissionRevoked: _isPermissionRevoked(permission),
      );
    }
  }

  static Future<LocationCoordinates?> _defaultReadCoordinates(
    LocationSettings locationSettings,
  ) async {
    Position? position;
    try {
      position = await Geolocator.getCurrentPosition(
        locationSettings: locationSettings,
      );
    } on TimeoutException {
      position = await Geolocator.getLastKnownPosition();
    }
    if (position == null) return null;
    return (latitude: position.latitude, longitude: position.longitude);
  }

  static Future<List<Placemark>> _defaultPlacemarkFromCoordinates(
    double latitude,
    double longitude,
  ) => Geocoding(
    locale: const Locale('zh', 'CN'),
  ).placemarkFromCoordinates(latitude, longitude);

  @override
  Future<EnvironmentSnapshot?> cached() async {
    final prefs = await SharedPreferences.getInstance();
    final accountPrefs = await AccountPreferences.resolve(prefs);
    if (accountPrefs.isSignedOut ||
        !accountPrefs.isStillActive(prefs) ||
        accountPrefs.getBool(FitRelayStore.weatherSyncEnabledKey) != true) {
      return null;
    }
    final location = accountPrefs.getString(_locationKey);
    final weather = accountPrefs.getString(_weatherKey);
    final humidity = accountPrefs.getInt(_humidityKey);
    final updatedAt = accountPrefs.getInt(_updatedAtKey);
    if (location == null ||
        weather == null ||
        humidity == null ||
        updatedAt == null) {
      return null;
    }
    return EnvironmentSnapshot(
      locationLabel: location,
      weatherLabel: weather,
      humidity: humidity,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedAt),
    );
  }

  @override
  Future<EnvironmentSnapshot> refresh() async {
    final startEpoch = AccountPreferences.currentEpoch;
    final prefs = await SharedPreferences.getInstance();
    final accountPrefs = await AccountPreferences.resolve(prefs);
    bool isEnabled() =>
        startEpoch == AccountPreferences.currentEpoch &&
        accountPrefs.isStillActive(prefs) &&
        accountPrefs.getBool(FitRelayStore.weatherSyncEnabledKey) == true;
    if (!isEnabled()) {
      throw const EnvironmentException('未开启本地天气参考');
    }
    // Cold-start/background refreshes only check existing authorization and
    // never trigger an OS permission prompt.
    await ensureLocationAccess(
      requestPermission: false,
      isLocationServiceEnabled: _isLocationServiceEnabled,
      checkPermission: _checkPermission,
    );
    if (!isEnabled()) {
      throw const EnvironmentException('本地天气参考已关闭');
    }

    final coordinates = await _readCoordinates(_locationSettings);
    if (coordinates == null) {
      throw const EnvironmentException('暂时无法取得当前位置');
    }
    if (!isEnabled()) {
      throw const EnvironmentException('本地天气参考已关闭');
    }

    final coarseLatitude = coarsenCoordinate(coordinates.latitude);
    final coarseLongitude = coarsenCoordinate(coordinates.longitude);

    final results = await Future.wait<Object>([
      _locationLabel(coarseLatitude, coarseLongitude),
      _weather(coarseLatitude, coarseLongitude),
    ]);
    if (!isEnabled()) {
      throw const EnvironmentException('本地天气参考已关闭');
    }
    final weather = results[1] as _WeatherNow;
    final snapshot = EnvironmentSnapshot(
      locationLabel: results[0] as String,
      weatherLabel: '${weather.description} ${weather.temperature.round()}°',
      humidity: weather.humidity.round(),
      updatedAt: DateTime.now(),
    );
    await _cache(
      snapshot,
      prefs: prefs,
      accountPrefs: accountPrefs,
      startEpoch: startEpoch,
    );
    return snapshot;
  }

  Future<String> _locationLabel(double latitude, double longitude) async {
    try {
      final placemarks = await _placemarkFromCoordinates(latitude, longitude);
      if (placemarks.isEmpty) return _coordinateLabel(latitude, longitude);
      final place = placemarks.first;
      final city = _firstNonEmpty([place.locality, place.administrativeArea]);
      final district = _firstNonEmpty([
        place.subLocality,
        place.subAdministrativeArea,
      ]);
      final parts = <String>[];
      if (city != null) parts.add(city);
      if (district != null && district != city) parts.add(district);
      return parts.isEmpty
          ? _coordinateLabel(latitude, longitude)
          : parts.join(' · ');
    } on Exception {
      return _coordinateLabel(latitude, longitude);
    }
  }

  Future<_WeatherNow> _weather(double latitude, double longitude) async {
    final uri = Uri.https('api.open-meteo.com', '/v1/forecast', {
      'latitude': latitude.toStringAsFixed(2),
      'longitude': longitude.toStringAsFixed(2),
      'current': 'temperature_2m,relative_humidity_2m,weather_code',
      'timezone': 'auto',
    });
    final response = await _client.get(uri).timeout(const Duration(seconds: 8));
    if (response.statusCode != 200) {
      throw EnvironmentException('天气服务暂时不可用 (${response.statusCode})');
    }
    return _WeatherNow.fromOpenMeteo(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  Future<void> _cache(
    EnvironmentSnapshot snapshot, {
    required SharedPreferences prefs,
    required AccountPreferences accountPrefs,
    required int startEpoch,
  }) async {
    bool canCache() =>
        startEpoch == AccountPreferences.currentEpoch &&
        accountPrefs.canWrite &&
        accountPrefs.isStillActive(prefs) &&
        accountPrefs.getBool(FitRelayStore.weatherSyncEnabledKey) == true;
    if (!canCache()) return;
    await Future.wait([
      accountPrefs.setString(_locationKey, snapshot.locationLabel),
      accountPrefs.setString(_weatherKey, snapshot.weatherLabel),
      accountPrefs.setInt(_humidityKey, snapshot.humidity),
      accountPrefs.setInt(
        _updatedAtKey,
        snapshot.updatedAt.millisecondsSinceEpoch,
      ),
    ]);
    // Re-check after async writes in case weather sync was revoked mid-write.
    if (!canCache()) {
      for (final key in FitRelayStore.environmentCacheKeys) {
        await accountPrefs.remove(key);
      }
    }
  }

  static String? _firstNonEmpty(Iterable<String?> candidates) {
    for (final value in candidates) {
      if (value != null && value.trim().isNotEmpty) return value.trim();
    }
    return null;
  }

  static String _coordinateLabel(double latitude, double longitude) =>
      '${latitude.toStringAsFixed(2)}°, ${longitude.toStringAsFixed(2)}°';
}

class EnvironmentException implements Exception {
  const EnvironmentException(this.message, {this.permissionRevoked = false});

  final String message;
  final bool permissionRevoked;

  @override
  String toString() => message;
}

class _WeatherNow {
  const _WeatherNow({
    required this.temperature,
    required this.humidity,
    required this.description,
  });

  final double temperature;
  final double humidity;
  final String description;

  factory _WeatherNow.fromOpenMeteo(Map<String, dynamic> payload) {
    final current = payload['current'] as Map<String, dynamic>?;
    final temperature = current?['temperature_2m'] as num?;
    final humidity = current?['relative_humidity_2m'] as num?;
    final code = current?['weather_code'] as num?;
    if (temperature == null || humidity == null || code == null) {
      throw const EnvironmentException('天气数据格式异常');
    }
    return _WeatherNow(
      temperature: temperature.toDouble(),
      humidity: humidity.toDouble(),
      description: _weatherDescription(code.toInt()),
    );
  }
}

String _weatherDescription(int code) {
  if (code == 0) return '晴';
  if (code <= 3) return '多云';
  if (code == 45 || code == 48) return '有雾';
  if (code >= 51 && code <= 57) return '细雨';
  if (code >= 61 && code <= 67) return '有雨';
  if (code >= 71 && code <= 77) return '有雪';
  if (code >= 80 && code <= 82) return '阵雨';
  if (code >= 85 && code <= 86) return '阵雪';
  if (code >= 95) return '雷雨';
  return '天气';
}
