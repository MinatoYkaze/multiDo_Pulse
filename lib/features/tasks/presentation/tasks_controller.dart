import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/models/models.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/storage/offline_cache.dart';
import '../../../core/theme/theme_controller.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../analytics/data/activity_log.dart';
import '../data/task_repository.dart';

/// Ids completed during this session. Overdue tasks normally drop out of the
/// Today scope once done; this keeps them visible so the completion animation
/// isn't cut short.
final sessionDoneIdsProvider = StateProvider<Set<int>>((_) => const {});

/// Emits non-transient server errors from background task sync so the UI can
/// alert the user instead of silently failing.
final taskSyncErrorProvider = StateProvider<String?>((_) => null);

/// Number of queued offline mutations waiting to sync.
final pendingTaskSyncCountProvider = StateProvider<int>((_) => 0);

bool isTransientSyncError(Object error) {
  final api = ApiException.from(error);
  if (api.isTimeout) return true;
  if (api.dioType == DioExceptionType.connectionError ||
      api.dioType == DioExceptionType.unknown) {
    return true;
  }
  final code = api.statusCode;
  if (code == null) return true; // offline / socket error
  if (code == 429 || code >= 500) return true;
  return false;
}

class TasksController extends AsyncNotifier<List<Tasks>> {
  TaskRepository get _repo => ref.read(taskRepositoryProvider);
  OfflineCache get _cache => ref.read(offlineCacheProvider);
  List<Tasks> get _current => state.valueOrNull ?? const <Tasks>[];

  Future<void>? _syncFuture;
  int _tempSeq = 0;

  /// Tracks in-flight `POST /tasks/` requests keyed by temporary negative ID.
  final Map<int, Future<Tasks?>> _inFlightCreates = {};

  /// Tracks temporary negative IDs that were deleted before creation finished.
  final Set<int> _deletedTempIds = {};

  /// Per-task monotonic mutation version so stale responses from rapid taps
  /// never overwrite newer local optimistic state.
  final Map<int, int> _taskVersions = {};

  /// Per-task sequential execution chain so toggle -> edit -> delete run in order.
  final Map<int, Future<void>> _taskChains = {};

  int _nextTempId() {
    _tempSeq = (_tempSeq + 1) % 1000;
    return -((DateTime.now().millisecondsSinceEpoch * 1000) + _tempSeq);
  }

  int _bumpVersion(int taskId) {
    final next = (_taskVersions[taskId] ?? 0) + 1;
    _taskVersions[taskId] = next;
    return next;
  }

  Future<void> _enqueueForTask(int taskId, Future<void> Function() op) {
    final prev = _taskChains[taskId] ?? Future<void>.value();
    final next = prev.catchError((_) {}).then((_) => op());
    _taskChains[taskId] = next;
    next.whenComplete(() {
      if (identical(_taskChains[taskId], next)) {
        _taskChains.remove(taskId);
      }
    });
    return next;
  }

  void _updatePendingCount() {
    try {
      ref.read(pendingTaskSyncCountProvider.notifier).state =
          _cache.getPendingActions().length;
    } catch (_) {}
  }

  /// Resolves a temporary negative task ID to its server-assigned ID if its
  /// creation request is currently in flight, or returns null if still offline.
  Future<int?> waitForServerTaskId(int tempId) async {
    if (tempId >= 0) return tempId;
    final inflight = _inFlightCreates[tempId];
    if (inflight == null) return null;
    try {
      final created = await inflight;
      return created?.id;
    } catch (_) {
      return null;
    }
  }

  /// Replays pending offline mutations sequentially in order.
  /// Concurrent callers await the same active sync future.
  Future<void> syncPending() {
    final existing = _syncFuture;
    if (existing != null) return existing;
    final future = _doSyncPending();
    _syncFuture = future;
    future.whenComplete(() {
      if (identical(_syncFuture, future)) _syncFuture = null;
    });
    return future;
  }

