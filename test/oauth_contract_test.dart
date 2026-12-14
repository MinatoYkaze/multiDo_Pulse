import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:obsidian_todo/core/models/models.dart';
import 'package:obsidian_todo/core/network/api_client.dart';
import 'package:obsidian_todo/core/network/api_endpoints.dart';
import 'package:obsidian_todo/core/network/api_exception.dart';
import 'package:obsidian_todo/core/network/token_storage.dart';
import 'package:obsidian_todo/core/storage/offline_cache.dart';
import 'package:obsidian_todo/features/auth/data/auth_repository.dart';

class _InMemoryTokenStorage extends TokenStorage {
  String? _acc;
  String? _ref;
  bool _dev = false;

  @override
  Future<String?> get accessToken async => _acc;

  @override
  Future<String?> get refreshToken async => _ref;

  @override
  Future<bool> get isDevSession async => _dev;

  @override
  Future<bool> get hasSession async => _acc != null;

  @override
  Future<void> save({required String access, String? refresh}) async {
    _acc = access;
    if (refresh != null) _ref = refresh;
    _dev = false;
  }

  @override
  Future<void> saveDevSession() async {
    _acc = 'dev_secret_bypass_token';
    _ref = null;
    _dev = true;
  }

  @override
  Future<void> clear() async {
    _acc = null;
    _ref = null;
    _dev = false;
  }
}

class _InMemoryOfflineCache implements OfflineCache {
  UserPost? _user;

  @override
  UserPost? getUser() => _user;

  @override
  Future<void> saveUser(UserPost user) async => _user = user;

  @override
  Future<void> clearUser() async => _user = null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeApiClient extends ApiClient {
  _FakeApiClient(this._handler) : super(Dio());
  final Future<dynamic> Function(String method, String path, Object? body) _handler;
  final List<({String method, String path, Object? body})> calls = [];

  @override
  Future<T> get<T>(
    String path, {
    Map<String, dynamic>? query,
    Duration? timeout,
    Duration? receiveTimeout,
    Duration? sendTimeout,
    Options? options,
    required T Function(dynamic) parse,
  }) async {
    calls.add((method: 'GET', path: path, body: query));
    return parse(await _handler('GET', path, query));
  }

  @override
  Future<T> post<T>(
    String path, {
    Object? body,
    Map<String, dynamic>? query,
    Duration? timeout,
    Duration? receiveTimeout,
    Duration? sendTimeout,
    Options? options,
    required T Function(dynamic) parse,
  }) async {
    calls.add((method: 'POST', path: path, body: body));
    return parse(await _handler('POST', path, body));
  }
}

void main() {
  group('Native OAuth & Auth Contract', () {
    test('Native OAuth endpoints and callback scheme match backend contract', () {
      expect(Api.googleNativeLogin, '/auth/google/native/login');
      expect(Api.googleNativeExchange, '/auth/google.native/exhange');
      expect(Api.nativeCallbackScheme, 'multido');

      // Web OAuth endpoints are preserved separately
      expect(Api.googleLogin, '/auth/google/login');
      expect(Api.googleCallback, '/auth/google/callback');
    });

    test('UserPost.fromJson parses username from /auth/me', () {
      final user = UserPost.fromJson({
        'id': 42,
        'email': 'alice@example.com',
        'username': 'Alice',
      });
      expect(user.id, '42');
      expect(user.email, 'alice@example.com');
      expect(user.name, 'Alice');
      expect(user.displayName, 'Alice');
    });

    test('completeNativeOAuthFromUri exchanges code, persists tokens, and fetches /auth/me', () async {
      final tokens = _InMemoryTokenStorage();
      final cache = _InMemoryOfflineCache();
      final api = _FakeApiClient((method, path, body) async {
        if (method == 'POST' && path == Api.googleNativeExchange) {
          expect(body, {'code': 'one_time_code_123'});
          return {
            'access_token': 'jwt_access_abc',
            'refresh_token': 'jwt_refresh_xyz',
            'token_type': 'bearer',
          };
        }
        if (method == 'GET' && path == Api.me) {
          return {
            'id': 7,
            'email': 'native@example.com',
            'username': 'Native User',
          };
        }
        throw StateError('Unexpected call: $method $path');
      });

      final repo = AuthRepository(api, tokens, cache);
      final user = await repo.completeNativeOAuthFromUri(
        'multido://auth/callback?code=one_time_code_123',
      );

      expect(user.id, '7');
      expect(user.email, 'native@example.com');
      expect(user.displayName, 'Native User');
      expect(await tokens.accessToken, 'jwt_access_abc');
      expect(await tokens.refreshToken, 'jwt_refresh_xyz');
      expect(cache.getUser()?.email, 'native@example.com');
      expect(api.calls.map((c) => '${c.method} ${c.path}').toList(), [
        'POST ${Api.googleNativeExchange}',
        'GET /auth/me',
      ]);
    });

    test('completeNativeOAuthFromUri throws on missing code or error callback', () async {
      final tokens = _InMemoryTokenStorage();
      final cache = _InMemoryOfflineCache();
      final api = _FakeApiClient((_, __, ___) async => {});
      final repo = AuthRepository(api, tokens, cache);

      await expectLater(
        repo.completeNativeOAuthFromUri('multido://auth/callback'),
        throwsA(isA<ApiException>().having(
          (e) => e.message,
          'message',
          contains('no authorization code'),
        )),
      );

      await expectLater(
        repo.completeNativeOAuthFromUri('multido://auth/callback?error=google_auth_failed'),
        throwsA(isA<ApiException>().having(
          (e) => e.message,
          'message',
          contains('Google authentication failed on the server'),
        )),
      );
      await expectLater(
        repo.completeNativeOAuthFromUri('multido://auth/callback?error=invalid_google_user'),
        throwsA(isA<ApiException>().having(
          (e) => e.message,
          'message',
          contains('profile could not be verified'),
        )),
      );
      expect(api.calls, isEmpty);
    });

    test('completeNativeOAuthFromUri does not persist tokens when exchange fails', () async {
      final tokens = _InMemoryTokenStorage();
      final cache = _InMemoryOfflineCache();
      final api = _FakeApiClient((_, __, ___) async {
        throw const ApiException('Invalid or expired login code', statusCode: 401);
      });
      final repo = AuthRepository(api, tokens, cache);

      await expectLater(
        repo.completeNativeOAuthFromUri('multido://auth/callback?code=expired_code'),
        throwsA(isA<ApiException>()),
      );
      expect(await tokens.hasSession, false);
      expect(cache.getUser(), isNull);
    });

    test('restore() clears session on 401 and restores user when valid', () async {
      final tokens = _InMemoryTokenStorage();
      final cache = _InMemoryOfflineCache();
      await tokens.save(access: 'expired_jwt', refresh: 'expired_ref');

      final api401 = _FakeApiClient((_, __, ___) async {
        throw const ApiException('Unauthorized', statusCode: 401);
      });
      final repo401 = AuthRepository(api401, tokens, cache);
      expect(await repo401.restore(), isNull);
      expect(await tokens.hasSession, false);

      await tokens.save(access: 'valid_jwt', refresh: 'valid_ref');
      final apiOk = _FakeApiClient((_, path, __) async {
        expect(path, Api.me);
        return {'id': 1, 'email': 'u@example.com', 'username': 'User One'};
      });
      final repoOk = AuthRepository(apiOk, tokens, cache);
      final restored = await repoOk.restore();
      expect(restored?.email, 'u@example.com');
      expect(restored?.displayName, 'User One');
    });
  });
}
