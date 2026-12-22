import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:obsidian_todo/core/network/api_endpoints.dart';
import 'package:obsidian_todo/core/network/auth_interceptor.dart';
import 'package:obsidian_todo/core/network/token_storage.dart';

class _InMemorySecureStorage extends FlutterSecureStorage {
  final Map<String, String> _store = <String, String>{};

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      _store[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      _store.remove(key);
    } else {
      _store[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      _store.remove(key);
}

typedef _AdapterHandler = Future<ResponseBody> Function(RequestOptions options);

class _MockAdapter implements HttpClientAdapter {
  _MockAdapter(this._handler);
  final _AdapterHandler _handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      _handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonBody(Object data, int statusCode) => ResponseBody.fromString(
      jsonEncode(data),
      statusCode,
      headers: {
        'content-type': ['application/json'],
      },
    );

void main() {
  group('AuthInterceptor token refresh flow', () {
    test(
        '401 triggers POST /auth/refresh with Bearer refresh_token, preserves refresh_token, and retries original request',
        () async {
      final tokens = TokenStorage(_InMemorySecureStorage());
      await tokens.save(access: 'expired_access', refresh: 'valid_refresh');

      var refreshCalls = 0;
      String? refreshAuthHeader;
      final apiCalls = <String?>[];
      var expiredCount = 0;

      final dio = Dio(BaseOptions(baseUrl: Api.baseUrl));
      dio.httpClientAdapter = _MockAdapter((o) async {
        final auth = o.headers['Authorization'] as String?;
        apiCalls.add(auth);
        if (auth == 'Bearer fresh_access') {
          return _jsonBody({'ok': true}, 200);
        }
        return _jsonBody({'detail': 'Token expired'}, 401);
      });

      final refreshDio = Dio(BaseOptions(baseUrl: Api.baseUrl));
      refreshDio.httpClientAdapter = _MockAdapter((o) async {
        refreshCalls++;
        refreshAuthHeader = o.headers['Authorization'] as String?;
        return _jsonBody({
          'access_token': 'fresh_access',
          'token_type': 'bearer',
          'message': 'Access token refreshed successfully',
        }, 200);
      });

      dio.interceptors.add(AuthInterceptor(
        tokens: tokens,
        dio: dio,
        refreshDio: refreshDio,
        onSessionExpired: () => expiredCount++,
      ));

      final res = await dio.get<Map<String, dynamic>>('/tasks/');

      expect(res.statusCode, 200);
      expect(res.data, {'ok': true});
      expect(refreshCalls, 1);
      expect(refreshAuthHeader, 'Bearer valid_refresh');
      expect(apiCalls, ['Bearer expired_access', 'Bearer fresh_access']);
      expect(await tokens.accessToken, 'fresh_access');
      expect(await tokens.refreshToken, 'valid_refresh');
      expect(expiredCount, 0);
    });

    test('Multiple simultaneous 401s trigger only one refresh and retry all requests',
        () async {
      final tokens = TokenStorage(_InMemorySecureStorage());
      await tokens.save(access: 'expired_access', refresh: 'valid_refresh');

      var refreshCalls = 0;
      var expiredCount = 0;

      final dio = Dio(BaseOptions(baseUrl: Api.baseUrl));
      dio.httpClientAdapter = _MockAdapter((o) async {
        final auth = o.headers['Authorization'] as String?;
        if (auth == 'Bearer fresh_access') {
          return _jsonBody({'path': o.path}, 200);
        }
        return _jsonBody({'detail': 'Unauthorized'}, 401);
      });

      final refreshDio = Dio(BaseOptions(baseUrl: Api.baseUrl));
      refreshDio.httpClientAdapter = _MockAdapter((o) async {
        refreshCalls++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return _jsonBody({
          'access_token': 'fresh_access',
          'token_type': 'bearer',
        }, 200);
      });

      dio.interceptors.add(AuthInterceptor(
        tokens: tokens,
        dio: dio,
        refreshDio: refreshDio,
        onSessionExpired: () => expiredCount++,
      ));

      final results = await Future.wait([
        dio.get<Map<String, dynamic>>('/tasks/'),
        dio.get<Map<String, dynamic>>('/groups/'),
        dio.get<Map<String, dynamic>>('/auth/me'),
      ]);

      expect(results.every((r) => r.statusCode == 200), isTrue);
      expect(refreshCalls, 1);
      expect(expiredCount, 0);
    });

    test('Expired refresh token clears tokens and triggers onSessionExpired',
        () async {
      final tokens = TokenStorage(_InMemorySecureStorage());
      await tokens.save(access: 'expired_access', refresh: 'expired_refresh');

      var expiredCount = 0;
      final dio = Dio(BaseOptions(baseUrl: Api.baseUrl));
      dio.httpClientAdapter =
          _MockAdapter((_) async => _jsonBody({'detail': 'Unauthorized'}, 401));

      final refreshDio = Dio(BaseOptions(baseUrl: Api.baseUrl));
      refreshDio.httpClientAdapter = _MockAdapter(
          (_) async => _jsonBody({'detail': 'Refresh token expired'}, 401));

      dio.interceptors.add(AuthInterceptor(
        tokens: tokens,
        dio: dio,
        refreshDio: refreshDio,
        onSessionExpired: () => expiredCount++,
      ));

      await expectLater(
        dio.get<dynamic>('/tasks/'),
        throwsA(isA<DioException>()),
      );

      expect(expiredCount, 1);
      expect(await tokens.accessToken, isNull);
      expect(await tokens.refreshToken, isNull);
    });

    test('Does not loop infinitely if retried request also returns 401',
        () async {
      final tokens = TokenStorage(_InMemorySecureStorage());
      await tokens.save(access: 'expired_access', refresh: 'valid_refresh');

      var refreshCalls = 0;
      var apiCalls = 0;

      final dio = Dio(BaseOptions(baseUrl: Api.baseUrl));
      dio.httpClientAdapter = _MockAdapter((_) async {
        apiCalls++;
        return _jsonBody({'detail': 'Still 401'}, 401);
      });

      final refreshDio = Dio(BaseOptions(baseUrl: Api.baseUrl));
      refreshDio.httpClientAdapter = _MockAdapter((_) async {
        refreshCalls++;
        return _jsonBody({'access_token': 'fresh_access'}, 200);
      });

      dio.interceptors.add(AuthInterceptor(
        tokens: tokens,
        dio: dio,
        refreshDio: refreshDio,
        onSessionExpired: () {},
      ));

      await expectLater(
        dio.get<dynamic>('/tasks/'),
        throwsA(isA<DioException>()),
      );

      expect(refreshCalls, 1);
      expect(apiCalls, 2);
    });

    test('200 refresh response without access_token fails on mobile and clears session',
        () async {
      final tokens = TokenStorage(_InMemorySecureStorage());
      await tokens.save(access: 'expired_access', refresh: 'valid_refresh');

      var expiredCount = 0;
      final dio = Dio(BaseOptions(baseUrl: Api.baseUrl));
      dio.httpClientAdapter =
          _MockAdapter((_) async => _jsonBody({'detail': 'Unauthorized'}, 401));

      final refreshDio = Dio(BaseOptions(baseUrl: Api.baseUrl));
      refreshDio.httpClientAdapter = _MockAdapter(
          (_) async => _jsonBody({'message': 'missing token'}, 200));

      dio.interceptors.add(AuthInterceptor(
        tokens: tokens,
        dio: dio,
        refreshDio: refreshDio,
        onSessionExpired: () => expiredCount++,
      ));

      await expectLater(
        dio.get<dynamic>('/tasks/'),
        throwsA(isA<DioException>()),
      );

      expect(expiredCount, 1);
      expect(await tokens.accessToken, isNull);
    });
  });
}
