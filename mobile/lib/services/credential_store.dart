import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Minimal key-value interface over OS-protected secure storage so tests can
/// inject deterministic or failing backends without stubbing method channels.
abstract interface class SecureKeyValueStorage {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Production [SecureKeyValueStorage] backed by [FlutterSecureStorage].
class FlutterSecureKeyValueStorage implements SecureKeyValueStorage {
  const FlutterSecureKeyValueStorage([
    FlutterSecureStorage storage = const FlutterSecureStorage(),
  ]) : _storage = storage;

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// Thrown when OS-protected secure storage cannot persist or verify a token.
class CredentialStorageException implements Exception {
  const CredentialStorageException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Outcome of reading the active access token from [CredentialStore].
enum CredentialReadStatus {
  /// Valid credential read from secure storage (or verified after migration).
  found,

  /// No valid credential exists (missing ref/token, origin mismatch, or stale ref).
  missing,

  /// Secure storage plugin threw an error or failed read-back verification.
  storageError,
}

class CredentialReadResult {
  const CredentialReadResult._({
    required this.status,
    this.token,
    this.tokenRef,
    this.origin,
    this.migrated = false,
  });

  const CredentialReadResult.found({
    required String token,
    required String tokenRef,
    required String origin,
    bool migrated = false,
  }) : this._(
         status: CredentialReadStatus.found,
         token: token,
         tokenRef: tokenRef,
         origin: origin,
         migrated: migrated,
       );

  const CredentialReadResult.missing()
    : this._(status: CredentialReadStatus.missing);

  const CredentialReadResult.storageError()
    : this._(status: CredentialReadStatus.storageError);

  final CredentialReadStatus status;
  final String? token;
  final String? tokenRef;
  final String? origin;
  final bool migrated;

  bool get hasToken =>
      status == CredentialReadStatus.found &&
      token != null &&
      token!.isNotEmpty &&
      tokenRef != null &&
      tokenRef!.isNotEmpty;
}

/// Stores the persistent `access_token` in OS-protected secure storage gated by
/// an opaque reference (`access_token_ref`) and origin (`access_token_origin`)
/// in [SharedPreferences].
///
/// - Prevents stale secure tokens from being reused after preference resets.
/// - Migrates legacy plaintext `access_token` entries lazily on read only after
///   verifying the secure write via read-back, then removes the plaintext key.
/// - Never falls back to plaintext writes and never stores invite keys.
class CredentialStore {
  CredentialStore({SecureKeyValueStorage? storage})
    : _storage = storage ?? const FlutterSecureKeyValueStorage();

  static final CredentialStore instance = CredentialStore();

  /// Legacy plaintext SharedPreferences key (read-only for migration).
  static const String prefKeyLegacyAccessToken = 'access_token';

  /// Opaque non-secret reference in SharedPreferences gating secure reads.
  static const String prefKeyTokenRef = 'access_token_ref';

  /// Server origin bound to the active credential.
  static const String prefKeyOrigin = 'access_token_origin';

  /// Rotate between two slots so a failed replacement cannot overwrite the
  /// current session. Original refs and legacy upgrades use the first slot.
  static const String secureKeyAccessToken = 'fitrelay_access_token_v1';

  static const _alternateKey = 'fitrelay_access_token_v1_alt';
  static const _alternatePrefix = 'tokref2_';

  static String _slotFor(String ref) =>
      ref.startsWith(_alternatePrefix) ? _alternateKey : secureKeyAccessToken;

  static const String _prefKeyLocalSessionActive = 'local_session_active';

  static final Random _random = Random.secure();
  final SecureKeyValueStorage _storage;
  Future<void>? _pending;

  static String _generateRef({bool alternate = false}) =>
      '${alternate ? _alternatePrefix : "tokref_"}${base64UrlEncode(List.generate(16, (_) => _random.nextInt(256)))}';

