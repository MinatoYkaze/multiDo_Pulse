import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'api_endpoints.dart';
import 'token_storage.dart';

enum _RefreshOutcome { refreshed, invalidToken, transientFailure }

/// Injects `Authorization: Bearer <jwt>`, refreshes proactively before expiry,
/// and coalesces concurrent 401 refreshes into a single in-flight request.
///
/// Intentionally extends [Interceptor] (NOT `QueuedInterceptor`) and replays
/// retried requests through an isolated [_retryDio] client that has no
/// [AuthInterceptor]. That prevents the `QueuedInterceptor._errorQueue`
/// self-deadlock where a failed retry waits behind its own outer `onError`.
class AuthInterceptor extends Interceptor {
  AuthInterceptor({
    required this.tokens,
    required this.dio,
    required this.onSessionExpired,
    Dio? refreshDio,
    Dio? retryDio,
  })  : _refreshDio = refreshDio ??
            Dio(BaseOptions(
              baseUrl: dio.options.baseUrl,
              connectTimeout: const Duration(seconds: 20),
              sendTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 25),
              contentType: Headers.jsonContentType,
              headers: const {'Accept': 'application/json'},
              extra: const {'withCredentials': true},
            )),
        _retryDio = retryDio ?? Dio(dio.options),
        _customRetryDio = retryDio != null;

  final TokenStorage tokens;
  final Dio dio;
  final void Function() onSessionExpired;
  final Dio _refreshDio;
  final Dio _retryDio;
  final bool _customRetryDio;

  Completer<_RefreshOutcome>? _refreshInFlight;
  Future<void>? _invalidateInFlight;
  int _lastExpiredGeneration = -1;

  static const _retriedKey = '__retried';
  static const _publicPaths = <String>[
    Api.googleLogin,
    Api.googleCallback,
    Api.googleNativeLogin,
    Api.googleNativeExchange,
    Api.refresh,
  ];

  bool _isPublic(RequestOptions o) =>
      _publicPaths.any((p) => o.path.startsWith(p));

  Future<void> _invalidateSessionOnce(int startGen) async {
    if (_lastExpiredGeneration >= startGen) return;
    final inflight = _invalidateInFlight;
    if (inflight != null) return inflight;

    final completer = Completer<void>();
    _invalidateInFlight = completer.future;
    try {
      // Only invalidate if no newer login/save replaced the session while
      // refresh was running.
      if (tokens.generation != startGen) return;
      await tokens.clear();
      _lastExpiredGeneration = tokens.generation;
      onSessionExpired();
    } finally {
      _invalidateInFlight = null;
      if (!completer.isCompleted) completer.complete();
    }
  }

  @override
  Future<void> onRequest(
      RequestOptions options, RequestInterceptorHandler handler) async {
    if (_isPublic(options)) {
      return handler.next(options);
    }

    final isDev = await tokens.isDevSession;
    if (!isDev && await tokens.isAccessTokenExpiringSoon()) {
      final hasRefresh = kIsWeb || await tokens.refreshToken != null;
      if (hasRefresh) {
        final startGen = tokens.generation;
        final outcome = await _refreshSingleFlight();
        if (outcome == _RefreshOutcome.invalidToken &&
            await tokens.isAccessTokenExpired()) {
          await _invalidateSessionOnce(startGen);
          return handler.reject(
            DioException(
              requestOptions: options,
              type: DioExceptionType.badResponse,
              response: Response(
                requestOptions: options,
                statusCode: 401,
                data: const {'detail': 'Session expired'},
              ),
            ),
          );
        }
      }
    }

    final t = await tokens.accessToken;
    if (t != null && t.isNotEmpty) {
      options.headers['Authorization'] = 'Bearer $t';
    }
    handler.next(options);
  }

  @override
  Future<void> onError(
      DioException err, ErrorInterceptorHandler handler) async {
    final req = err.requestOptions;
    final is401 = err.response?.statusCode == 401;

    if (!is401 || _isPublic(req) || req.extra[_retriedKey] == true) {
      return handler.next(err);
    }

    if (await tokens.isDevSession) {
      // In dev bypass mode, 401 errors from backend must not wipe local state.
      return handler.next(err);
    }

    // Another concurrent request may already have refreshed the token.
    final current = await tokens.accessToken;
    final sentWith =
        (req.headers['Authorization'] as String?)?.replaceFirst('Bearer ', '');
    if (current != null &&
        current.isNotEmpty &&
        sentWith != null &&
        current != sentWith) {
      return _retry(req, handler, err);
    }

    final startGen = tokens.generation;
    final outcome = await _refreshSingleFlight();
    switch (outcome) {
      case _RefreshOutcome.refreshed:
        return _retry(req, handler, err);
      case _RefreshOutcome.invalidToken:
        await _invalidateSessionOnce(startGen);
        return handler.next(err);
      case _RefreshOutcome.transientFailure:
        // Never wipe valid tokens on temporary offline / Render cold-start errors.
        return handler.next(err);
    }
  }

  Future<void> _retry(RequestOptions req, ErrorInterceptorHandler handler,
      DioException original) async {
    try {
      final t = await tokens.accessToken;
      if (!_customRetryDio) {
        _retryDio.options = dio.options;
        _retryDio.httpClientAdapter = dio.httpClientAdapter;
      }
      final nextHeaders = Map<String, dynamic>.from(req.headers);
      if (t != null && t.isNotEmpty) {
        nextHeaders['Authorization'] = 'Bearer $t';
      }
      final nextExtra = Map<String, dynamic>.from(req.extra)
        ..[_retriedKey] = true;
      final retryOptions = req.copyWith(
        headers: nextHeaders,
        extra: nextExtra,
      );
      final res = await _retryDio.fetch<dynamic>(retryOptions);
      handler.resolve(res);
    } on DioException catch (e) {
      handler.next(e);
    } catch (_) {
      handler.next(original);
    }
  }

  Future<_RefreshOutcome> _refreshSingleFlight() {
    final existing = _refreshInFlight;
    if (existing != null && !existing.isCompleted) {
      return existing.future;
    }
    final completer = Completer<_RefreshOutcome>();
    _refreshInFlight = completer;

    () async {
      try {
        final outcome = await _performRefresh();
        if (!completer.isCompleted) completer.complete(outcome);
      } catch (_) {
        if (!completer.isCompleted) {
          completer.complete(_RefreshOutcome.transientFailure);
        }
      } finally {
        if (identical(_refreshInFlight, completer)) {
          _refreshInFlight = null;
        }
      }
    }();

    return completer.future;
  }

  Future<_RefreshOutcome> _performRefresh() async {
    final startGen = tokens.generation;
    final rt = await tokens.refreshToken;
    if (!kIsWeb && (rt == null || rt.isEmpty)) {
      return _RefreshOutcome.invalidToken;
    }

    try {
      final res = await _refreshDio.post<dynamic>(
        Api.refresh,
        data: rt != null ? {'refresh_token': rt} : null,
        options: Options(
          headers: rt != null ? {'Authorization': 'Bearer $rt'} : null,
          extra: const {'withCredentials': true},
        ),
      );
      final code = res.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        // Guard against overwriting tokens from a newer login/logout.
        if (tokens.generation != startGen) {
          return _RefreshOutcome.transientFailure;
        }
        final data = res.data;
        if (data is Map) {
          final access = (data['access_token'] ?? data['token']) as String?;
          if (access != null && access.isNotEmpty) {
            await tokens.save(
              access: access,
              refresh: data['refresh_token'] as String?,
            );
            return _RefreshOutcome.refreshed;
          }
        }
        return kIsWeb
            ? _RefreshOutcome.refreshed
            : _RefreshOutcome.invalidToken;
      }
      if (code == 401 || code == 403) {
        return _RefreshOutcome.invalidToken;
      }
      return _RefreshOutcome.transientFailure;
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      if (code == 401 || code == 403) {
        return _RefreshOutcome.invalidToken;
      }
      return _RefreshOutcome.transientFailure;
    }
  }
}
