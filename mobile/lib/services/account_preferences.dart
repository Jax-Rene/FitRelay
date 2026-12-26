import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'credential_store.dart';

/// Storage mode resolved for the current account session.
enum AccountStorageMode {
  /// Signed in with a resolved opaque account identifier.
  scoped,

  /// Explicitly signed out; account-scoped reads return null and writes no-op.
  signedOut,

  /// Standalone/legacy unmanaged environment (e.g. isolated widget/unit tests
  /// that populate unprefixed SharedPreferences without auth session keys).
  unscopedLegacy,
}

/// Derives stable, opaque local account identifiers from server origin and API
/// key without ever persisting or logging raw credentials in account storage.
abstract final class AccountIdentity {
  static const String keyPrefix = 'acct_v1_';
  static const String keySeparator = '__';
  static const String legacyUnownedPrefix = 'legacy_unowned_v1__';
  static const String activeAccountIdPrefKey = 'active_account_id_v1';
  static const String sessionStatePrefKey = 'account_session_state_v1';
  static const String legacyUnownedArchivedPrefKey =
      'legacy_unowned_archived_v1';
  static const String keyHint = 'access_key_hint';
  static String maskedKey(String value) =>
      value.length <= 4 ? '••••' : '••••${value.substring(value.length - 4)}';

  static String normalizeOrigin(String origin) {
    final trimmed = origin.trim();
    if (trimmed.isEmpty) return '';
    final parsed = Uri.tryParse(trimmed);
    if (parsed != null && parsed.hasScheme && parsed.host.isNotEmpty) {
      final normalizedPath = parsed.path.replaceFirst(RegExp(r'/+$'), '');
      return parsed
          .replace(
            scheme: parsed.scheme.toLowerCase(),
            host: parsed.host.toLowerCase(),
            path: normalizedPath,
          )
          .toString();
    }
    return trimmed.replaceFirst(RegExp(r'/+$'), '');
  }

  /// Returns a deterministic SHA-256 hex digest for [origin] + [apiKey].
  static String deriveId({
    required String origin,
    required String apiKey,
  }) {
    final normalizedOrigin = normalizeOrigin(origin);
    final trimmedKey = apiKey.trim();
    final canonical =
        'fitrelay-account-v1:${normalizedOrigin.length}:$normalizedOrigin:${trimmedKey.length}:$trimmedKey';
    return sha256.convert(utf8.encode(canonical)).toString();
  }

  /// Fallback opaque identifier for an already-active pre-isolation install
  /// that has an access token but no stored API key.
  static String deriveLegacyTokenId({
    required String origin,
    required String accessToken,
  }) {
    final normalizedOrigin = normalizeOrigin(origin);
    final trimmedToken = accessToken.trim();
    final canonical =
        'fitrelay-legacy-token-v1:${normalizedOrigin.length}:$normalizedOrigin:${trimmedToken.length}:$trimmedToken';
    return 'legacy_${sha256.convert(utf8.encode(canonical)).toString()}';
  }

  static String scopedKey(String accountId, String key) =>
      '$keyPrefix$accountId$keySeparator$key';

  static String legacyUnownedKey(String key) => '$legacyUnownedPrefix$key';
}

/// Thin per-identity wrapper over [SharedPreferences] that namespaces all
/// account-scoped keys, migrates active pre-isolation upgrades, quarantines
/// orphaned signed-out legacy data without deleting or reassigning it, and
/// fences stale async operations across logout/account switches.
class AccountPreferences {
  AccountPreferences._({
    required this._prefs,
    required this.mode,
    required this.accountId,
    required this._epoch,
  });

  static const String _stateActive = 'active';
  static const String _stateSignedOut = 'signed_out';
  static const String signedOutState = _stateSignedOut;

