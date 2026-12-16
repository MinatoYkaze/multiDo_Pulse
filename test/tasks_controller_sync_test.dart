import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:obsidian_todo/core/models/models.dart';
import 'package:obsidian_todo/core/network/api_exception.dart';
import 'package:obsidian_todo/core/storage/offline_cache.dart';
import 'package:obsidian_todo/features/auth/presentation/auth_controller.dart';
import 'package:obsidian_todo/features/tasks/data/task_repository.dart';
import 'package:obsidian_todo/features/tasks/presentation/tasks_controller.dart';

class _FakeTaskRepo implements TaskRepository {
  List<Tasks> serverTasks = [
    const Tasks(id: 1, title: 'Task 1', isCompleted: false),
  ];
  int createCalls = 0;
  int nextId = 100;
  Future<Tasks?> Function(TasksPost body)? onCreate;
  Future<Tasks?> Function(int id, TasksPost body)? onUpdate;
  Future<void> Function(int id)? onDelete;

  @override
  Future<List<Tasks>> list() async => List.of(serverTasks);

  @override
  Future<Tasks?> create(TasksPost body) async {
    createCalls++;
    if (onCreate != null) return onCreate!(body);
    final t = Tasks(
      id: nextId++,
      title: body.title,
      description: body.description,
      priority: body.priority,
      isCompleted: body.isCompleted ?? false,
      dueDate: body.dueDate,
    );
    serverTasks.add(t);
    return t;
  }

  @override
  Future<Tasks?> update(int id, TasksPost body) async {
    if (onUpdate != null) return onUpdate!(id, body);
    final idx = serverTasks.indexWhere((t) => t.id == id);
    if (idx >= 0) {
      final updated =
          serverTasks[idx].copyWith(isCompleted: body.isCompleted, title: body.title);
      serverTasks[idx] = updated;
      return updated;
    }
    return null;
  }

  @override
  Future<void> delete(int id) async {
    if (onDelete != null) return onDelete!(id);
    serverTasks.removeWhere((t) => t.id == id);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MemoryOfflineCache implements OfflineCache {
  List<Tasks> tasks = [];
  List<Map<String, dynamic>> pending = [];

  @override
  List<Tasks> getTasks() => List.of(tasks);

  @override
  Future<void> saveTasks(List<Tasks> list) async {
    tasks = List.of(list);
  }

  @override
  List<Map<String, dynamic>> getPendingActions() =>
      [for (final a in pending) Map<String, dynamic>.from(a)];

  @override
  Future<void> savePendingActions(List<Map<String, dynamic>> actions) async {
    pending = [for (final a in actions) Map<String, dynamic>.from(a)];
  }

  @override
  Future<void> addPendingAction(Map<String, dynamic> action) async {
    pending.add(Map<String, dynamic>.from(action));
  }

  @override
  Future<void> removePendingAction(String actionId) async {
    pending.removeWhere((a) => a['action_id'] == actionId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ProviderContainer _makeContainer(_FakeTaskRepo repo, _MemoryOfflineCache cache) {
  return ProviderContainer(
    overrides: [
      currentUserProvider.overrideWith(
          (ref) => const UserPost(id: '1', email: 'test@test.com', name: 'Test')),
      taskRepositoryProvider.overrideWithValue(repo),
      offlineCacheProvider.overrideWithValue(cache),
    ],
  );
}

void main() {
  group('TasksController Sync & Coalescing', () {
    test('rapid double toggle ignores stale out-of-order server response', () async {
      final repo = _FakeTaskRepo();
      final cache = _MemoryOfflineCache();
      final firstCompleter = Completer<Tasks?>();
      final secondCompleter = Completer<Tasks?>();
      var callCount = 0;

      repo.onUpdate = (id, body) {
        callCount++;
        return callCount == 1 ? firstCompleter.future : secondCompleter.future;
      };

      final container = _makeContainer(repo, cache);
      addTearDown(container.dispose);

      final initial = await container.read(tasksControllerProvider.future);
      final ctl = container.read(tasksControllerProvider.notifier);

      // Toggle ON then immediately toggle OFF before first request finishes.
      await ctl.toggle(initial.first);
      final afterFirst = container.read(tasksControllerProvider).valueOrNull!.first;
      expect(afterFirst.isCompleted, isTrue);

      await ctl.toggle(afterFirst);
      final afterSecond = container.read(tasksControllerProvider).valueOrNull!.first;
      expect(afterSecond.isCompleted, isFalse);

      // Stale response for #1 (completed=true) arrives first; must NOT overwrite!
      firstCompleter.complete(const Tasks(id: 1, title: 'Task 1', isCompleted: true));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(tasksControllerProvider).valueOrNull!.first.isCompleted,
          isFalse);

      // Second response (completed=false) arrives.
      secondCompleter.complete(const Tasks(id: 1, title: 'Task 1', isCompleted: false));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(tasksControllerProvider).valueOrNull!.first.isCompleted,
          isFalse);
    });

    test('coalesces rapid offline toggles and drops permanent 404 poison pills', () async {
      final repo = _FakeTaskRepo();
      final cache = _MemoryOfflineCache();

      // Simulate offline timeout during toggles.
      repo.onUpdate = (id, body) async {
        throw const ApiException('Connection timed out',
            dioType: DioExceptionType.connectionTimeout);
      };

      final container = _makeContainer(repo, cache);
      addTearDown(container.dispose);

      final initial = await container.read(tasksControllerProvider.future);
      final ctl = container.read(tasksControllerProvider.notifier);

      await ctl.toggle(initial.first);
      await ctl.toggle(container.read(tasksControllerProvider).valueOrNull!.first);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Three rapid toggles offline must coalesce into 1 pending action.
      expect(cache.pending.length, 1);

      // Now simulate server returning 404 (task deleted elsewhere) on syncPending.
      repo.onUpdate = (id, body) async {
        throw const ApiException('Not found', statusCode: 404);
      };
      await ctl.refresh();

      // Permanent 404 must be dropped instead of blocking the queue forever.
      expect(cache.pending, isEmpty);
      expect(container.read(taskSyncErrorProvider), 'Not found');
    });

    test('deleting an offline temp task cancels pending create without hitting server', () async {
      final repo = _FakeTaskRepo();
      final cache = _MemoryOfflineCache();

      repo.onCreate = (body) async {
        throw const ApiException('No connection',
            dioType: DioExceptionType.connectionError);
      };

      final container = _makeContainer(repo, cache);
      addTearDown(container.dispose);

      await container.read(tasksControllerProvider.future);
      final ctl = container.read(tasksControllerProvider.notifier);

      await ctl.add(const TasksPost(title: 'Temp Offline Task'));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final added = container
          .read(tasksControllerProvider)
          .valueOrNull!
          .firstWhere((t) => t.title == 'Temp Offline Task');
      expect(added.id, lessThan(0));
      expect(cache.pending.length, 1);

      await ctl.remove(added.id);
      expect(cache.pending, isEmpty);

      // Subsequent syncPending does NOT create the deleted task on the server.
      final beforeCount = repo.createCalls;
      await ctl.refresh();
      expect(repo.createCalls, beforeCount);
    });
  });
}