  Future<void> _doSyncPending() async {
    final actions = _cache.getPendingActions();
    if (actions.isEmpty) {
      _updatePendingCount();
      return;
    }

    final remaining = <Map<String, dynamic>>[];
    final tempToRealId = <int, int>{};

    for (var i = 0; i < actions.length; i++) {
      final action = actions[i];
      final type = action['type'] as String?;
      try {
        if (type == 'create_task') {
          final tempId = action['temp_id'] as int;
          if (_deletedTempIds.contains(tempId)) {
            continue;
          }
          final post = TasksPost.fromJson(
              Map<String, dynamic>.from(action['data'] as Map));
          final created = await _repo.create(post);
          if (created != null) {
            tempToRealId[tempId] = created.id;
            final current = state.valueOrNull ?? _cache.getTasks();
            final updated =
                current.map((t) => t.id == tempId ? created.copyWith(subtasks: t.subtasks) : t).toList();
            state = AsyncData(updated);
            await _cache.saveTasks(updated);
          }
        } else if (type == 'toggle_task' || type == 'edit_task') {
          var taskId = action['task_id'] as int;
          taskId = tempToRealId[taskId] ?? taskId;
          if (taskId < 0) {
            remaining.add(action);
            continue;
          }
          final post = TasksPost.fromJson(
              Map<String, dynamic>.from(action['data'] as Map));
          await _repo.update(taskId, post);
        } else if (type == 'delete_task') {
          var taskId = action['task_id'] as int;
          taskId = tempToRealId[taskId] ?? taskId;
          if (taskId < 0) {
            continue;
          }
          await _repo.delete(taskId);
        } else if (type == 'create_subtask') {
          var taskId = action['task_id'] as int;
          taskId = tempToRealId[taskId] ?? taskId;
          if (taskId < 0) {
            remaining.add(action);
            continue;
          }
          final title = action['title'] as String;
          final tempSubId = action['temp_sub_id'] as int?;
          final created = await _repo.addSubtask(taskId, title);
          if (created != null && tempSubId != null) {
            final current = state.valueOrNull ?? _cache.getTasks();
            final idx = current.indexWhere((t) => t.id == taskId);
            if (idx >= 0) {
              final subs = current[idx]
                  .subtasks
                  .map((s) => s.id == tempSubId ? created : s)
                  .toList();
              final copy = [...current]
                ..[idx] = current[idx].copyWith(subtasks: subs);
              state = AsyncData(copy);
              await _cache.saveTasks(copy);
            }
          }
        } else if (type == 'toggle_subtask') {
          final subId = action['subtask_id'] as int;
          if (subId < 0) continue;
          await _repo.updateSubtask(
            subId,
            SubtaskUpdate(
              title: action['title'] as String?,
              isCompleted: action['is_completed'] as bool?,
            ),
          );
        } else if (type == 'delete_subtask') {
          final subId = action['subtask_id'] as int;
          if (subId < 0) continue;
          await _repo.deleteSubtask(subId);
        }
      } catch (e) {
        if (isTransientSyncError(e)) {
          // Preserve this action and all remaining actions in order.
          remaining.addAll(actions.sublist(i));
          break;
        }
        // Permanent 4xx rejection (e.g. 404 deleted on another device, 422):
        // drop from queue so it never becomes a permanent poison pill.
        final msg = ApiException.from(e).message;
        try {
          ref.read(taskSyncErrorProvider.notifier).state = msg;
        } catch (_) {}
      }
    }

    await _cache.savePendingActions(remaining);
    _updatePendingCount();
  }

  List<Tasks> _mergeWithUnsyncedLocal(List<Tasks> fresh) {
    final localUnsynced = _current.where((t) => t.id < 0).toList();
    if (localUnsynced.isEmpty) return _sorted(fresh);
    return _sorted([...localUnsynced, ...fresh]);
  }

  @override
  Future<List<Tasks>> build() async {
    final uid = ref.watch(currentUserProvider.select((u) => u?.id ?? u?.email));
    if (uid == null) return const <Tasks>[];

    final cached = _cache.getTasks();
    if (cached.isNotEmpty) {
      state = AsyncData(_sorted(cached));
    }

    try {
      await syncPending();
      final fresh = _mergeWithUnsyncedLocal(await _repo.list());
      await _cache.saveTasks(fresh);
      return fresh;
    } catch (_) {
      if (cached.isNotEmpty) {
        return _sorted(state.valueOrNull ?? cached);
      }
      rethrow;
    }
  }

  /// Pull-to-refresh / retry. Keeps cached data if the refetch fails.
  Future<void> refresh() async {
    try {
      await syncPending();
      final fresh = _mergeWithUnsyncedLocal(await _repo.list());
      state = AsyncData(fresh);
      await _cache.saveTasks(fresh);
    } catch (e, st) {
      if (!state.hasValue) state = AsyncError(e, st);
      rethrow;
    }
  }