  /// All SharedPreferences keys belonging to a user account rather than the
  /// device/app as a whole.
  static const List<String> accountScopedKeys = [
    // Onboarding
    'onboarding_completed',
    // Profile
    'profile_sex',
    'profile_birthday_ms',
    'profile_height_cm',
    'profile_weight_kg',
    'profile_experience',
    'profile_limitation',
    'profile_environment',
    'profile_coaching_tone',
    'profile_note',
    // Workout history & legacy stats
    'workout_records_v1',
    'last_completed_sets',
    'last_duration_seconds',
    'last_completed_at_ms',
    // Derived training stats, preferences & presets
    'exercise_capabilities_v1',
    'muscle_states_v1',
    'exercise_preferences_v1',
    'exercise_presets_v1',
    // Course packs & offline sync queues / dirty flags
    'workout_course_packs_v1',
    'dirty_course_packs_v1',
    'deleted_course_packs_v1',
    'dirty_exercise_presets_v1',
    'deleted_exercise_presets_v1',
    'server_sync_v1_bootstrapped',
    // Active session, intent, cached plan & greeting
    'last_training_intent_v1',
    'active_workout_session_v1',
    'today_cached_plan_v1',
    'coach_greeting_cache_v1',
    // Coach memories, chat & dirty flags
    'coach_memories_v1',
    'kimo_chat_messages_v1',
    'dirty_coach_memories_v1',
    'deleted_coach_memories_v1',
    // Weather / location toggle & cache
    'weather_sync_enabled_v1',
    'environment_location',
    'environment_weather',
    'environment_humidity',
    'environment_updated_at_ms',
    // Health Connect cache
    'health_connect_summary_v1',
    'health_connect_consent_v1',
    'health_cloud_sharing_enabled_v1',
  ];

  static int _sessionEpoch = 0;
  static String? _lastManagedAccountId;
  static String? _lastManagedState;

  /// Monotonic counter incremented on logout and account switches.
  static int get currentEpoch => _sessionEpoch;

  final SharedPreferences _prefs;
  final AccountStorageMode mode;
  final String? accountId;
  final int _epoch;

  bool get isScoped => mode == AccountStorageMode.scoped && accountId != null;
  bool get isSignedOut => mode == AccountStorageMode.signedOut;
  bool get canWrite => mode != AccountStorageMode.signedOut;
  bool get canSync => mode != AccountStorageMode.signedOut;

  /// Resolves the current account storage view without mutating state unless
  /// an active pre-isolation session needs one-time upgrade migration.
  static Future<AccountPreferences> resolve([SharedPreferences? prefs]) async {
    final p = prefs ?? await SharedPreferences.getInstance();
    final activeId = p.getString(AccountIdentity.activeAccountIdPrefKey);
    final sessionState = p.getString(AccountIdentity.sessionStatePrefKey);
    final localSessionActive = p.getBool('local_session_active');

    if (localSessionActive == false || sessionState == _stateSignedOut) {
      return AccountPreferences._(
        prefs: p,
        mode: AccountStorageMode.signedOut,
        accountId: null,
        epoch: _sessionEpoch,
      );
    }

    if (activeId != null && activeId.isNotEmpty) {
      return AccountPreferences._(
        prefs: p,
        mode: AccountStorageMode.scoped,
        accountId: activeId,
        epoch: _sessionEpoch,
      );
    }

    if (localSessionActive == true) {
      return restoreSession(p);
    }

    return AccountPreferences._(
      prefs: p,
      mode: AccountStorageMode.unscopedLegacy,
      accountId: null,
      epoch: _sessionEpoch,
    );
  }

