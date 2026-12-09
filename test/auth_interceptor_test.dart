import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:obsidian_todo/core/network/api_endpoints.dart';
import 'package:obsidian_todo/core/network/auth_interceptor.dart';
import 'package:obsidian_todo/core/network/token_storage.dart';

class _InMemorySecureStorage extends FlutterSecureStorage {
  final Map<String, String> _store = {};

  @override
  Future<String?> read({
    required String key,
    IOSOptions? iOptions,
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
    IOSOptions? iOptions,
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
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _store.remove(key);
  }
}

typedef _HandlerFn = Future<ResponseBody> Function(RequestOptions options);

class _MockAdapter implements HttpClientAdapter {
  _MockAdapter(this.handler);
  final _HandlerFn handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonBody(Object data, int status) => ResponseBody.fromBytes(
      Uint8List.fromList(utf8.encode(jsonEncode(data))),
      status,
      headers: {
        'content-type': ['application/json']
      },
    );

String _makeJwt({required Duration offsetFromNow}) {
  final exp = DateTime.now().toUtc().add(offsetFromNow).millisecondsSinceEpoch ~/ 1000;
  final header = base64Url.encode(utf8.encode('{"alg":"HS256","typ":"JWT"}')).replaceAll('=', '');
  final payload = base64Url
      .encode(utf8.encode(jsonEncode({'sub': 'alice', 'id': 1, 'type': 'access', 'exp': exp})))
      .replaceAll('=', '');
  return '$header.$payload.sig';
}

void main() {
  group('TokenStorage & AuthInterceptor', () {
    test('coalesces concurrent 401s into a single /auth/refresh and replays all requests', () async {
      final storage = TokenStorage(_InMemorySecureStorage());
      await storage.save(access: 'expired-tok', refresh: 'rt-1');

      int refreshCalls = 0;
      int expiredEvents = 0;

      final mainDio = Dio(BaseOptions(baseUrl: 'https://example.test'));
      final refreshDio = Dio(BaseOptions(baseUrl: 'https://example.test'));

      mainDio.httpClientAdapter = _MockAdapter((opts) async {
        final auth = opts.headers['Authorization'];
        if (auth == 'Bearer fresh-tok') {
          return _jsonBody({'ok': true, 'path': opts.path}, 200);
        }
        return _jsonBody({'detail': 'Expired'}, 401);
      });

      refreshDio.httpClientAdapter = _MockAdapter((opts) async {
        refreshCalls++;
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return _jsonBody({
          'access_token': 'fresh-tok',
          'refresh_token': 'rt-2',
        }, 200);
      });

      mainDio.interceptors.add(AuthInterceptor(
        tokens: storage,
        dio: mainDio,
        refreshDio: refreshDio,
        onSessionExpired: () => expiredEvents++,
      ));

      final responses = await Future.wait([
        for (var i = 0; i < 5; i++) mainDio.get<dynamic>('/tasks/$i'),
      ]);

      expect(refreshCalls, 1);
      expect(expiredEvents, 0);
      for (final r in responses) {
        expect(r.statusCode, 200);
      }
      expect(await storage.accessToken, 'fresh-tok');
      expect(await storage.refreshToken, 'rt-2');
    });

    test('does not deadlock when a retried request fails with 500', () async {
      final storage = TokenStorage(_InMemorySecureStorage());
      await storage.save(access: 'old-tok', refresh: 'rt-1');

      final mainDio = Dio(BaseOptions(baseUrl: 'https://example.test'));
      final refreshDio = Dio(BaseOptions(baseUrl: 'https://example.test'));

      mainDio.httpClientAdapter = _MockAdapter((opts) async {
        if (opts.headers['Authorization'] == 'Bearer old-tok') {
          return _jsonBody({'detail': 'Expired'}, 401);
        }
        // Retried request fails with 500 — previously deadlocked QueuedInterceptor!
        return _jsonBody({'detail': 'Server error'}, 500);
      });

      refreshDio.httpClientAdapter = _MockAdapter((opts) async {
        return _jsonBody({'access_token': 'new-tok', 'refresh_token': 'rt-2'}, 200);
      });

      mainDio.interceptors.add(AuthInterceptor(
        tokens: storage,
        dio: mainDio,
        refreshDio: refreshDio,
        onSessionExpired: () {},
      ));

      await expectLater(
        mainDio.get<dynamic>('/tasks/').timeout(const Duration(seconds: 2)),
        throwsA(isA<DioException>().having((e) => e.response?.statusCode, 'status', 500)),
      );

      // Follow-up failing call must also complete immediately without stalling.
      await expectLater(
        mainDio.get<dynamic>('/groups/').timeout(const Duration(seconds: 2)),
        throwsA(isA<DioException>().having((e) => e.response?.statusCode, 'status', 500)),
      );
    });

    test('preserves valid tokens on transient refresh timeout/503 failure', () async {
      final storage = TokenStorage(_InMemorySecureStorage());
      await storage.save(access: 'old-tok', refresh: 'rt-valid');
      int expiredEvents = 0;

      final mainDio = Dio(BaseOptions(baseUrl: 'https://example.test'));
      final refreshDio = Dio(BaseOptions(baseUrl: 'https://example.test'));

      mainDio.httpClientAdapter = _MockAdapter((opts) async {
        return _jsonBody({'detail': 'Unauthorized'}, 401);
      });

      refreshDio.httpClientAdapter = _MockAdapter((opts) async {
        throw DioException(
          requestOptions: opts,
          type: DioExceptionType.connectionTimeout,
          message: 'Cold start timeout',
        );
      });

      mainDio.interceptors.add(AuthInterceptor(
        tokens: storage,
        dio: mainDio,
        refreshDio: refreshDio,
        onSessionExpired: () => expiredEvents++,
      ));

      await expectLater(mainDio.get<dynamic>('/tasks/'), throwsA(isA<DioException>()));

      expect(expiredEvents, 0);
      expect(await storage.accessToken, 'old-tok');
      expect(await storage.refreshToken, 'rt-valid');
    });

    test('clears tokens and emits onSessionExpired once when refresh returns 401', () async {
      final storage = TokenStorage(_InMemorySecureStorage());
      await storage.save(access: 'old-tok', refresh: 'rt-revoked');
      int expiredEvents = 0;

      final mainDio = Dio(BaseOptions(baseUrl: 'https://example.test'));
      final refreshDio = Dio(BaseOptions(baseUrl: 'https://example.test'));

      mainDio.httpClientAdapter = _MockAdapter((opts) async {
        return _jsonBody({'detail': 'Unauthorized'}, 401);
      });

      refreshDio.httpClientAdapter = _MockAdapter((opts) async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return _jsonBody({'detail': 'Invalid refresh token'}, 401);
      });

      mainDio.interceptors.add(AuthInterceptor(
        tokens: storage,
        dio: mainDio,
        refreshDio: refreshDio,
        onSessionExpired: () => expiredEvents++,
      ));

      final futures = [
        for (var i = 0; i < 3; i++)
          mainDio.get<dynamic>('/tasks/$i').then<void>((_) {}, onError: (_) {}),
      ];
      await Future.wait(futures);

      expect(expiredEvents, 1);
      expect(await storage.accessToken, isNull);
      expect(await storage.refreshToken, isNull);
    });

    test('proactively refreshes expiring JWT in onRequest before calling API', () async {
      final storage = TokenStorage(_InMemorySecureStorage());
      final expiringJwt = _makeJwt(offsetFromNow: const Duration(seconds: 30));
      final freshJwt = _makeJwt(offsetFromNow: const Duration(days: 7));
      await storage.save(access: expiringJwt, refresh: 'rt-1');

      final mainDio = Dio(BaseOptions(baseUrl: 'https://example.test'));
      final refreshDio = Dio(BaseOptions(baseUrl: 'https://example.test'));
      final seenAuthHeaders = <String?>[];

      mainDio.httpClientAdapter = _MockAdapter((opts) async {
        seenAuthHeaders.add(opts.headers['Authorization'] as String?);
        return _jsonBody({'ok': true}, 200);
      });

      refreshDio.httpClientAdapter = _MockAdapter((opts) async {
        expect(opts.path, Api.refresh);
        return _jsonBody({'access_token': freshJwt, 'refresh_token': 'rt-2'}, 200);
      });

      mainDio.interceptors.add(AuthInterceptor(
        tokens: storage,
        dio: mainDio,
        refreshDio: refreshDio,
        onSessionExpired: () {},
      ));

      final res = await mainDio.get<dynamic>('/tasks/');
      expect(res.statusCode, 200);
      expect(seenAuthHeaders, ['Bearer $freshJwt']);
    });

    test('dev bypass session never clears token or expires on 401', () async {
      final storage = TokenStorage(_InMemorySecureStorage());
      await storage.saveDevSession();
      int expiredEvents = 0;

      final mainDio = Dio(BaseOptions(baseUrl: 'https://example.test'));
      mainDio.httpClientAdapter = _MockAdapter((opts) async {
        return _jsonBody({'detail': 'Unauthorized'}, 401);
      });

      mainDio.interceptors.add(AuthInterceptor(
        tokens: storage,
        dio: mainDio,
        onSessionExpired: () => expiredEvents++,
      ));

      await expectLater(mainDio.get<dynamic>('/tasks/'), throwsA(isA<DioException>()));
      expect(expiredEvents, 0);
      expect(await storage.isDevSession, isTrue);
      expect(await storage.accessToken, 'dev_secret_bypass_token');
    });
  });
}
