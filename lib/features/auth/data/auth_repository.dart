import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/models/models.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/api_endpoints.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/network/token_storage.dart';
import '../../../core/storage/offline_cache.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
class AuthRepository {
  AuthRepository(this._api, this._tokens, this._cache);
  final ApiClient _api;
  final TokenStorage _tokens;
  final OfflineCache _cache;

  /// GET /auth/me
  Future<UserPost> fetchMe() async {
    final user = await _api.get(Api.me, parse: (d) => ApiClient.obj(d, UserPost.fromJson));
    await _cache.saveUser(user);
    return user;
  }

  /// Default mock profile returned when accessing via developer secret key.
  static const devUser = UserPost(
    id: 'dev_user_001',
    email: 'developer@multido.local',
    name: 'Developer Mode',
    picture: null,
  );

  /// Called on cold start. Returns null when there is no valid session.
  Future<UserPost?> restore() async {
    if (await _tokens.isDevSession) {
      return devUser;
    }
    // On web, cookies are stored in the browser directly; on mobile, tokens are in secure storage.
    if (!kIsWeb && !await _tokens.hasSession) return null;

    // Check offline cache first: return immediately so app opens with ZERO spinner!
    final cachedUser = _cache.getUser();
    if (cachedUser != null) {
      // In the background, refresh profile if online without blocking app launch
      fetchMe().then((fresh) => _cache.saveUser(fresh)).catchError((_) {});
      return cachedUser;
    }

    try {
      final user = await fetchMe();
      await _cache.saveUser(user);
      return user;
    } on ApiException catch (e) {
      if (e.isUnauthorized) {
        await _tokens.clear();
        await _cache.clearUser();
        return null;
      }
      final token = await _tokens.accessToken;
      if (token != null) {
        // We have a stored session token but were offline during initial launch
        const fallback = UserPost(id: 'offline_user', email: 'offline@multido.local', name: 'Offline User');
        await _cache.saveUser(fallback);
        return fallback;
      }
      return null;
    }
  }

  /// Authenticate instantly using the developer secret key.
  Future<UserPost> signInWithSecretKey(String key) async {
    if (key.trim() != Api.devSecretKey) {
      throw const ApiException('Invalid developer secret key.');
    }
    await _tokens.saveDevSession();
    await _cache.saveUser(devUser);
    return devUser;
  }

  /// Full Google OAuth sign-in.
  /// On web: redirects current window to Google OAuth endpoint.
  /// On mobile: opens the Render backend /auth/google/native/login in the
  /// external browser; completion arrives via `multido://auth/callback?code=...`.
 
Future<UserPost?> signInWithGoogle() async {
  // Web OAuth — keep your existing flow.
  if (kIsWeb) {
    final origin = Uri.base.origin;

    final uri = Uri.parse(
      '${Api.baseUrl}${Api.googleLogin}',
    ).replace(
      queryParameters: {
        'redirect_url': origin,
      },
    );

    await launchUrl(
      uri,
      mode: LaunchMode.platformDefault,
      webOnlyWindowName: '_self',
    );

    return null;
  }

  // Native OAuth — capture the deep-link callback via CallbackActivity.
  final loginUrl = Uri.parse(
    '${Api.baseUrl}${Api.googleNativeLogin}',
  );
  debugPrint('[OAuth] launch started: url=$loginUrl callbackUrlScheme=${Api.nativeCallbackScheme}');

  late final String callback;
  try {
    debugPrint('[OAuth] opening browser / Auth Tab via flutter_web_auth_2');
    callback = await FlutterWebAuth2.authenticate(
      url: loginUrl.toString(),
      callbackUrlScheme: Api.nativeCallbackScheme,
      options: const FlutterWebAuth2Options(
    preferAuthTabs: false,
  ),
    );
    debugPrint('[OAuth] callback received');
  } on PlatformException catch (e) {
    final upper = e.code.toUpperCase();
    final isUserCancelled = upper == 'CANCELED' || upper == 'CANCELLED';
    debugPrint(
      '[OAuth] PlatformException: code=${e.code} message=${e.message} userCancelled=$isUserCancelled',
    );
    if (isUserCancelled) {
      throw const ApiException('Sign-in was cancelled.');
    }
    throw ApiException(
      'Google sign-in failed (${e.code}): ${e.message ?? 'Unknown platform error'}',
    );
  }

  final callbackUri = Uri.parse(callback);
  debugPrint(
    '[OAuth] callback URI received: scheme=${callbackUri.scheme} host=${callbackUri.host} path=${callbackUri.path} queryKeys=${callbackUri.queryParameters.keys.toList()}',
  );

  final extracted = extractNativeAuthCallback(callbackUri);
  final error = extracted?.error ?? callbackUri.queryParameters['error']?.trim();
  final code = extracted?.code ?? callbackUri.queryParameters['code']?.trim();

  debugPrint(
    '[OAuth] callback parsed: codePresent=${code != null && code.isNotEmpty} errorPresent=${error != null && error.isNotEmpty}',
  );

  if (error != null && error.isNotEmpty) {
    throw ApiException('Google sign-in failed: $error');
  }

  if (code == null || code.isEmpty) {
    throw const ApiException('No authorization code received.');
  }

  // Exchange the one-time code for JWT tokens.
  debugPrint('[OAuth] exchange request started: endpoint=${Api.googleNativeExchange}');
  final Map<String, dynamic> response;
  try {
    response = await _api.post<Map<String, dynamic>>(
      Api.googleNativeExchange,
      body: {'code': code},
      parse: (data) => Map<String, dynamic>.from(data as Map),
    );
  } on ApiException catch (e) {
    debugPrint('[OAuth] exchange failed: status=${e.statusCode} message=${e.message}');
    rethrow;
  }

  final accessToken = (response['access_token'] ?? response['token']) as String?;
  final refreshToken = response['refresh_token'] as String?;
  debugPrint(
    '[OAuth] exchange response received: status=200 accessTokenPresent=${accessToken != null && accessToken.isNotEmpty} refreshTokenPresent=${refreshToken != null && refreshToken.isNotEmpty}',
  );

  if (accessToken == null || accessToken.isEmpty || refreshToken == null || refreshToken.isEmpty) {
    throw const ApiException('Invalid token response.');
  }

  return signInWithTokens(
    access: accessToken,
    refresh: refreshToken,
  );
}