  /// Restores the persisted session at app startup.
  ///
  /// - If a user is already signed in (`local_session_active == true`),
  ///   enforces [expectedOrigin] (or [defaultOrigin] when provided) using
  ///   normalized origin semantics, resolves their opaque account ID, and
  ///   migrates any unprefixed legacy keys into that account's namespace
  ///   (active upgrade). Fails closed if origin/scope cannot be established.
  /// - If signed out, quarantines any unprefixed orphaned legacy keys into
  ///   the non-destructive `legacy_unowned_v1__` archive so future sign-ins
  ///   never inherit or lose unowned history.
  static Future<AccountPreferences> restoreSession(
    SharedPreferences prefs, {
    String? expectedOrigin,
    String? defaultOrigin,
    CredentialStore? credentialStore,
  }) async {
    final store = credentialStore ?? CredentialStore.instance;
    final localSessionActive = prefs.getBool('local_session_active') ?? false;
    if (!localSessionActive) {
      await _finalizeSignedOutRestore(prefs, credentialStore: store);
      return AccountPreferences._(
        prefs: prefs,
        mode: AccountStorageMode.signedOut,
        accountId: null,
        epoch: _sessionEpoch,
      );
    }

    final rawExpectedOrigin = expectedOrigin ?? defaultOrigin;
    final normalizedExpectedOrigin = rawExpectedOrigin == null
        ? null
        : CredentialStore.normalizeOrigin(rawExpectedOrigin);
    final storedOrigin =
        prefs.getString(CredentialStore.prefKeyOrigin)?.trim() ?? '';
    final normalizedStoredOrigin = CredentialStore.normalizeOrigin(
      storedOrigin,
    );
    // Fail closed if persisted origin is missing or does not match the
    // expected server origin under normalized origin semantics.
    if (normalizedStoredOrigin.isEmpty ||
        (rawExpectedOrigin != null &&
            (normalizedExpectedOrigin == null ||
                normalizedExpectedOrigin.isEmpty ||
                normalizedStoredOrigin != normalizedExpectedOrigin))) {
      await _finalizeSignedOutRestore(prefs, credentialStore: store);
      return AccountPreferences._(
        prefs: prefs,
        mode: AccountStorageMode.signedOut,
        accountId: null,
        epoch: _sessionEpoch,
      );
    }

    final credential = await store.readToken(
      prefs,
      expectedOrigin: rawExpectedOrigin ?? storedOrigin,
    );
    if (credential.status == CredentialReadStatus.storageError) {
      // Fail closed to signed-out UI on secure storage plugin failure without
      // crashing startup or wiping/quarantining persisted user data.
      if (_lastManagedAccountId != null ||
          _lastManagedState != _stateSignedOut) {
        _lastManagedAccountId = null;
        _lastManagedState = _stateSignedOut;
        _sessionEpoch++;
      }
      final epoch = _sessionEpoch;
      await prefs.setString(
        AccountIdentity.sessionStatePrefKey,
        _stateSignedOut,
      );
      return AccountPreferences._(
        prefs: prefs,
        mode: AccountStorageMode.signedOut,
        accountId: null,
        epoch: epoch,
      );
    }

    final accessToken = credential.token?.trim();
    if (!credential.hasToken || accessToken == null || accessToken.isEmpty) {
      await _finalizeSignedOutRestore(prefs, credentialStore: store);
      return AccountPreferences._(
        prefs: prefs,
        mode: AccountStorageMode.signedOut,
        accountId: null,
        epoch: _sessionEpoch,
      );
    }

    final existingActiveId = prefs.getString(
      AccountIdentity.activeAccountIdPrefKey,
    );
    final effectiveOrigin = storedOrigin;
    final savedKey = prefs.getString('saved_api_key')?.trim();

    final String targetId;
    if (savedKey != null && savedKey.isNotEmpty) {
      targetId = AccountIdentity.deriveId(
        origin: effectiveOrigin,
        apiKey: savedKey,
      );
    } else if (existingActiveId != null && existingActiveId.isNotEmpty) {
      targetId = existingActiveId;
    } else {
      targetId = AccountIdentity.deriveLegacyTokenId(
        origin: effectiveOrigin,
        accessToken: accessToken,
      );
    }

    if (_lastManagedAccountId != targetId ||
        _lastManagedState != _stateActive) {
      _lastManagedAccountId = targetId;
      _lastManagedState = _stateActive;
      _sessionEpoch++;
    }
    final epoch = _sessionEpoch;

    // Only adopt unprefixed legacy keys on an active upgrade where no scoped
    // account had been recorded yet; otherwise quarantine any stray keys.
    if (existingActiveId == null || existingActiveId.isEmpty) {
      await _migrateLegacyKeysToAccount(prefs, targetId);
    } else {
      await _quarantineLegacyUnownedData(prefs);
    }

    await prefs.setString(AccountIdentity.activeAccountIdPrefKey, targetId);
    await prefs.setString(AccountIdentity.sessionStatePrefKey, _stateActive);
    if (savedKey != null && savedKey.isNotEmpty) {
      await prefs.setString(AccountIdentity.keyHint, AccountIdentity.maskedKey(savedKey));
      await prefs.remove('saved_api_key');
    }

    return AccountPreferences._(
      prefs: prefs,
      mode: AccountStorageMode.scoped,
      accountId: targetId,
      epoch: epoch,
    );
  }