  /// Parses [url] as a canonical http(s) base URI keeping lowercase scheme and
  /// host, non-default port, and normalized base path without trailing slashes,
  /// while stripping userInfo, query, and fragment.
  static Uri? tryParseOriginUri(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return null;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return null;
    try {
      final normalized = uri.normalizePath();
      final segments = normalized.pathSegments.toList();
      while (segments.isNotEmpty && segments.last.isEmpty) {
        segments.removeLast();
      }
      return Uri(
        scheme: scheme,
        host: normalized.host.toLowerCase(),
        port: normalized.hasPort ? normalized.port : null,
        pathSegments: segments.isEmpty ? null : segments,
      );
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  static String normalizeOrigin(String url) =>
      tryParseOriginUri(url)?.toString() ?? '';

  /// Returns true if [prefs] holds either a secure reference or a legacy token.
  static bool hasCredentialMarker(SharedPreferences prefs) {
    final ref = prefs.getString(prefKeyTokenRef)?.trim();
    if (ref != null && ref.isNotEmpty) return true;
    final legacy = prefs.getString(prefKeyLegacyAccessToken)?.trim();
    return legacy != null && legacy.isNotEmpty;
  }

  Future<T> _serialized<T>(Future<T> Function() action) async {
    final previous = _pending;
    final done = Completer<void>();
    _pending = done.future;
    try {
      if (previous != null) await previous;
      return await action();
    } finally {
      if (identical(_pending, done.future)) _pending = null;
      done.complete();
    }
  }

  /// Reads the active access token if gated by a matching opaque ref (and
  /// optional [expectedOrigin]), migrating a legacy plaintext token on read
  /// once read-back verification succeeds.
  Future<CredentialReadResult> readToken(
    SharedPreferences prefs, {
    String? expectedOrigin,
  }) => _serialized(() => _readLocked(prefs, expectedOrigin: expectedOrigin));

  /// Persists a newly issued [token] into OS-protected storage, verifies it via
  /// read-back, then commits the opaque ref and [origin] into [prefs].
  ///
  /// Returns the committed opaque ref, or `null` if [isCancelled] became true
  /// before commit. Throws [CredentialStorageException] on plugin or read-back
  /// failure without falling back to plaintext storage.
  Future<String?> saveToken(
    SharedPreferences prefs, {
    required String token,
    required String origin,
    bool Function()? isCancelled,
    Future<void> Function()? beforeCommit,
  }) => _serialized(() async {
    final trimmedToken = token.trim();
    final trimmedOrigin = origin.trim();
    final normalizedOrigin = normalizeOrigin(trimmedOrigin);
    if (trimmedToken.isEmpty || normalizedOrigin.isEmpty) {
      throw const CredentialStorageException('访问凭证或服务器地址无效');
    }
    if (isCancelled?.call() ?? false) {
      return null;
    }

    final previousRef = prefs.getString(prefKeyTokenRef)?.trim() ?? '';
    final newRef = _generateRef(
      alternate:
          previousRef.isNotEmpty &&
          _slotFor(previousRef) == secureKeyAccessToken,
    );
    final slot = _slotFor(newRef);
    final payload = _StoredCredentialPayload(
      ref: newRef,
      origin: normalizedOrigin,
      token: trimmedToken,
    );
    try {
      await _storage.write(slot, payload.encode());
      final readBack = await _storage.read(slot);
      final verified = _StoredCredentialPayload.tryDecode(readBack);
      if (verified == null ||
          verified.ref != newRef ||
          verified.origin != normalizedOrigin ||
          verified.token != trimmedToken) {
        throw const CredentialStorageException('安全存储写入校验失败');
      }
    } on CredentialStorageException {
      await _deleteSlotBestEffort(slot);
      rethrow;
    } catch (_) {
      await _deleteSlotBestEffort(slot);
      throw const CredentialStorageException('安全存储暂不可用');
    }

    var committed = false;
    try {
      if (isCancelled?.call() ?? false) return null;
      // Atomically ordered with reads and sign-out. Only now may the caller
      // suspend the old account, before the new ref becomes observable.
      await beforeCommit?.call();
      if (isCancelled?.call() ?? false) return null;
      if (!await prefs.setString(prefKeyOrigin, normalizedOrigin) ||
          !await prefs.setString(prefKeyTokenRef, newRef)) {
        await prefs.reload();
        throw const CredentialStorageException('无法保存登录信息，请检查设备存储');
      }
      committed = true;
      await prefs.remove(prefKeyLegacyAccessToken);
      if (previousRef.isNotEmpty) {
        await _deleteSlotBestEffort(_slotFor(previousRef));
      }
      return newRef;
    } finally {
      if (!committed) await _deleteSlotBestEffort(slot);
    }
  });

  /// Clears preference markers first and best-effort deletes the secure token.
  /// Never throws on plugin failure so logout/reset cannot crash the UI.
  Future<void> clearToken(SharedPreferences prefs) =>
      _serialized(() => _clearLocked(prefs));

  /// Atomically clears credentials only if the currently active credential for
  /// [expectedOrigin] still matches [expectedToken] and [expectedRef].
  Future<bool> clearTokenIfMatches(
    SharedPreferences prefs, {
    required String expectedToken,
    required String expectedRef,
    required String expectedOrigin,
    bool Function()? isCancelled,
  }) => _serialized(() async {
    if (isCancelled?.call() ?? false) return false;
    final current = await _readLocked(prefs, expectedOrigin: expectedOrigin);
    if (isCancelled?.call() ?? false) return false;

    final currentRef = prefs.getString(prefKeyTokenRef)?.trim();
    final storedOrigin = prefs.getString(prefKeyOrigin)?.trim() ?? '';
    final originMatches =
        storedOrigin.isNotEmpty &&
        normalizeOrigin(storedOrigin) == normalizeOrigin(expectedOrigin);

    if (current.status == CredentialReadStatus.storageError &&
        originMatches &&
        currentRef == expectedRef) {
      await _clearLocked(prefs);
      return true;
    }

    if (!current.hasToken ||
        current.token != expectedToken ||
        current.tokenRef != expectedRef) {
      return false;
    }
    await _clearLocked(prefs);
    return true;
  });

  /// Atomically clears credentials only if [prefs] still points to [expectedRef].
  Future<bool> clearTokenIfRefMatches(
    SharedPreferences prefs, {
    required String expectedRef,
  }) => _serialized(() async {
    final currentRef = prefs.getString(prefKeyTokenRef)?.trim();
    if (currentRef != expectedRef) {
      await _deleteIfRefMatchesBestEffort(expectedRef);
      return false;
    }
    await _clearLocked(prefs);
    return true;
  });

  Future<CredentialReadResult> _readLocked(
    SharedPreferences prefs, {
    String? expectedOrigin,
  }) async {
    final storedOrigin = prefs.getString(prefKeyOrigin)?.trim() ?? '';
    final normalizedStoredOrigin = normalizeOrigin(storedOrigin);
    if (expectedOrigin != null) {
      final normalizedExpected = normalizeOrigin(expectedOrigin);
      if (normalizedStoredOrigin.isEmpty ||
          normalizedStoredOrigin != normalizedExpected) {
        return const CredentialReadResult.missing();
      }
    }

    final tokenRef = prefs.getString(prefKeyTokenRef)?.trim();
    final legacyToken = prefs.getString(prefKeyLegacyAccessToken)?.trim();
    final hasRef = tokenRef != null && tokenRef.isNotEmpty;
    final hasLegacy = legacyToken != null && legacyToken.isNotEmpty;

    if (!hasRef && !hasLegacy) {
      return const CredentialReadResult.missing();
    }

    if (tokenRef != null && tokenRef.isNotEmpty) {
      final String? rawSecure;
      try {
        rawSecure = await _storage.read(_slotFor(tokenRef));
      } catch (_) {
        return const CredentialReadResult.storageError();
      }
      final parsed = _StoredCredentialPayload.tryDecode(rawSecure);
      // Once the marker exists a leftover legacy value must never replace it.
      if (parsed == null ||
          parsed.ref != tokenRef ||
          parsed.origin != normalizedStoredOrigin) {
        return const CredentialReadResult.missing();
      }
      if (hasLegacy) await prefs.remove(prefKeyLegacyAccessToken);
      return CredentialReadResult.found(
        token: parsed.token,
        tokenRef: tokenRef,
        origin: storedOrigin,
      );
    }

    if (legacyToken == null || legacyToken.isEmpty) {
      return const CredentialReadResult.missing();
    }
    return _migrateLegacyLocked(
      prefs,
      legacyToken: legacyToken,
      storedOrigin: storedOrigin,
      normalizedOrigin: normalizedStoredOrigin,
      previousRef: tokenRef,
    );
  }

  Future<CredentialReadResult> _migrateLegacyLocked(
    SharedPreferences prefs, {
    required String legacyToken,
    required String storedOrigin,
    required String normalizedOrigin,
    required String? previousRef,
  }) async {
    final newRef = _generateRef();
    final payload = _StoredCredentialPayload(
      ref: newRef,
      origin: normalizedOrigin,
      token: legacyToken,
    );
    try {
      await _storage.write(secureKeyAccessToken, payload.encode());
      final readBack = await _storage.read(secureKeyAccessToken);
      final verified = _StoredCredentialPayload.tryDecode(readBack);
      if (verified == null ||
          verified.ref != newRef ||
          verified.origin != normalizedOrigin ||
          verified.token != legacyToken) {
        return const CredentialReadResult.storageError();
      }
    } catch (_) {
      return const CredentialReadResult.storageError();
    }

    // Abort commit if preferences changed externally while awaiting secure I/O.
    final currentLegacy = prefs.getString(prefKeyLegacyAccessToken)?.trim();
    final currentRef = prefs.getString(prefKeyTokenRef)?.trim();
    if (prefs.getBool(_prefKeyLocalSessionActive) == false ||
        (prefs.getString(prefKeyOrigin)?.trim() ?? '') != storedOrigin ||
        currentLegacy != legacyToken ||
        currentRef != previousRef) {
      await _deleteIfRefMatchesBestEffort(newRef);
      return const CredentialReadResult.missing();
    }

    if (!await prefs.setString(prefKeyTokenRef, newRef)) {
      await prefs.reload();
      return const CredentialReadResult.storageError();
    }
    await prefs.remove(prefKeyLegacyAccessToken);
    return CredentialReadResult.found(
      token: legacyToken,
      tokenRef: newRef,
      origin: storedOrigin,
      migrated: true,
    );
  }

  Future<void> _clearLocked(SharedPreferences prefs) async {
    // Clear preference markers first so a plugin delete failure cannot leave
    // a stale secure token readable.
    await prefs.remove(prefKeyTokenRef);
    await prefs.remove(prefKeyLegacyAccessToken);
    await prefs.remove(prefKeyOrigin);
    await _deleteSlotBestEffort(secureKeyAccessToken);
    await _deleteSlotBestEffort(_alternateKey);
  }

  Future<void> _deleteSlotBestEffort(String slot) async {
    try {
      await _storage.delete(slot);
    } catch (_) {
      // An orphaned payload is never read without a matching active ref.
    }
  }

  Future<void> _deleteIfRefMatchesBestEffort(String expectedRef) async {
    try {
      final raw = await _storage.read(_slotFor(expectedRef));
      final parsed = _StoredCredentialPayload.tryDecode(raw);
      if (parsed != null && parsed.ref == expectedRef) {
        await _storage.delete(_slotFor(expectedRef));
      }
    } catch (_) {
      // Best-effort cleanup only.
    }
  }
}

class _StoredCredentialPayload {
  const _StoredCredentialPayload({
    required this.ref,
    required this.origin,
    required this.token,
  });

  final String ref;
  final String origin;
  final String token;

  String encode() => jsonEncode(<String, String>{
    'ref': ref,
    'origin': origin,
    'token': token,
  });

  static _StoredCredentialPayload? tryDecode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final ref = (decoded['ref'] as String?)?.trim() ?? '';
      final origin = (decoded['origin'] as String?)?.trim() ?? '';
      final token = (decoded['token'] as String?)?.trim() ?? '';
      if (ref.isEmpty || token.isEmpty) return null;
      return _StoredCredentialPayload(ref: ref, origin: origin, token: token);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }
}