  Future<void> add(TasksPost body) async {
    final tempId = _nextTempId();
    final localTask = Tasks(
      id: tempId,
      title: body.title,
      description: body.description,
      priority: body.priority,
      isCompleted: body.isCompleted ?? false,
      dueDate: body.dueDate,
      createdAt: DateTime.now(),
      subtasks: const [],
    );

    final next = [localTask, ..._current];
    state = AsyncData(next);
    await _cache.saveTasks(next);

    await _cache.addPendingAction({
      'action_id': tempId.toString(),
      'type': 'create_task',
      'temp_id': tempId,
      'data': body.toJson(),
    });
    _updatePendingCount();

    final createFuture = _backgroundCreate(tempId, body);
    _inFlightCreates[tempId] = createFuture;
    unawaited(createFuture.whenComplete(() {
      if (identical(_inFlightCreates[tempId], createFuture)) {
        _inFlightCreates.remove(tempId);
      }
    }));
  }

  Future<Tasks?> _backgroundCreate(int tempId, TasksPost body) async {
    try {
      // Read the latest pending payload in case the user toggled/edited this
      // temp task immediately after adding it.
      final pending = _cache.getPendingActions();
      final idx = pending.indexWhere((a) => a['temp_id'] == tempId);
      final latestBody = idx >= 0
          ? TasksPost.fromJson(
              Map<String, dynamic>.from(pending[idx]['data'] as Map))
          : body;

      final created = await _repo.create(latestBody);
      if (created != null) {
        await _cache.removePendingAction(tempId.toString());
        _updatePendingCount();

        if (_deletedTempIds.remove(tempId)) {
          // User deleted the task before POST /tasks/ returned.
          unawaited(_repo.delete(created.id).catchError((_) {}));
          return null;
        }

        final current = state.valueOrNull ?? _cache.getTasks();
        final existingIdx = current.indexWhere((t) => t.id == tempId);
        if (existingIdx >= 0) {
          final existing = current[existingIdx];
          final merged = created.copyWith(
            isCompleted: existing.isCompleted,
            subtasks: existing.subtasks,
          );
          final replaced = current
              .map((t) => t.id == tempId ? merged : t)
              .toList();
          state = AsyncData(replaced);
          await _cache.saveTasks(replaced);
        }
        return created;
      }
    } catch (e) {
      if (!isTransientSyncError(e)) {
        await _cache.removePendingAction(tempId.toString());
        _updatePendingCount();
        ref.read(taskSyncErrorProvider.notifier).state =
            ApiException.from(e).message;
      }
    }
    return null;
  }

  /// Optimistic complete/uncomplete; works offline and preserves rapid taps.
  Future<void> toggle(Tasks t) async {
    final next = t.copyWith(isCompleted: !t.isCompleted);
    final version = _bumpVersion(t.id);
    applyLocal(next);

    if (t.id < 0) {
      await _updatePendingCreate(t.id, (data) {
        data['completed'] = next.isCompleted;
        data['is_completed'] = next.isCompleted;
      });
      final inflight = _inFlightCreates[t.id];
      if (inflight != null) {
        unawaited(() async {
          final created = await inflight;
          if (created != null && created.isCompleted != next.isCompleted) {
            await _enqueueForTask(created.id, () async {
              try {
                await _repo.update(created.id, TasksPost.fromTask(next));
              } catch (_) {}
            });
          }
        }());
      }
      return;
    }

    final actionId = 'toggle_${t.id}_${DateTime.now().microsecondsSinceEpoch}';
    final payload = TasksPost.fromTask(next);
    await _enqueuePendingForTask(t.id, {
      'action_id': actionId,
      'type': 'toggle_task',
      'task_id': t.id,
      'data': payload.toJson(),
    });

    unawaited(_enqueueForTask(t.id, () async {
      try {
        final saved = await _repo.update(t.id, payload);
        if (saved != null && _taskVersions[t.id] == version) {
          applyLocal(saved.copyWith(subtasks: next.subtasks));
        }
        await _cache.removePendingAction(actionId);
        _updatePendingCount();
      } catch (e) {
        if (!isTransientSyncError(e)) {
          await _cache.removePendingAction(actionId);
          _updatePendingCount();
          if (_taskVersions[t.id] == version) {
            applyLocal(t);
          }
          ref.read(taskSyncErrorProvider.notifier).state =
              ApiException.from(e).message;
        }
      }
    }));
  }