  /// Attributes unprefixed legacy account-scoped keys to their provable owner
  /// namespace before a login overwrites legacy ownership context.
  ///
  /// Only migrates when an active pre-isolation legacy session is still
  /// present (`local_session_active == true`, no `active_account_id_v1`) with
  /// a non-empty `saved_api_key`, a credential marker, and a stored origin
  /// matching [expectedOrigin]. Otherwise returns `null` so [activateForLogin]
  /// quarantines any unknown-ownership legacy keys.
  static Future<String?> attributeProvablyOwnedLegacyData(
    SharedPreferences prefs, {
    required String expectedOrigin,
  }) async {
    if (prefs.getBool('local_session_active') != true) return null;
    final existingActiveId = prefs.getString(
      AccountIdentity.activeAccountIdPrefKey,
    );
    if (existingActiveId != null && existingActiveId.isNotEmpty) return null;

    final savedKey = prefs.getString('saved_api_key')?.trim();
    if (savedKey == null || savedKey.isEmpty) return null;
    if (!CredentialStore.hasCredentialMarker(prefs)) return null;

    final storedOrigin =
        prefs.getString(CredentialStore.prefKeyOrigin)?.trim() ?? '';
    final normalizedStoredOrigin = CredentialStore.normalizeOrigin(
      storedOrigin,
    );
    final normalizedExpectedOrigin = CredentialStore.normalizeOrigin(
      expectedOrigin,
    );
    if (normalizedStoredOrigin.isEmpty ||
        normalizedExpectedOrigin.isEmpty ||
        normalizedStoredOrigin != normalizedExpectedOrigin) {
      return null;
    }

    final ownerId = AccountIdentity.deriveId(
      origin: storedOrigin,
      apiKey: savedKey,
    );
    await _migrateLegacyKeysToAccount(prefs, ownerId);
    await prefs.remove('saved_api_key');
    return ownerId;
  }

  /// Activates the scoped storage namespace for a freshly authenticated user.
  ///
  /// Never adopts unprefixed legacy keys into a newly signed-in account; any
  /// leftover legacy keys are quarantined first.
  static Future<AccountPreferences> activateForLogin(
    SharedPreferences prefs, {
    required String origin,
    required String apiKey,
  }) async {
    final targetId = AccountIdentity.deriveId(origin: origin, apiKey: apiKey);
    _lastManagedAccountId = targetId;
    _lastManagedState = _stateActive;
    final epoch = ++_sessionEpoch;

    await _quarantineLegacyUnownedData(prefs);
    await prefs.setString(AccountIdentity.activeAccountIdPrefKey, targetId);
    await prefs.setString(AccountIdentity.sessionStatePrefKey, _stateActive);
    await prefs.setString(AccountIdentity.keyHint, AccountIdentity.maskedKey(apiKey.trim()));
    await prefs.remove('saved_api_key');
    if (prefs.getBool('local_session_active') != true) {
      await prefs.setBool('local_session_active', true);
    }

    return AccountPreferences._(
      prefs: prefs,
      mode: AccountStorageMode.scoped,
      accountId: targetId,
      epoch: epoch,
    );
  }

  static Future<void> _finalizeSignedOutRestore(
    SharedPreferences prefs, {
    required CredentialStore credentialStore,
  }) async {
    await prefs.setBool('local_session_active', false);
    await prefs.remove('saved_api_key');
    await prefs.remove(AccountIdentity.keyHint);
    await credentialStore.clearToken(prefs);
    if (_lastManagedAccountId != null || _lastManagedState != _stateSignedOut) {
      _lastManagedAccountId = null;
      _lastManagedState = _stateSignedOut;
      _sessionEpoch++;
    }
    await _quarantineLegacyUnownedData(prefs);
    await prefs.remove(AccountIdentity.activeAccountIdPrefKey);
    await prefs.setString(
      AccountIdentity.sessionStatePrefKey,
      _stateSignedOut,
    );
  }

  /// Deactivates the current account scope without deleting its stored data so
  /// the same user recovers all local-only history and pending sync queues on
  /// future sign-in.
  static Future<void> signOut(
    SharedPreferences prefs, {
    CredentialStore? credentialStore,
    bool clearCredentials = true,
  }) async {
    _lastManagedAccountId = null;
    _lastManagedState = _stateSignedOut;
    _sessionEpoch++;
    await prefs.setBool('local_session_active', false);
    await prefs.remove('saved_api_key');
    await prefs.remove(AccountIdentity.keyHint);
    if (clearCredentials) {
      await (credentialStore ?? CredentialStore.instance).clearToken(prefs);
    }
    await _quarantineLegacyUnownedData(prefs);
    await prefs.remove(AccountIdentity.activeAccountIdPrefKey);
    await prefs.setString(
      AccountIdentity.sessionStatePrefKey,
      _stateSignedOut,
    );
  }

