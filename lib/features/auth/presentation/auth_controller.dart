import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/models/models.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/api_endpoints.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/storage/offline_cache.dart';
import '../data/auth_repository.dart';

final authRepositoryProvider = Provider<AuthRepository>((ref) => AuthRepository(
      ref.watch(apiClientProvider),
      ref.watch(tokenStorageProvider),
      ref.watch(offlineCacheProvider),
    ));

final nativeAuthBusyProvider = StateProvider<bool>((_) => false);
final nativeAuthErrorProvider = StateProvider<String?>((_) => null);

/// `AsyncData(null)` = signed out, `AsyncData(user)` = signed in,
/// `AsyncLoading` = restoring session on cold start (router shows splash).
class AuthController extends AsyncNotifier<UserPost?> {
  AuthRepository get _repo => ref.read(authRepositoryProvider);
  final Set<String> _handledNativeCodes = <String>{};

  @override
  Future<UserPost?> build() async {
    // The Dio interceptor bumps this when a refresh fails → force sign-out.
    ref.listen<int>(sessionExpiredProvider, (_, __) {
      ref.read(offlineCacheProvider).clearUser();
      state = const AsyncData(null);
    });
    if (Api.devBypass) {
      return _repo.signInWithSecretKey(Api.devSecretKey);
    }
    return _repo.restore();
  }

  Future<void> signInWithGoogle() async {
    ref.read(nativeAuthErrorProvider.notifier).state = null;
    final user = await _repo.signInWithGoogle();
    if (user != null) {
      state = AsyncData(user);
    }
  }

  /// Handles `multido://auth/callback?code=...` deep links on mobile.
  Future<void> handleNativeAuthUri(Uri uri) async {
    final callback = AuthRepository.extractNativeAuthCallback(uri);
    if (callback == null) return;

    if (callback.error != null) {
      final err = callback.error!;
      ref.read(nativeAuthErrorProvider.notifier).state = switch (err) {
        'google_auth_failed' =>
          'Google authentication was cancelled or failed. Please try again.',
        'invalid_google_user' =>
          'Unable to retrieve your Google profile. Please try again.',
        _ => 'Sign-in error: $err',
      };
      return;
    }

    final code = callback.code;
    if (code == null) {
      ref.read(nativeAuthErrorProvider.notifier).state =
          'Sign-in failed: missing login code.';
      return;
    }
    if (!_handledNativeCodes.add(code)) return;

    ref.read(nativeAuthErrorProvider.notifier).state = null;
    ref.read(nativeAuthBusyProvider.notifier).state = true;
    try {
      final user = await _repo.exchangeNativeCode(code);
      state = AsyncData(user);
    } catch (e) {
      ref.read(nativeAuthErrorProvider.notifier).state =
          ApiException.from(e).message;
    } finally {
      ref.read(nativeAuthBusyProvider.notifier).state = false;
    }
  }

  Future<void> signInWithSecretKey(String key) async {
    final user = await _repo.signInWithSecretKey(key);
    state = AsyncData(user);
  }

  Future<void> signInWithTokens(String access, String? refresh) async {
    final user = await _repo.signInWithTokens(access: access, refresh: refresh);
    state = AsyncData(user);
  }

  /// Re-fetches GET /auth/me without flashing a loading state.
  Future<void> refreshProfile() async {
    try {
      state = AsyncData(await _repo.fetchMe());
    } catch (_) {/* keep the cached profile */}
  }

  Future<void> logout() async {
    await _repo.logout();
    try {
      await ref.read(offlineCacheProvider).clearAll();
    } catch (_) {}
    state = const AsyncData(null);
  }
}

final authControllerProvider =
    AsyncNotifierProvider<AuthController, UserPost?>(AuthController.new);

final currentUserProvider =
    Provider<UserPost?>((ref) => ref.watch(authControllerProvider).valueOrNull);