  /// Full edit from the editor sheet; works offline.
  Future<Tasks> edit(Tasks t, TasksPost body) async {
    final merged =
        (body.title.isEmpty ? t : _merge(t, body)).copyWith(subtasks: t.subtasks);
    final version = _bumpVersion(t.id);
    applyLocal(merged);

    if (t.id < 0) {
      await _updatePendingCreate(t.id, (data) {
        data
          ..clear()
          ..addAll(body.toJson());
      });
      final inflight = _inFlightCreates[t.id];
      if (inflight != null) {
        unawaited(() async {
          final created = await inflight;
          if (created != null) {
            await _enqueueForTask(created.id, () async {
              try {
                final saved = await _repo.update(created.id, body);
                if (saved != null) {
                  applyLocal(saved.copyWith(subtasks: merged.subtasks));
                }
              } catch (_) {}
            });
          }
        }());
      }
      return merged;
    }

    final actionId = 'edit_${t.id}_${DateTime.now().microsecondsSinceEpoch}';
    await _enqueuePendingForTask(t.id, {
      'action_id': actionId,
      'type': 'edit_task',
      'task_id': t.id,
      'data': body.toJson(),
    });

    unawaited(_enqueueForTask(t.id, () async {
      try {
        final saved = await _repo.update(t.id, body);
        if (_taskVersions[t.id] == version) {
          final finalTask = (saved ?? merged).copyWith(subtasks: merged.subtasks);
          applyLocal(finalTask);
        }
        await _cache.removePendingAction(actionId);
        _updatePendingCount();
      } catch (e) {
        if (!isTransientSyncError(e)) {
          await _cache.removePendingAction(actionId);
          _updatePendingCount();
          if (_taskVersions[t.id] == version) {
            applyLocal(t);
          }
          ref.read(taskSyncErrorProvider.notifier).state =
              ApiException.from(e).message;
        }
      }
    }));

    return merged;
  }

  /// Optimistic delete; works offline.
  Future<void> remove(int id) async {
    final before = _current;
    final updated = before.where((t) => t.id != id).toList();
    state = AsyncData(updated);
    await _cache.saveTasks(updated);

    if (id < 0) {
      _deletedTempIds.add(id);
      await _cache.removePendingAction(id.toString());
      _updatePendingCount();
      return;
    }

    // Drop any pending toggle/edit actions for this task before queuing delete.
    final remaining = _cache
        .getPendingActions()
        .where((a) => a['task_id'] != id)
        .toList();
    final actionId = 'delete_${id}_${DateTime.now().microsecondsSinceEpoch}';
    remaining.add({
      'action_id': actionId,
      'type': 'delete_task',
      'task_id': id,
    });
    await _cache.savePendingActions(remaining);
    _updatePendingCount();

    unawaited(_enqueueForTask(id, () async {
      try {
        await _repo.delete(id);
        await _cache.removePendingAction(actionId);
        _updatePendingCount();
      } catch (e) {
        if (!isTransientSyncError(e)) {
          await _cache.removePendingAction(actionId);
          _updatePendingCount();
          // If 404, the task is already deleted on the server.
          if (ApiException.from(e).statusCode != 404) {
            state = AsyncData(before);
            await _cache.saveTasks(before);
            ref.read(taskSyncErrorProvider.notifier).state =
                ApiException.from(e).message;
          }
        }
      }
    }));
  }

  Future<void> _updatePendingCreate(
      int tempId, void Function(Map<String, dynamic> data) mutate) async {
    final actions = _cache.getPendingActions();
    final idx = actions.indexWhere((a) => a['temp_id'] == tempId);
    if (idx >= 0) {
      final data = Map<String, dynamic>.from(actions[idx]['data'] as Map);
      mutate(data);
      actions[idx]['data'] = data;
      await _cache.savePendingActions(actions);
      _updatePendingCount();
    }
  }

  /// Coalesces multiple queued `toggle_task` / `edit_task` operations for the
  /// same [taskId] so offline rapid toggling never queues N duplicate calls.
  Future<void> _enqueuePendingForTask(
      int taskId, Map<String, dynamic> newAction) async {
    final existing = _cache.getPendingActions();
    final hasCoalesced = existing.any((a) =>
        a['task_id'] == taskId &&
        (a['type'] == 'toggle_task' || a['type'] == 'edit_task'));
    if (!hasCoalesced) {
      await _cache.addPendingAction(newAction);
    } else {
      final updated = [
        for (final a in existing)
          if (!(a['task_id'] == taskId &&
              (a['type'] == 'toggle_task' || a['type'] == 'edit_task')))
            a,
        newAction,
      ];
      await _cache.savePendingActions(updated);
    }
    _updatePendingCount();
  }

  /// Queues an offline subtask mutation so TaskDetailScreen never drops work.
  Future<void> queueSubtaskAction(Map<String, dynamic> action) async {
    await _cache.addPendingAction(action);
    _updatePendingCount();
  }

