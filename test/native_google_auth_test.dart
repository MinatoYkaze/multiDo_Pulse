import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:obsidian_todo/core/models/models.dart';
import 'package:obsidian_todo/core/network/api_client.dart';
import 'package:obsidian_todo/core/network/api_endpoints.dart';
import 'package:obsidian_todo/core/network/api_exception.dart';
import 'package:obsidian_todo/core/network/auth_interceptor.dart';
import 'package:obsidian_todo/core/network/token_storage.dart';
import 'package:obsidian_todo/core/storage/offline_cache.dart';
import 'package:obsidian_todo/features/auth/data/auth_repository.dart';

class _InMemoryTokenStorage extends TokenStorage {
  String? _memAccess;
  String? _memRefresh;
  bool _memDev = false;

  @override
  Future<String?> get accessToken async => _memAccess;

  @override
  Future<String?> get refreshToken async => _memRefresh;

  @override
  Future<bool> get isDevSession async => _memDev;

  @override
  Future<bool> get hasSession async => _memAccess != null;

  @override
  Future<void> save({required String access, String? refresh}) async {
    _memAccess = access;
    if (refresh != null) _memRefresh = refresh;
    _memDev = false;
  }

  @override
  Future<void> saveDevSession() async {
    _memAccess = 'dev_secret_bypass_token';
    _memRefresh = null;
    _memDev = true;
  }

  @override
  Future<void> clear() async {
    _memAccess = null;
    _memRefresh = null;
    _memDev = false;
  }
}

class _FakeOfflineCache implements OfflineCache {
  UserPost? _user;

  @override
  UserPost? getUser() => _user;

  @override
  Future<void> saveUser(UserPost user) async {
    _user = user;
  }

  @override
  Future<void> clearUser() async {
    _user = null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockAuthAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = [];
  bool rejectExchangeCode = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final headers = {
      'content-type': ['application/json'],
    };

    if (options.path == Api.googleNativeExchange) {
      if (rejectExchangeCode) {
        return ResponseBody.fromString(
          jsonEncode({'detail': 'Invalid or expired login code'}),
          401,
          headers: headers,
        );
      }
      return ResponseBody.fromString(
        jsonEncode({
          'access_token': 'jwt_access_123',
          'refresh_token': 'jwt_refresh_456',
          'token_type': 'bearer',
        }),
        200,
        headers: headers,
      );
    }

    if (options.path == Api.me) {
      return ResponseBody.fromString(
        jsonEncode({
          'id': 42,
          'email': 'pulse@example.com',
          'name': 'Pulse User',
        }),
        200,
        headers: headers,
      );
    }

    if (options.path == Api.logout) {
      return ResponseBody.fromString(
        jsonEncode({'message': 'Logged out successfully'}),
        200,
        headers: headers,
      );
    }

    return ResponseBody.fromString('{}', 404, headers: headers);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('Native Google OAuth', () {
    test('extractNativeAuthCallback parses standard and space-prefixed queries', () {
      final standard = AuthRepository.extractNativeAuthCallback(
        Uri.parse('multido://auth/callback?code=one_time_abc'),
      );
      expect(standard, isNotNull);
      expect(standard!.code, 'one_time_abc');
      expect(standard.error, isNull);

      final spacePrefixed = AuthRepository.extractNativeAuthCallback(
        Uri.parse('multido://auth/callback?%20code=one_time_xyz'),
      );
      expect(spacePrefixed, isNotNull);
      expect(spacePrefixed!.code, 'one_time_xyz');
      expect(spacePrefixed.error, isNull);

      final errorUri = AuthRepository.extractNativeAuthCallback(
        Uri.parse('multido://auth/callback?%20error=google_auth_failed'),
      );
      expect(errorUri, isNotNull);
      expect(errorUri!.code, isNull);
      expect(errorUri.error, 'google_auth_failed');

      final unrelated = AuthRepository.extractNativeAuthCallback(
        Uri.parse('multido://groups/invitations/token123'),
      );
      expect(unrelated, isNull);
    });

    test('exchangeNativeCode exchanges code, stores tokens, fetches /auth/me, and logout clears tokens', () async {
      final tokens = _InMemoryTokenStorage();
      final cache = _FakeOfflineCache();
      final adapter = _MockAuthAdapter();
      var sessionExpiredCount = 0;

      final dio = Dio(BaseOptions(
        baseUrl: Api.baseUrl,
        contentType: Headers.jsonContentType,
      ));
      dio.httpClientAdapter = adapter;
      dio.interceptors.add(AuthInterceptor(
        tokens: tokens,
        dio: dio,
        onSessionExpired: () => sessionExpiredCount++,
      ));

      final repo = AuthRepository(ApiClient(dio), tokens, cache);
      final user = await repo.exchangeNativeCode('one_time_code_1');

      expect(user.email, 'pulse@example.com');
      expect(await tokens.accessToken, 'jwt_access_123');
      expect(await tokens.refreshToken, 'jwt_refresh_456');
      expect(sessionExpiredCount, 0);

      final exchangeReq = adapter.requests
          .firstWhere((r) => r.path == Api.googleNativeExchange);
      expect(exchangeReq.method, 'POST');
      expect(exchangeReq.data, {'code': 'one_time_code_1'});
      expect(exchangeReq.headers['Authorization'], isNull);

      final meReq = adapter.requests.firstWhere((r) => r.path == Api.me);
      expect(meReq.headers['Authorization'], 'Bearer jwt_access_123');

      await repo.logout();
      expect(await tokens.accessToken, isNull);
      expect(await tokens.refreshToken, isNull);
      expect(cache.getUser(), isNull);
    });

    test('exchangeNativeCode rejects invalid or reused code with 401 ApiException', () async {
      final tokens = _InMemoryTokenStorage();
      final cache = _FakeOfflineCache();
      final adapter = _MockAuthAdapter()..rejectExchangeCode = true;
      var sessionExpiredCount = 0;

      final dio = Dio(BaseOptions(
        baseUrl: Api.baseUrl,
        contentType: Headers.jsonContentType,
      ));
      dio.httpClientAdapter = adapter;
      dio.interceptors.add(AuthInterceptor(
        tokens: tokens,
        dio: dio,
        onSessionExpired: () => sessionExpiredCount++,
      ));

      final repo = AuthRepository(ApiClient(dio), tokens, cache);

      await expectLater(
        () => repo.exchangeNativeCode('reused_code'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 401)
              .having((e) => e.message, 'message', 'Invalid or expired login code'),
        ),
      );
      expect(await tokens.accessToken, isNull);
      expect(sessionExpiredCount, 0);
    });
  });
}
