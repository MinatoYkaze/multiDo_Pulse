import 'package:flutter/foundation.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/models/models.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/api_endpoints.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/network/token_storage.dart';
import '../../../core/storage/offline_cache.dart';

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
  /// On mobile: opens the native login endpoint in a Custom Tab via
  /// FlutterWebAuth2, receives `multido://auth/callback?code=...`, and exchanges
  /// the one-time code for JWT access + refresh tokens.
  Future<UserPost?> signInWithGoogle() async {
    if (kIsWeb) {
      final origin = Uri.base.origin;
      final uri = Uri.parse('${Api.baseUrl}${Api.googleLogin}').replace(queryParameters: {
        'redirect_url': origin,
      });
      await launchUrl(uri, mode: LaunchMode.platformDefault, webOnlyWindowName: '_self');
      return null;
    }

    return _signInWithGoogleNative();
  }

  /// Native OAuth via backend `/auth/google/native/login` -> `multido://auth/callback?code=...`
  /// -> `POST /auth/google/native/exchange`.
  Future<UserPost?> _signInWithGoogleNative() async {
    const url = '${Api.baseUrl}${Api.googleNativeLogin}';
    debugPrint('[OAuth] Launching native Google login: ${Api.googleNativeLogin}');

    final String result;
    try {
      result = await FlutterWebAuth2.authenticate(
        url: url,
        callbackUrlScheme: Api.nativeCallbackScheme,
      );
    } catch (e) {
      debugPrint('[OAuth] FlutterWebAuth2 failed: $e');
      if (e.toString().toLowerCase().contains('cancel')) {
        throw const ApiException('Sign-in was cancelled.');
      }
      throw ApiException('Google authentication error: $e');
    }

    return completeNativeOAuthFromUri(result);
  }

  /// Parses the native OAuth redirect URI, exchanges the one-time `code` for
  /// JWT tokens, stores them securely, and loads `/auth/me`.
  @visibleForTesting
  Future<UserPost> completeNativeOAuthFromUri(String callbackUri) async {
    final uri = Uri.parse(callbackUri);
    final params = <String, String>{...uri.queryParameters};
    if (uri.fragment.isNotEmpty) {
      try {
        params.addAll(Uri.splitQueryString(uri.fragment));
      } catch (_) {}
    }

    debugPrint(
      '[OAuth] Received callback (scheme=${uri.scheme}, host=${uri.host}, path=${uri.path}, keys=${params.keys.toList()})',
    );

    final error = params['error']?.trim();
    if (error != null && error.isNotEmpty) {
      debugPrint('[OAuth] Callback reported error: $error');
      switch (error) {
        case 'google_auth_failed':
          throw const ApiException(
              'Google authentication failed on the server. Please try again.');
        case 'invalid_google_user':
          throw const ApiException(
              'Google account profile could not be verified.');
        case 'access_denied':
          throw const ApiException('Google sign-in access was denied.');
        default:
          throw ApiException('Google sign-in failed: $error');
      }
    }

    final code = params['code']?.trim();
    if (code == null || code.isEmpty) {
      debugPrint('[OAuth] Callback missing authorization code');
      throw const ApiException(
          'Sign-in failed: no authorization code returned by server.');
    }

    final Map<String, dynamic> data;
    try {
      data = await _api.post<Map<String, dynamic>>(
        Api.googleNativeExchange,
        body: {'code': code},
        parse: (d) => Map<String, dynamic>.from(d as Map),
      );
    } on ApiException catch (e) {
      debugPrint('[OAuth] Token exchange failed (status=${e.statusCode}): ${e.message}');
      if (e.statusCode == 404) {
        throw const ApiException(
            'Sign-in failed: native exchange endpoint not found on server (404).');
      }
      rethrow;
    } catch (e) {
      debugPrint('[OAuth] Token exchange error: $e');
      throw ApiException('Token exchange failed: $e');
    }

    final access = (data['access_token'] ?? data['token']) as String?;
    final refresh = data['refresh_token'] as String?;

    if (access == null || access.isEmpty) {
      debugPrint('[OAuth] Exchange response missing access_token');
      throw const ApiException(
          'Sign-in failed: no access token returned by server.');
    }

    try {
      return await signInWithTokens(access: access, refresh: refresh);
    } catch (e) {
      debugPrint('[OAuth] Failed to persist tokens or load /auth/me: $e');
      rethrow;
    }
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