  /// Replaces a task in place (no network). Used by the detail screen too.
  void applyLocal(Tasks next) {
    final list = _current;
    final i = list.indexWhere((t) => t.id == next.id);
    if (i < 0) return;
    if (!list[i].isCompleted && next.isCompleted) {
      ref.read(sessionDoneIdsProvider.notifier).update((s) => {...s, next.id});
      try {
        ref.read(activityLogProvider.notifier).logDone('t:${next.id}');
      } catch (_) {}
    } else if (list[i].isCompleted && !next.isCompleted) {
      ref
          .read(sessionDoneIdsProvider.notifier)
          .update((s) => s.where((id) => id != next.id).toSet());
      try {
        ref.read(activityLogProvider.notifier).undo('t:${next.id}');
      } catch (_) {}
    }
    final copy = [...list]..[i] = next;
    state = AsyncData(copy);
    _cache.saveTasks(copy);
  }

  static Tasks _merge(Tasks t, TasksPost b) => t.copyWith(
        title: b.title,
        description: b.description ?? t.description,
        priority: b.priority,
        isCompleted: b.isCompleted ?? t.isCompleted,
        dueDate: b.dueDate,
        clearDueDate: b.dueDate == null,
      );

  /// Pending first (by due date, then priority), completed last.
  static List<Tasks> _sorted(List<Tasks> l) {
    final c = [...l];
    c.sort((a, b) {
      if (a.isCompleted != b.isCompleted) return a.isCompleted ? 1 : -1;
      final ad = a.dueDate, bd = b.dueDate;
      if (ad != null && bd != null) {
        final d = ad.compareTo(bd);
        if (d != 0) return d;
      } else if (ad != null) {
        return -1;
      } else if (bd != null) {
        return 1;
      }
      final p = b.priority.index.compareTo(a.priority.index);
      if (p != 0) return p;
      return b.id.compareTo(a.id);
    });
    return c;
  }
}

final tasksControllerProvider =
    AsyncNotifierProvider<TasksController, List<Tasks>>(TasksController.new);

// ───────────────────────── view state ─────────────────────────

enum TaskFilter { all, pending, done }

final taskFilterProvider = StateProvider<TaskFilter>((_) => TaskFilter.all);

/// false = "Today" scope, true = every task.
final showAllTasksProvider = StateProvider<bool>((_) => false);

/// Spring checkbox / particle burst / staggered entrance (today_tasks_2) vs
/// the plain static look (today_tasks_1).
class RichMotionController extends Notifier<bool> {
  static const _k = 'pref_rich_motion';
  @override
  bool build() => ref.read(sharedPrefsProvider).getBool(_k) ?? true;

  Future<void> toggle() async {
    state = !state;
    await ref.read(sharedPrefsProvider).setBool(_k, state);
  }
}

final richMotionProvider =
    NotifierProvider<RichMotionController, bool>(RichMotionController.new);

/// Tasks in the current scope: Today = undated + due today + overdue-pending.
final scopedTasksProvider = Provider<List<Tasks>>((ref) {
  final all = ref.watch(tasksControllerProvider).valueOrNull ?? const <Tasks>[];
  if (ref.watch(showAllTasksProvider)) return all;
  final keep = ref.watch(sessionDoneIdsProvider);
  final now = DateTime.now();
  final start = DateTime(now.year, now.month, now.day);
  final end = start.add(const Duration(days: 1));
  return all.where((t) {
    final d = t.dueDate;
    if (d == null) return true;
    if (!d.isBefore(start) && d.isBefore(end)) return true;
    if (d.isBefore(start)) return !t.isCompleted || keep.contains(t.id);
    return false;
  }).toList();
});

final visibleTasksProvider = Provider<List<Tasks>>((ref) {
  final scoped = ref.watch(scopedTasksProvider);
  switch (ref.watch(taskFilterProvider)) {
    case TaskFilter.all:
      return scoped;
    case TaskFilter.pending:
      return scoped.where((t) => !t.isCompleted).toList();
    case TaskFilter.done:
      return scoped.where((t) => t.isCompleted).toList();
  }
});

class TaskStats {
  const TaskStats(this.done, this.total);
  final int done;
  final int total;
  double get ratio => total == 0 ? 0 : done / total;
}

final taskStatsProvider = Provider<TaskStats>((ref) {
  final s = ref.watch(scopedTasksProvider);
  return TaskStats(s.where((t) => t.isCompleted).length, s.length);
});
