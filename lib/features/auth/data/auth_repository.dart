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
    final user =
        await _api.get(Api.me, parse: (d) => ApiClient.obj(d, UserPost.fromJson));
    await _cache.ensureOwner(_ownerKeyFor(user));
    await _cache.saveUser(user);
    return user;
  }

  static String _ownerKeyFor(UserPost u) =>
      (u.id != null && u.id!.isNotEmpty) ? 'id:${u.id}' : 'email:${u.email}';

  /// Default mock profile returned when accessing via developer secret key.
  static const devUser = UserPost(
    id: 'dev_user_001',
    email: 'developer@multido.local',
    name: 'Developer Mode',
    picture: null,
  );

  /// Called on cold start. Returns null when there is no valid session.
  ///
  /// [onProfileRefreshed] is invoked when a background `/auth/me` refresh
  /// succeeds after returning the cached user immediately.
  Future<UserPost?> restore({
    void Function(UserPost fresh)? onProfileRefreshed,
  }) async {
    if (await _tokens.isDevSession) {
      await _cache.ensureOwner(_ownerKeyFor(devUser));
      return devUser;
    }

    // On Web, check if OAuth redirected back with tokens in the URL.
    if (kIsWeb) {
      final qp = Uri.base.queryParameters;
      final webAccess = qp['access_token'] ?? qp['token'];
      final webRefresh = qp['refresh_token'];
      if (webAccess != null && webAccess.isNotEmpty) {
        try {
          return await signInWithTokens(access: webAccess, refresh: webRefresh);
        } catch (_) {}
      }
    }

    // On mobile, tokens are stored in FlutterSecureStorage.
    if (!kIsWeb && !await _tokens.hasSession) return null;

    final cachedUser = _cache.getUser();
    if (cachedUser != null) {
      // Return cached profile immediately for 0-spinner launch, then validate
      // in the background. AuthInterceptor handles refresh/session expiry on 401.
      fetchMe().then((fresh) {
        onProfileRefreshed?.call(fresh);
      }).catchError((_) {});
      return cachedUser;
    }

    try {
      return await fetchMe();
    } on ApiException catch (e) {
      if (e.isUnauthorized && !await _tokens.hasSession) {
        await _cache.clearUser();
        return null;
      }
      final token = await _tokens.accessToken;
      if (token != null && token.isNotEmpty) {
        // Offline or Render waking up during first launch with a valid token:
        // recover user id/name from JWT claims when available so group/role
        // checks still work instead of collapsing to 'offline_user'.
        final claims = TokenStorage.decodeJwtPayload(token);
        final jwtId = claims?['id']?.toString();
        final jwtName = claims?['sub']?.toString();
        final fallback = UserPost(
          id: jwtId ?? 'offline_user',
          email: 'offline@multido.local',
          name: (jwtName != null && jwtName.isNotEmpty) ? jwtName : 'Offline User',
        );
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
    await _cache.ensureOwner(_ownerKeyFor(devUser));
    await _tokens.saveDevSession();
    await _cache.saveUser(devUser);
    return devUser;
  }

  /// Full Google OAuth sign-in.
  Future<UserPost?> signInWithGoogle() async {
    if (kIsWeb) {
      final origin = Uri.base.origin;
      final uri =
          Uri.parse('${Api.baseUrl}${Api.googleLogin}').replace(queryParameters: {
        'redirect_url': origin,
      });
      await launchUrl(uri,
          mode: LaunchMode.platformDefault, webOnlyWindowName: '_self');
      return null;
    }

    return _signInWithGoogleNative();
  }

  /// Browser-based OAuth via Render backend using Custom Tabs / FlutterWebAuth2.
  Future<UserPost?> _signInWithGoogleBrowser() async {
    final url =
        Uri.parse('${Api.baseUrl}${Api.googleLogin}').replace(queryParameters: {
      'redirect_url': '${Api.callbackScheme}://auth',
    });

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
      return await fetchMe();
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
      await _cache.clearAll();
    }
  }
}
