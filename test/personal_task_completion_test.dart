import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:obsidian_todo/core/models/models.dart';
import 'package:obsidian_todo/core/network/api_exception.dart';
import 'package:obsidian_todo/core/storage/offline_cache.dart';
import 'package:obsidian_todo/core/theme/app_palette.dart';
import 'package:obsidian_todo/core/theme/app_theme.dart';
import 'package:obsidian_todo/core/theme/theme_controller.dart';
import 'package:obsidian_todo/features/analytics/presentation/analytics_providers.dart';
import 'package:obsidian_todo/features/auth/presentation/auth_controller.dart';
import 'package:obsidian_todo/features/groups/presentation/groups_providers.dart';
import 'package:obsidian_todo/features/tasks/data/task_repository.dart';
import 'package:obsidian_todo/features/tasks/presentation/task_detail_controller.dart';
import 'package:obsidian_todo/features/tasks/presentation/tasks_controller.dart';
import 'package:obsidian_todo/features/tasks/presentation/today_screen.dart';
import 'package:obsidian_todo/features/tasks/presentation/widgets/animated_check.dart';
import 'package:obsidian_todo/features/tasks/presentation/widgets/task_row.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeTaskRepository implements TaskRepository {
  FakeTaskRepository({List<Tasks>? initial})
      : tasks = List.of(initial ?? [const Tasks(id: 1, title: 'Task 1')]);

  List<Tasks> tasks;
  Object? errorToThrow;
  Completer<List<Tasks>>? listCompleter;
  int updateCalls = 0;
  TasksPost? lastUpdateBody;

  @override
  Future<List<Tasks>> list() async {
    if (listCompleter != null) {
      return listCompleter!.future;
    }
    return List.of(tasks);
  }

  @override
  Future<Tasks> get(int id) async =>
      tasks.firstWhere((t) => t.id == id);

  @override
  Future<List<SubtaskResponse>> subtasks(int taskId) async => const [];

  @override
  Future<Tasks?> update(int id, TasksPost body) async {
    updateCalls++;
    lastUpdateBody = body;
    if (errorToThrow != null) {
      throw errorToThrow!;
    }
    final idx = tasks.indexWhere((t) => t.id == id);
    if (idx >= 0) {
      final updated = tasks[idx].copyWith(
        title: body.title,
        isCompleted: body.isCompleted ?? tasks[idx].isCompleted,
      );
      tasks[idx] = updated;
      return updated;
    }
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakePersonalOfflineCache implements OfflineCache {
  List<Tasks> _tasks = [];
  List<Map<String, dynamic>> _pending = [];

  @override
  void setActiveUser(String? userId) {}

  @override
  List<Tasks> getTasks() => List.of(_tasks);

  @override
  Future<void> saveTasks(List<Tasks> list) async {
    _tasks = List.of(list);
  }

  @override
  List<Map<String, dynamic>> getPendingActions() => List.of(_pending);

  @override
  Future<void> savePendingActions(List<Map<String, dynamic>> actions) async {
    _pending = List.of(actions);
  }

  @override
  Future<void> addPendingAction(Map<String, dynamic> action) async {
    _pending.add(action);
  }

  @override
  Future<void> removePendingAction(String actionId) async {
    _pending.removeWhere((a) => a['action_id'] == actionId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ProviderContainer _makeContainer({
  required FakeTaskRepository repo,
  required FakePersonalOfflineCache cache,
  required SharedPreferences prefs,
}) {
  return ProviderContainer(
    overrides: [
      sharedPrefsProvider.overrideWithValue(prefs),
      currentUserProvider.overrideWith(
        (ref) => const UserPost(id: '1', email: 'test@test.com', name: 'Test'),
      ),
      taskRepositoryProvider.overrideWithValue(repo),
      offlineCacheProvider.overrideWithValue(cache),
      groupsControllerProvider.overrideWith(() => _EmptyGroupsController()),
    ],
  );
}

class _EmptyGroupsController extends GroupsController {
  @override
  Future<List<Group>> build() async => const [];
}

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  group('Personal Task completion', () {
    test('Complete and reopen persist across provider refresh and update stats',
        () async {
      final repo = FakeTaskRepository(
        initial: [const Tasks(id: 1, title: 'Pay rent', isCompleted: false)],
      );
      final cache = FakePersonalOfflineCache();
      final container = _makeContainer(repo: repo, cache: cache, prefs: prefs);
      addTearDown(container.dispose);

      final initial = await container.read(tasksControllerProvider.future);
      expect(initial.single.isCompleted, isFalse);

      // Complete
      await container.read(tasksControllerProvider.notifier).toggle(initial.single);
      expect(repo.updateCalls, 1);
      expect(repo.lastUpdateBody?.isCompleted, isTrue);
      expect(cache.getPendingActions(), isEmpty);
      expect(container.read(taskStatsProvider).done, 1);
      expect(
        container.read(analyticsProvider(AnalyticsRange.week)).completedTotal,
        1,
      );

      // Refresh from server -> stays completed
      await container.read(tasksControllerProvider.notifier).refresh();
      final afterRefresh = container.read(tasksControllerProvider).valueOrNull!;
      expect(afterRefresh.single.isCompleted, isTrue);

      // Reopen
      await container
          .read(tasksControllerProvider.notifier)
          .toggle(afterRefresh.single);
      expect(repo.updateCalls, 2);
      expect(repo.lastUpdateBody?.isCompleted, isFalse);

      await container.read(tasksControllerProvider.notifier).refresh();
      final afterReopen = container.read(tasksControllerProvider).valueOrNull!;
      expect(afterReopen.single.isCompleted, isFalse);
      expect(container.read(taskStatsProvider).done, 0);
    });

    test('Stale in-flight refresh does not overwrite newer toggle state',
        () async {
      final repo = FakeTaskRepository(
        initial: [const Tasks(id: 1, title: 'Stale test', isCompleted: false)],
      );
      final cache = FakePersonalOfflineCache();
      final container = _makeContainer(repo: repo, cache: cache, prefs: prefs);
      addTearDown(container.dispose);

      final initial = await container.read(tasksControllerProvider.future);

      // Start a slow refresh returning stale server state (isCompleted: false)
      final staleCompleter = Completer<List<Tasks>>();
      repo.listCompleter = staleCompleter;
      final refreshFuture =
          container.read(tasksControllerProvider.notifier).refresh();

      // User toggles task while refresh is still in flight
      await container.read(tasksControllerProvider.notifier).toggle(initial.single);
      expect(
        container.read(tasksControllerProvider).valueOrNull!.single.isCompleted,
        isTrue,
      );

      // Stale list() resolves with old state -> must NOT revert the newer toggle
      staleCompleter.complete([
        const Tasks(id: 1, title: 'Stale test', isCompleted: false),
      ]);
      repo.listCompleter = null;
      await refreshFuture;

      expect(
        container.read(tasksControllerProvider).valueOrNull!.single.isCompleted,
        isTrue,
      );
    });

    test('API failure rolls back optimistic completion and rethrows error',
        () async {
      final repo = FakeTaskRepository(
        initial: [const Tasks(id: 1, title: 'Fail task', isCompleted: false)],
      )..errorToThrow = const ApiException('Server error', statusCode: 500);
      final cache = FakePersonalOfflineCache();
      final container = _makeContainer(repo: repo, cache: cache, prefs: prefs);
      addTearDown(container.dispose);

      final initial = await container.read(tasksControllerProvider.future);

      await expectLater(
        () => container
            .read(tasksControllerProvider.notifier)
            .toggle(initial.single),
        throwsA(isA<ApiException>()),
      );

      final current = container.read(tasksControllerProvider).valueOrNull!;
      expect(current.single.isCompleted, isFalse);
      expect(cache.getPendingActions(), isEmpty);
      expect(container.read(taskStatsProvider).done, 0);
    });

    test('Offline/transient error keeps optimistic state and pending action',
        () async {
      final repo = FakeTaskRepository(
        initial: [const Tasks(id: 1, title: 'Offline task', isCompleted: false)],
      )..errorToThrow = const ApiException(
          'No connection',
          dioType: DioExceptionType.connectionError,
        );
      final cache = FakePersonalOfflineCache();
      final container = _makeContainer(repo: repo, cache: cache, prefs: prefs);
      addTearDown(container.dispose);

      final initial = await container.read(tasksControllerProvider.future);
      await container.read(tasksControllerProvider.notifier).toggle(initial.single);

      final current = container.read(tasksControllerProvider).valueOrNull!;
      expect(current.single.isCompleted, isTrue);
      expect(cache.getPendingActions().length, 1);

      // Restore network and syncPending -> persists on server and clears queue
      repo.errorToThrow = null;
      await container.read(tasksControllerProvider.notifier).syncPending();
      expect(cache.getPendingActions(), isEmpty);
      expect(repo.tasks.single.isCompleted, isTrue);
    });

    testWidgets('TodayScreen checkbox toggle updates UI and persists',
        (tester) async {
      final repo = FakeTaskRepository(
        initial: [const Tasks(id: 1, title: 'Widget task', isCompleted: false)],
      );
      final cache = FakePersonalOfflineCache();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            currentUserProvider.overrideWith(
              (ref) => const UserPost(id: '1', email: 'test@test.com', name: 'Test'),
            ),
            taskRepositoryProvider.overrideWithValue(repo),
            offlineCacheProvider.overrideWithValue(cache),
            groupsControllerProvider.overrideWith(() => _EmptyGroupsController()),
          ],
          child: MaterialApp(
            theme: AppTheme.build(AppThemeVariant.obsidianPulse),
            home: const TodayScreen(),
          ),
        ),
      );

      await tester.pumpAndSettle();

      expect(find.text('Widget task'), findsOneWidget);
      await tester.tap(find.byType(AnimatedCheck));
      await tester.pumpAndSettle();

      expect(repo.tasks.single.isCompleted, isTrue);
      expect(repo.updateCalls, 1);
    });

    testWidgets(
        'Overdue task can be completed, reopened, and preserves dueDate on TodayScreen',
        (tester) async {
      final yesterday = DateTime.now().subtract(const Duration(days: 1));
      final repo = FakeTaskRepository(
        initial: [
          Tasks(
            id: 2,
            title: 'Overdue report',
            isCompleted: false,
            dueDate: yesterday,
          ),
        ],
      );
      final cache = FakePersonalOfflineCache();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            currentUserProvider.overrideWith(
              (ref) =>
                  const UserPost(id: '1', email: 'test@test.com', name: 'Test'),
            ),
            taskRepositoryProvider.overrideWithValue(repo),
            offlineCacheProvider.overrideWithValue(cache),
            groupsControllerProvider.overrideWith(() => _EmptyGroupsController()),
          ],
          child: MaterialApp(
            theme: AppTheme.build(AppThemeVariant.obsidianPulse),
            home: const TodayScreen(),
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Overdue label is displayed initially
      expect(find.text('Overdue report'), findsOneWidget);
      expect(find.text('Overdue'), findsOneWidget);

      // Complete overdue task
      await tester.tap(find.byType(AnimatedCheck));
      await tester.pumpAndSettle();

      expect(repo.tasks.single.isCompleted, isTrue);
      expect(repo.tasks.single.dueDate, yesterday);
      expect(
        find.descendant(of: find.byType(TaskRow), matching: find.text('Done')),
        findsOneWidget,
      );
      expect(find.text('Overdue'), findsNothing);

      // Reopen overdue task
      await tester.tap(find.byType(AnimatedCheck));
      await tester.pumpAndSettle();

      expect(repo.tasks.single.isCompleted, isFalse);
      expect(repo.tasks.single.dueDate, yesterday);
      expect(find.text('Overdue'), findsOneWidget);
    });

    test('Overdue task completed via TaskDetailController persists across refresh',
        () async {
      final yesterday = DateTime.now().subtract(const Duration(days: 1));
      final repo = FakeTaskRepository(
        initial: [
          Tasks(
            id: 3,
            title: 'Detail overdue',
            isCompleted: false,
            dueDate: yesterday,
          ),
        ],
      );
      final cache = FakePersonalOfflineCache();
      final container = _makeContainer(repo: repo, cache: cache, prefs: prefs);
      addTearDown(container.dispose);

      await container.read(tasksControllerProvider.future);
      final detail = await container.read(taskDetailProvider(3).future);
      expect(detail.task.isCompleted, isFalse);

      await container.read(taskDetailProvider(3).notifier).toggleTask();

      expect(repo.tasks.single.isCompleted, isTrue);
      expect(
        container.read(taskDetailProvider(3)).valueOrNull!.task.isCompleted,
        isTrue,
      );
      expect(
        container.read(tasksControllerProvider).valueOrNull!.single.isCompleted,
        isTrue,
      );

      // Refresh provider -> stays completed
      await container.read(tasksControllerProvider.notifier).refresh();
      expect(
        container.read(tasksControllerProvider).valueOrNull!.single.isCompleted,
        isTrue,
      );
    });

    test('Overdue task rolls back and rethrows when API fails', () async {
      final yesterday = DateTime.now().subtract(const Duration(days: 1));
      final repo = FakeTaskRepository(
        initial: [
          Tasks(
            id: 4,
            title: 'Fail overdue',
            isCompleted: false,
            dueDate: yesterday,
          ),
        ],
      )..errorToThrow = const ApiException('Server error', statusCode: 500);
      final cache = FakePersonalOfflineCache();
      final container = _makeContainer(repo: repo, cache: cache, prefs: prefs);
      addTearDown(container.dispose);

      final initial = await container.read(tasksControllerProvider.future);
      await expectLater(
        () => container
            .read(tasksControllerProvider.notifier)
            .toggle(initial.single),
        throwsA(isA<ApiException>()),
      );

      final after = container.read(tasksControllerProvider).valueOrNull!.single;
      expect(after.isCompleted, isFalse);
      expect(after.dueDate, yesterday);
    });
  });
}
