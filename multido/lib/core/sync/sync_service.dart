import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../features/auth/presentation/auth_controller.dart';
import '../../features/groups/presentation/groups_controller.dart'
    show invitationsControllerProvider;
import '../../features/groups/presentation/groups_providers.dart';
import '../../features/tasks/presentation/tasks_controller.dart';

/// Default interval between foreground background-sync ticks.
const Duration kDefaultSyncInterval = Duration(seconds: 25);

/// Centralized synchronization coordinator for foreground polling and
/// app-lifecycle foreground resume refreshes.
class SyncService {
  SyncService(
    this._ref, {
    Duration interval = kDefaultSyncInterval,
  }) : _interval = interval;

  final Ref _ref;
  Duration _interval;
  Timer? _timer;
  Future<void>? _inFlightSync;
  bool _isForeground = true;
  bool _disposed = false;

  Duration get interval => _interval;
  bool get isPolling => _timer?.isActive ?? false;
  bool get isSyncing => _inFlightSync != null;
  bool get isForeground => _isForeground;

  /// Updates the polling interval. Restarts the timer if currently polling.
  void setInterval(Duration interval) {
    if (interval <= Duration.zero || interval == _interval) return;
    _interval = interval;
    if (isPolling) {
      stopPolling();
      startPolling();
    }
  }

  /// Starts the single periodic polling timer if in foreground and signed in.
  void startPolling() {
    if (_disposed || !_isForeground) return;
    if (_ref.read(currentUserProvider) == null) return;
    if (_timer?.isActive ?? false) return;

    _timer = Timer.periodic(_interval, (_) {
      unawaited(syncNow());
    });
  }

  /// Pauses/cancels the polling timer.
  void stopPolling() {
    _timer?.cancel();
    _timer = null;
  }

  /// Called when the app enters the foreground (`AppLifecycleState.resumed`).
  /// Resumes polling and triggers a single non-overlapping refresh.
  Future<void> onAppResumed() async {
    if (_disposed) return;
    _isForeground = true;
    startPolling();
    await syncNow();
  }

  /// Called when the app moves to the background (`paused`, `inactive`,
  /// `hidden`, `detached`).
  void onAppPaused() {
    _isForeground = false;
    stopPolling();
  }

  /// Called when auth state changes.
  void onAuthChanged(bool isSignedIn) {
    if (_disposed) return;
    if (isSignedIn) {
      if (_isForeground) startPolling();
    } else {
      stopPolling();
    }
  }

  /// Runs a single synchronization pass across active/relevant providers.
  /// Concurrent calls coalesce onto the in-flight Future.
  Future<void> syncNow() {
    if (_disposed) return Future.value();
    if (_ref.read(currentUserProvider) == null) return Future.value();
    final existing = _inFlightSync;
    if (existing != null) return existing;

    final future = _performSync().whenComplete(() {
      _inFlightSync = null;
    });
    _inFlightSync = future;
    return future;
  }

  Future<void> _performSync() async {
    final tasksFuture = _syncTasks();
    final groupsFuture = _syncGroups();
    final invitesFuture = _syncInvitations();

    await Future.wait<void>([
      tasksFuture,
      groupsFuture,
      invitesFuture,
    ]);

    await _syncActiveGroupDetails();
  }

  Future<void> _syncTasks() async {
    if (!_ref.exists(tasksControllerProvider)) return;
    try {
      await _ref.read(tasksControllerProvider.notifier).refresh(silent: true);
    } catch (e) {
      debugPrint('SyncService: tasks refresh failed: $e');
    }
  }

  Future<void> _syncGroups() async {
    if (!_ref.exists(groupsControllerProvider)) return;
    try {
      await _ref.read(groupsControllerProvider.notifier).reload(silent: true);
    } catch (e) {
      debugPrint('SyncService: groups refresh failed: $e');
    }
  }

  Future<void> _syncInvitations() async {
    if (!_ref.exists(invitationsControllerProvider)) return;
    try {
      await _ref
          .read(invitationsControllerProvider.notifier)
          .refresh(silent: true);
    } catch (e) {
      debugPrint('SyncService: invitations refresh failed: $e');
    }
  }

  Future<void> _syncActiveGroupDetails() async {
    if (!_ref.exists(groupsControllerProvider)) return;
    final groups = _ref.read(groupsControllerProvider).valueOrNull;
    if (groups == null || groups.isEmpty) return;

    final futures = <Future<void>>[];
    for (final g in groups) {
      final id = g.id;
      if (_ref.exists(groupTasksProvider(id))) {
        futures.add(_safeRun(
          () => _ref.read(groupTasksProvider(id).notifier).reload(silent: true),
        ));
      }
      if (_ref.exists(myGroupTasksProvider(id))) {
        futures.add(_safeRun(
          () => _ref
              .read(myGroupTasksProvider(id).notifier)
              .reload(silent: true),
        ));
      }
      if (_ref.exists(groupMembersProvider(id))) {
        futures.add(_safeRun(
          () => _ref
              .read(groupMembersProvider(id).notifier)
              .reload(silent: true),
        ));
      }
    }

    if (futures.isNotEmpty) {
      await Future.wait<void>(futures);
    }
  }

  Future<void> _safeRun(Future<void> Function() fn) async {
    try {
      await fn();
    } catch (e) {
      debugPrint('SyncService: group detail refresh failed: $e');
    }
  }

  void dispose() {
    _disposed = true;
    stopPolling();
  }
}

final syncIntervalProvider = Provider<Duration>((_) => kDefaultSyncInterval);

final syncServiceProvider = Provider<SyncService>((ref) {
  final service = SyncService(
    ref,
    interval: ref.watch(syncIntervalProvider),
  );

  // React to authentication changes without creating duplicate timers.
  ref.listen<bool>(
    currentUserProvider.select((u) => u != null),
    (_, isSignedIn) => service.onAuthChanged(isSignedIn),
    fireImmediately: true,
  );

  ref.onDispose(service.dispose);
  return service;
});