  /// Parses a deep link URI if it matches `multido://auth/callback`.
  /// Normalizes query parameter keys to tolerate leading whitespace in
  /// `? code=...` or `? error=...` redirects.
  static ({String? code, String? error})? extractNativeAuthCallback(Uri uri) {
    if (uri.scheme != Api.nativeCallbackScheme ||
        uri.host != Api.nativeCallbackHost ||
        uri.path != Api.nativeCallbackPath) {
      return null;
    }
    final params = <String, String>{};
    for (final entry in uri.queryParameters.entries) {
      final key = entry.key.trim();
      if (key.isNotEmpty) {
        params[key] = entry.value.trim();
      }
    }
    final code = params['code'];
    final error = params['error'];
    return (
      code: (code == null || code.isEmpty) ? null : code,
      error: (error == null || error.isEmpty) ? null : error,
    );
  }

  /// Exchanges a short-lived single-use native login code for JWT tokens,
  /// stores them securely, and loads the user profile.
  Future<UserPost> exchangeNativeCode(String code) async {
    final data = await _api.post<Map<String, dynamic>>(
      Api.googleNativeExchange,
      body: {'code': code},
      parse: (d) => Map<String, dynamic>.from(d as Map),
    );
    final access = (data['access_token'] ?? data['token']) as String?;
    final refresh = data['refresh_token'] as String?;
    if (access == null || access.isEmpty) {
      throw const ApiException('Sign-in failed: no access token returned by server.');
    }
    return signInWithTokens(access: access, refresh: refresh);
  }

  /// Persist tokens, then load the profile (also used by the debug sheet).
  Future<UserPost> signInWithTokens(
      {required String access, String? refresh}) async {
    await _tokens.save(access: access, refresh: refresh);
    try {
      final user = await fetchMe();
      await _cache.saveUser(user);
      return user;
    } catch (e) {
      await _tokens.clear();
      await _cache.clearUser();
      rethrow;
    }
  }

  /// POST /auth/Logout (capital L). Local tokens are always cleared, even if
  /// the server call fails, so the user can never get stuck signed-in.
  Future<void> logout() async {
    try {
      if (!await _tokens.isDevSession) {
        await _api.post<void>(Api.logout, parse: (_) {});
      }
    } catch (_) {
      // ignore: session is being discarded locally regardless
    } finally {
      await _tokens.clear();
      await _cache.clearUser();
    }
  }
}