  /// Returns true if this handle still represents the currently active session.
  bool isStillActive([SharedPreferences? prefs]) {
    final p = prefs ?? _prefs;
    if (mode == AccountStorageMode.signedOut) return false;
    if (_epoch != _sessionEpoch) return false;

    final activeId = p.getString(AccountIdentity.activeAccountIdPrefKey);
    final sessionState = p.getString(AccountIdentity.sessionStatePrefKey);
    final localSessionActive = p.getBool('local_session_active');
    if (localSessionActive == false || sessionState == _stateSignedOut) {
      return false;
    }

    if (mode == AccountStorageMode.scoped) {
      return accountId != null &&
          accountId!.isNotEmpty &&
          activeId == accountId &&
          sessionState != _stateSignedOut;
    }

    return activeId == null &&
        sessionState == null &&
        localSessionActive == null;
  }

  String _resolveKey(String key) {
    if (mode == AccountStorageMode.scoped && accountId != null) {
      return AccountIdentity.scopedKey(accountId!, key);
    }
    return key;
  }

  String? getString(String key) {
    if (!isStillActive()) return null;
    return _prefs.getString(_resolveKey(key));
  }

  int? getInt(String key) {
    if (!isStillActive()) return null;
    return _prefs.getInt(_resolveKey(key));
  }

  double? getDouble(String key) {
    if (!isStillActive()) return null;
    return _prefs.getDouble(_resolveKey(key));
  }

  bool? getBool(String key) {
    if (!isStillActive()) return null;
    return _prefs.getBool(_resolveKey(key));
  }

  List<String>? getStringList(String key) {
    if (!isStillActive()) return null;
    return _prefs.getStringList(_resolveKey(key));
  }

  bool containsKey(String key) {
    if (!isStillActive()) return false;
    return _prefs.containsKey(_resolveKey(key));
  }

  Future<bool> setString(String key, String value) async {
    if (!isStillActive()) return false;
    return _prefs.setString(_resolveKey(key), value);
  }

  Future<bool> setInt(String key, int value) async {
    if (!isStillActive()) return false;
    return _prefs.setInt(_resolveKey(key), value);
  }

  Future<bool> setDouble(String key, double value) async {
    if (!isStillActive()) return false;
    return _prefs.setDouble(_resolveKey(key), value);
  }

  Future<bool> setBool(String key, bool value) async {
    if (!isStillActive()) return false;
    return _prefs.setBool(_resolveKey(key), value);
  }

  Future<bool> setStringList(String key, List<String> value) async {
    if (!isStillActive()) return false;
    return _prefs.setStringList(_resolveKey(key), value);
  }

  Future<bool> remove(String key) async {
    if (!isStillActive()) return false;
    return _prefs.remove(_resolveKey(key));
  }

  /// Removes all account-scoped keys for this account only, preserving other
  /// accounts' namespaces and global device preferences.
  Future<void> removeAllAccountKeys() async {
    if (!isStillActive()) return;
    for (final key in accountScopedKeys) {
      await _prefs.remove(_resolveKey(key));
    }
  }

  static Future<void> _migrateLegacyKeysToAccount(
    SharedPreferences prefs,
    String targetAccountId,
  ) async {
    for (final key in accountScopedKeys) {
      if (!prefs.containsKey(key)) continue;
      final destKey = AccountIdentity.scopedKey(targetAccountId, key);
      if (!prefs.containsKey(destKey)) {
        await _copyPrefValue(prefs, key, destKey);
      }
      await prefs.remove(key);
    }
  }

  static Future<void> _quarantineLegacyUnownedData(
    SharedPreferences prefs,
  ) async {
    var quarantinedAny = false;
    for (final key in accountScopedKeys) {
      if (!prefs.containsKey(key)) continue;
      final archiveKey = AccountIdentity.legacyUnownedKey(key);
      if (!prefs.containsKey(archiveKey)) {
        await _copyPrefValue(prefs, key, archiveKey);
      }
      await prefs.remove(key);
      quarantinedAny = true;
    }
    if (quarantinedAny) {
      await prefs.setBool(AccountIdentity.legacyUnownedArchivedPrefKey, true);
    }
  }

  static Future<void> _copyPrefValue(
    SharedPreferences prefs,
    String fromKey,
    String toKey,
  ) async {
    final value = prefs.get(fromKey);
    if (value == null) return;
    if (value is bool) {
      await prefs.setBool(toKey, value);
    } else if (value is int) {
      await prefs.setInt(toKey, value);
    } else if (value is double) {
      await prefs.setDouble(toKey, value);
    } else if (value is String) {
      await prefs.setString(toKey, value);
    } else if (value is List) {
      final list = prefs.getStringList(fromKey);
      if (list != null) {
        await prefs.setStringList(toKey, list);
      }
    }
  }
}
