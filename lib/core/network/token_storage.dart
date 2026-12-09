import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class TokenPair {
  final String accessToken;
  final String? refreshToken;
  const TokenPair(this.accessToken, this.refreshToken);
}

/// Thread-safe, in-memory cached token store backed by [FlutterSecureStorage].
///
/// Coalesces concurrent cold-start reads into a single parallel storage read,
/// tracks a [generation] counter to prevent stale disk reads or out-of-order
/// refreshes from overwriting newer sessions, and decodes JWT `exp` claims
/// locally so the interceptor can refresh proactively before 401 storms.
class TokenStorage {
  TokenStorage([FlutterSecureStorage? s])
      : _s = s ?? const FlutterSecureStorage();
  final FlutterSecureStorage _s;

  static const _kAccess = 'access_token';
  static const _kRefresh = 'refresh_token';
  static const _kDevSession = 'is_dev_session';

  String? _access;
  String? _refresh;
  bool? _isDev;
  bool _loaded = false;
  Future<void>? _loadFuture;
  int _generation = 0;

  /// Monotonically incremented on every [save], [saveDevSession], and [clear].
  int get generation => _generation;

  Future<void> _ensureLoaded() {
    if (_loaded) return Future.value();
    return _loadFuture ??= _loadFromDisk();
  }

  Future<void> _loadFromDisk() async {
    final startGen = _generation;
    try {
      final results = await Future.wait<String?>([
        _s.read(key: _kAccess),
        _s.read(key: _kRefresh),
        _s.read(key: _kDevSession),
      ]);
      // Ignore stale load if save/clear ran while secure storage was reading.
      if (startGen != _generation) return;
      _access = results[0];
      _refresh = results[1];
      _isDev = results[2] == 'true';
      _loaded = true;
    } finally {
      _loadFuture = null;
    }
  }

  Future<String?> get accessToken async {
    await _ensureLoaded();
    return _access;
  }

  Future<String?> get refreshToken async {
    await _ensureLoaded();
    return _refresh;
  }

  Future<bool> get isDevSession async {
    await _ensureLoaded();
    return _isDev == true;
  }

  Future<bool> get hasSession async {
    final t = await accessToken;
    return t != null && t.isNotEmpty;
  }

  /// Decodes the JSON payload map of a JWT without verifying the signature.
  /// Returns `null` if [token] is not a standard 3-part JWT.
  static Map<String, dynamic>? decodeJwtPayload(String? token) {
    if (token == null || token.isEmpty) return null;
    final parts = token.split('.');
    if (parts.length != 3) return null;
    try {
      final normalized = base64Url.normalize(parts[1]);
      final jsonStr = utf8.decode(base64Url.decode(normalized));
      final payload = jsonDecode(jsonStr);
      if (payload is Map) {
        return Map<String, dynamic>.from(payload);
      }
    } catch (_) {
      // Non-JWT or malformed payload: treat as opaque token.
    }
    return null;
  }

  /// Decodes the `exp` claim from a JWT without verifying the signature.
  /// Returns `null` if [token] is not a standard 3-part JWT or lacks `exp`.
  static DateTime? decodeJwtExpiry(String? token) {
    final payload = decodeJwtPayload(token);
    if (payload != null && payload['exp'] is num) {
      final expSeconds = (payload['exp'] as num).toInt();
      return DateTime.fromMillisecondsSinceEpoch(expSeconds * 1000, isUtc: true);
    }
    return null;
  }

  /// Returns true if the cached access token is a JWT whose expiry is within
  /// [buffer] (or already past).
  Future<bool> isAccessTokenExpiringSoon({
    Duration buffer = const Duration(minutes: 2),
  }) async {
    await _ensureLoaded();
    if (_isDev == true) return false;
    final exp = decodeJwtExpiry(_access);
    if (exp == null) return false;
    return DateTime.now().toUtc().add(buffer).isAfter(exp);
  }

  /// Returns true if the cached access token is a JWT that has already expired.
  Future<bool> isAccessTokenExpired() =>
      isAccessTokenExpiringSoon(buffer: Duration.zero);

  Future<void> save({required String access, String? refresh}) async {
    _generation++;
    _access = access;
    if (refresh != null) _refresh = refresh;
    _isDev = false;
    _loaded = true;
    await Future.wait([
      _s.write(key: _kAccess, value: access),
      if (refresh != null) _s.write(key: _kRefresh, value: refresh),
      _s.delete(key: _kDevSession),
    ]);
  }

  Future<void> saveDevSession() async {
    _generation++;
    _access = 'dev_secret_bypass_token';
    _refresh = null;
    _isDev = true;
    _loaded = true;
    await Future.wait([
      _s.write(key: _kAccess, value: 'dev_secret_bypass_token'),
      _s.delete(key: _kRefresh),
      _s.write(key: _kDevSession, value: 'true'),
    ]);
  }

  Future<void> clear() async {
    _generation++;
    _access = null;
    _refresh = null;
    _isDev = false;
    _loaded = true;
    await Future.wait([
      _s.delete(key: _kAccess),
      _s.delete(key: _kRefresh),
      _s.delete(key: _kDevSession),
    ]);
  }
}
