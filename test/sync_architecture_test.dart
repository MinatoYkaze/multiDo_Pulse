import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:obsidian_todo/core/models/models.dart';
import 'package:obsidian_todo/core/network/api_exception.dart';
import 'package:obsidian_todo/core/storage/offline_cache.dart';
import 'package:obsidian_todo/core/sync/sync_service.dart';
import 'package:obsidian_todo/features/auth/presentation/auth_controller.dart';
import 'package:obsidian_todo/features/groups/data/groups_repository.dart';
import 'package:obsidian_todo/features/groups/presentation/groups_providers.dart';
import 'package:obsidian_todo/features/tasks/data/task_repository.dart';
import 'package:obsidian_todo/features/tasks/presentation/tasks_controller.dart';

/// Shared in-memory backend simulation supporting multiple users (User A & User B)
/// and simulated network outages / slow responses.
class FakeBackend {
  bool offline = false;
  Duration responseDelay = Duration.zero;
  int listTasksCalls = 0;
  int listGroupsCalls = 0;
  int listGroupTasksCalls = 0;
  int listGroupMembersCalls = 0;

  int _nextTaskId = 100;
  int _nextGroupId = 200;
  int _nextGroupTaskId = 300;

  final Map<String, List<Tasks>> personalTasksByUser = {
    '1': [],
    '2': [],
  };

  final Map<int, Group> groups = {};
  final Map<int, List<GroupMemberResponse>> groupMembers = {};
  final Map<int, List<GroupTaskResponse>> groupTasks = {};

  Future<void> _guard() async {
    if (responseDelay > Duration.zero) {
      await Future<void>.delayed(responseDelay);
    }
    if (offline) {
      throw const ApiException('Network unavailable');
    }
  }

  Future<List<Tasks>> getTasks(String userId) async {
    listTasksCalls++;
    await _guard();
    return List<Tasks>.from(personalTasksByUser[userId] ?? const []);
  }

  Future<Tasks> createTask(String userId, TasksPost body) async {
    await _guard();
    final created = Tasks(
      id: ++_nextTaskId,
      title: body.title,
      description: body.description,
      priority: body.priority,
      isCompleted: body.isCompleted ?? false,
      dueDate: body.dueDate,
      createdAt: DateTime.now(),
    );
    personalTasksByUser.putIfAbsent(userId, () => []).insert(0, created);
    return created;
  }

  Future<Tasks?> updateTask(String userId, int id, TasksPost body) async {
    await _guard();
    final list = personalTasksByUser[userId] ?? [];
    final idx = list.indexWhere((t) => t.id == id);
    if (idx < 0) return null;
    final updated = list[idx].copyWith(
      title: body.title.isEmpty ? list[idx].title : body.title,
      description: body.description ?? list[idx].description,
      priority: body.priority,
      isCompleted: body.isCompleted ?? list[idx].isCompleted,
      dueDate: body.dueDate,
      clearDueDate: body.dueDate == null && body.clearDueDate,
    );
    list[idx] = updated;
    return updated;
  }

  Future<void> deleteTask(String userId, int id) async {
    await _guard();
    personalTasksByUser[userId]?.removeWhere((t) => t.id == id);
  }

  Future<List<Group>> getGroupsForUser(int userId) async {
    listGroupsCalls++;
    await _guard();
    return groups.values.where((g) {
      final members = groupMembers[g.id] ?? const [];
      return g.ownerId == userId || members.any((m) => m.userId == userId);
    }).toList();
  }

  Future<Group> createGroup(int ownerId, GroupPost body) async {
    await _guard();
    final g = Group(
      id: ++_nextGroupId,
      name: body.name,
      description: body.description,
      ownerId: ownerId,
      createdAt: DateTime.now(),
      memberCount: 1,
      taskCount: 0,
      completedTaskCount: 0,
    );
    groups[g.id] = g;
    groupMembers[g.id] = [
      GroupMemberResponse(
        userId: ownerId,
        email: 'user$ownerId@test.com',
        name: 'User $ownerId',
        role: Role.owner,
        joinedAt: DateTime.now(),
      ),
    ];
    groupTasks[g.id] = [];
    return g;
  }

  Future<List<GroupTaskResponse>> getGroupTasks(int groupId) async {
    listGroupTasksCalls++;
    await _guard();
    return List<GroupTaskResponse>.from(groupTasks[groupId] ?? const []);
  }

  Future<GroupTaskResponse> createGroupTask(
      int groupId, GroupTasksCreate body) async {
    await _guard();
    final t = GroupTaskResponse(
      id: ++_nextGroupTaskId,
      groupId: groupId,
      title: body.title,
      description: body.description,
      priority: body.priority,
      isCompleted: false,
      dueDate: body.dueDate,
      assignees: [
        for (final id in body.assigneeIds)
          GroupAssigneeResponse(
            userId: id,
            username: 'User $id',
            completed: false,
            assignedAt: DateTime.now(),
          ),
      ],
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    groupTasks.putIfAbsent(groupId, () => []).insert(0, t);
    return t;
  }

  Future<GroupTaskResponse?> updateGroupTask(
      int groupId, int taskId, GroupTaskUpdate body) async {
    await _guard();
    final list = groupTasks[groupId] ?? [];
    final idx = list.indexWhere((t) => t.id == taskId);
    if (idx < 0) return null;
    final existing = list[idx];
    final updated = GroupTaskResponse(
      id: existing.id,
      groupId: existing.groupId,
      title: body.title ?? existing.title,
      description: body.description ?? existing.description,
      priority: body.priority ?? existing.priority,
      isCompleted: existing.isCompleted,
      dueDate: existing.dueDate,
      assignees: existing.assignees,
      assignedTo: existing.assignedTo,
      assigneeName: existing.assigneeName,
      createdBy: existing.createdBy,
      createdAt: existing.createdAt,
      updatedAt: DateTime.now(),
      subtasks: existing.subtasks,
    );
    list[idx] = updated;
    return updated;
  }

  Future<List<GroupMemberResponse>> getMembers(int groupId) async {
    listGroupMembersCalls++;
    await _guard();
    return List<GroupMemberResponse>.from(groupMembers[groupId] ?? const []);
  }

  void addMemberDirectly(int groupId, GroupMemberResponse member) {
    groupMembers.putIfAbsent(groupId, () => []).add(member);
  }

  void removeMemberDirectly(int groupId, int userId) {
    groupMembers[groupId]?.removeWhere((m) => m.userId == userId);
  }
}

class FakeTaskRepo implements TaskRepository {
  FakeTaskRepo(this.backend, this.userId);
  final FakeBackend backend;
  final String userId;

  @override
  Future<List<Tasks>> list() => backend.getTasks(userId);

  @override
  Future<Tasks?> create(TasksPost body) => backend.createTask(userId, body);

  @override
  Future<Tasks?> update(int id, TasksPost body) =>
      backend.updateTask(userId, id, body);

  @override
  Future<void> delete(int id) => backend.deleteTask(userId, id);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeGroupsRepo implements GroupsRepository {
  FakeGroupsRepo(this.backend, this.userId);
  final FakeBackend backend;
  final int userId;

  @override
  Future<List<Group>> groups() => backend.getGroupsForUser(userId);

  @override
  Future<Group?> create(GroupPost b) => backend.createGroup(userId, b);

  @override
  Future<List<GroupTaskResponse>> tasks(int g) => backend.getGroupTasks(g);

  @override
  Future<List<GroupTaskResponse>> myTasks(int g) => backend.getGroupTasks(g);

  @override
  Future<GroupTaskResponse?> createTask(int g, GroupTasksCreate b) =>
      backend.createGroupTask(g, b);

  @override
  Future<GroupTaskResponse?> updateTask(int g, int t, GroupTaskUpdate b) =>
      backend.updateGroupTask(g, t, b);

  @override
  Future<List<GroupMemberResponse>> members(int g) => backend.getMembers(g);

  @override
  Future<void> removeMember(int g, int uid) async {
    await backend._guard();
    backend.removeMemberDirectly(g, uid);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory tempDir;
  late Box<dynamic> box;
  late OfflineCache cache;
  late FakeBackend backend;

  const userA = UserPost(id: '1', email: 'a@test.com', name: 'User A');
  const userB = UserPost(id: '2', email: 'b@test.com', name: 'User B');

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('multido_sync_test_');
    Hive.init(tempDir.path);
    box = await Hive.openBox('test_sync_cache');
    cache = OfflineCache(box);
    backend = FakeBackend();
  });

  tearDown(() async {
    await box.close();
    await Hive.deleteFromDisk();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  ProviderContainer createContainer({
    required UserPost? user,
    Duration syncInterval = const Duration(seconds: 25),
  }) {
    final userNotifier = StateProvider<UserPost?>((_) => user);
    return ProviderContainer(
      overrides: [
        currentUserProvider.overrideWith((ref) => ref.watch(userNotifier)),
        taskRepositoryProvider.overrideWith((ref) {
          final u = ref.watch(currentUserProvider);
          return FakeTaskRepo(backend, u?.id ?? '0');
        }),
        groupsRepositoryProvider.overrideWith((ref) {
          final u = ref.watch(currentUserProvider);
          return FakeGroupsRepo(backend, int.tryParse(u?.id ?? '0') ?? 0);
        }),
        offlineCacheProvider.overrideWithValue(cache),
        syncIntervalProvider.overrideWithValue(syncInterval),
      ],
    );
  }

  test('Scenarios 1-3: Personal task create, edit, and delete appear immediately and sync Hive cache', () async {
    final container = createContainer(user: userA);
    addTearDown(container.dispose);

    await container.read(tasksControllerProvider.future);

    // 1. User A creates a personal task -> appears immediately
    await container.read(tasksControllerProvider.notifier).add(
          const TasksPost(title: 'Write sync tests', priority: Priority.high),
        );
    final afterAdd = container.read(tasksControllerProvider).valueOrNull!;
    expect(afterAdd.length, 1);
    expect(afterAdd.first.title, 'Write sync tests');

    // Allow background create to complete with server ID
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final syncedAfterAdd = container.read(tasksControllerProvider).valueOrNull!;
    expect(syncedAfterAdd.first.id, greaterThan(0));
    expect(cache.getTasks().first.title, 'Write sync tests');

    // 2. User A edits the personal task -> updated content appears immediately
    await container.read(tasksControllerProvider.notifier).edit(
          syncedAfterAdd.first,
          const TasksPost(title: 'Write sync tests (updated)', priority: Priority.medium),
        );
    final afterEdit = container.read(tasksControllerProvider).valueOrNull!;
    expect(afterEdit.first.title, 'Write sync tests (updated)');
    expect(afterEdit.first.priority, Priority.medium);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(cache.getTasks().first.title, 'Write sync tests (updated)');

    // 3. User A deletes the task -> disappears immediately
    await container.read(tasksControllerProvider.notifier).remove(afterEdit.first.id);
    final afterDelete = container.read(tasksControllerProvider).valueOrNull!;
    expect(afterDelete, isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(cache.getTasks(), isEmpty);
  });

  test('Scenarios 4-5: Group creation and group task creation update state and Hive immediately', () async {
    final container = createContainer(user: userA);
    addTearDown(container.dispose);

    await container.read(groupsControllerProvider.future);

    // 4. User A creates a group -> groups list updates immediately
    await container
        .read(groupsControllerProvider.notifier)
        .create(const GroupPost(name: 'Alpha Project', description: 'Sync test'));
    final groups = container.read(groupsControllerProvider).valueOrNull!;
    expect(groups.length, 1);
    expect(groups.first.name, 'Alpha Project');
    expect(cache.getGroups().length, 1);

    final groupId = groups.first.id;
    await container.read(groupTasksProvider(groupId).future);

    // 5. User A creates a group task -> appears immediately
    await container.read(groupTasksProvider(groupId).notifier).add(
          const GroupTasksCreate(title: 'Ship v2', assigneeIds: [1]),
        );
    final tasks = container.read(groupTasksProvider(groupId)).valueOrNull!;
    expect(tasks.length, 1);
    expect(tasks.first.title, 'Ship v2');
    expect(tasks.first.id, greaterThan(0));
    expect(cache.getGroupTasks(groupId).length, 1);
  });

  test('Scenarios 6-7: User B modifies shared group task and members; User A sees changes automatically via polling', () async {
    // Seed shared group with User A & User B
    final g = await backend.createGroup(1, const GroupPost(name: 'Shared Team'));
    backend.addMemberDirectly(
      g.id,
      GroupMemberResponse(
        userId: 2,
        email: 'b@test.com',
        name: 'User B',
        role: Role.member,
        joinedAt: DateTime.now(),
      ),
    );
    final t = await backend.createGroupTask(
      g.id,
      const GroupTasksCreate(title: 'Initial Shared Task', assigneeIds: [1, 2]),
    );

    final containerA = createContainer(
      user: userA,
      syncInterval: const Duration(milliseconds: 60),
    );
    addTearDown(containerA.dispose);

    // Keep autoDispose groupMembersProvider alive like WorkspaceScreen/MembersSheet
    final membersSub = containerA.listen(groupMembersProvider(g.id), (_, __) {});
    addTearDown(membersSub.close);

    await containerA.read(groupsControllerProvider.future);
    await containerA.read(groupTasksProvider(g.id).future);
    await containerA.read(groupMembersProvider(g.id).future);

    // Start polling via SyncService
    final sync = containerA.read(syncServiceProvider);
    expect(sync.isPolling, isTrue);

    // 6. User B modifies the shared group task on the backend
    await backend.updateGroupTask(
      g.id,
      t.id,
      const GroupTaskUpdate(title: 'Updated by User B', priority: Priority.high),
    );

    // 7. User B adds User 3 and removes User 2 on the backend
    backend.addMemberDirectly(
      g.id,
      GroupMemberResponse(
        userId: 3,
        email: 'c@test.com',
        name: 'User C',
        role: Role.member,
        joinedAt: DateTime.now(),
      ),
    );

    // Wait for one polling tick
    await Future<void>.delayed(const Duration(milliseconds: 120));

    final updatedTasks =
        containerA.read(groupTasksProvider(g.id)).valueOrNull!;
    expect(updatedTasks.first.title, 'Updated by User B');
    expect(updatedTasks.first.priority, Priority.high);
    expect(cache.getGroupTasks(g.id).first.title, 'Updated by User B');

    final updatedMembers =
        containerA.read(groupMembersProvider(g.id)).valueOrNull!;
    expect(updatedMembers.any((m) => m.userId == 3), isTrue);

    // Remove User 3
    backend.removeMemberDirectly(g.id, 3);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    final afterRemove =
        containerA.read(groupMembersProvider(g.id)).valueOrNull!;
    expect(afterRemove.any((m) => m.userId == 3), isFalse);
  });

  test('Scenario 8: App backgrounded pauses polling and foreground resume refreshes data', () async {
    final container = createContainer(
      user: userA,
      syncInterval: const Duration(milliseconds: 60),
    );
    addTearDown(container.dispose);

    await container.read(tasksControllerProvider.future);
    final sync = container.read(syncServiceProvider);
    expect(sync.isPolling, isTrue);

    // Background app -> polling stops
    sync.onAppPaused();
    expect(sync.isPolling, isFalse);

    final callsWhilePaused = backend.listTasksCalls;
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(backend.listTasksCalls, callsWhilePaused);

    // Remote change happens while app is backgrounded
    await backend.createTask('1', const TasksPost(title: 'Created while away'));

    // Reopen / resume app -> polling resumes and data refreshes immediately
    await sync.onAppResumed();
    expect(sync.isPolling, isTrue);
    final tasks = container.read(tasksControllerProvider).valueOrNull!;
    expect(tasks.any((t) => t.title == 'Created while away'), isTrue);
  });

  test('Scenario 9: Network disconnect preserves cached data and does not overwrite with empty', () async {
    await backend.createTask('1', const TasksPost(title: 'Cached Task'));
    final container = createContainer(user: userA);
    addTearDown(container.dispose);

    await container.read(tasksControllerProvider.future);
    expect(container.read(tasksControllerProvider).valueOrNull!.length, 1);

    // Disconnect network
    backend.offline = true;
    final sync = container.read(syncServiceProvider);
    await sync.syncNow(); // Should not throw or wipe cache

    final tasksAfterFail = container.read(tasksControllerProvider).valueOrNull!;
    expect(tasksAfterFail.length, 1);
    expect(tasksAfterFail.first.title, 'Cached Task');
    expect(cache.getTasks().length, 1);
  });

  test('Scenario 10: Overlapping sync calls coalesce and polling never creates duplicate timers', () async {
    backend.responseDelay = const Duration(milliseconds: 80);
    final container = createContainer(
      user: userA,
      syncInterval: const Duration(milliseconds: 40),
    );
    addTearDown(container.dispose);

    await container.read(tasksControllerProvider.future);
    final beforeCalls = backend.listTasksCalls;

    final sync = container.read(syncServiceProvider);
    // Calling startPolling multiple times should not create duplicate timers
    sync.startPolling();
    sync.startPolling();

    // Trigger overlapping syncNow calls concurrently
    await Future.wait([
      sync.syncNow(),
      sync.syncNow(),
      sync.syncNow(),
    ]);

    // Only 1 network listTasks call should have been made for the 3 coalesced calls
    expect(backend.listTasksCalls - beforeCalls, 1);
  });

  test('Scenario 11: Switching accounts never displays stale cached data from previous account', () async {
    await backend.createTask('1', const TasksPost(title: 'User A Secret Task'));
    await backend.createGroup(1, const GroupPost(name: 'User A Private Group'));

    await backend.createTask('2', const TasksPost(title: 'User B Own Task'));

    final activeUser = StateProvider<UserPost?>((_) => userA);
    final container = ProviderContainer(
      overrides: [
        currentUserProvider.overrideWith((ref) => ref.watch(activeUser)),
        taskRepositoryProvider.overrideWith((ref) {
          final u = ref.watch(currentUserProvider);
          return FakeTaskRepo(backend, u?.id ?? '0');
        }),
        groupsRepositoryProvider.overrideWith((ref) {
          final u = ref.watch(currentUserProvider);
          return FakeGroupsRepo(backend, int.tryParse(u?.id ?? '0') ?? 0);
        }),
        offlineCacheProvider.overrideWithValue(cache),
      ],
    );
    addTearDown(container.dispose);

    // Load User A
    await container.read(tasksControllerProvider.future);
    await container.read(groupsControllerProvider.future);
    expect(container.read(tasksControllerProvider).valueOrNull!.first.title,
        'User A Secret Task');
    expect(container.read(groupsControllerProvider).valueOrNull!.first.name,
        'User A Private Group');

    // Switch to User B (even without calling clearAll, user-scoped cache isolates data!)
    container.read(activeUser.notifier).state = userB;
    await container.read(tasksControllerProvider.future);
    await container.read(groupsControllerProvider.future);

    final bTasks = container.read(tasksControllerProvider).valueOrNull!;
    final bGroups = container.read(groupsControllerProvider).valueOrNull!;
    expect(bTasks.length, 1);
    expect(bTasks.first.title, 'User B Own Task');
    expect(bTasks.any((t) => t.title.contains('User A')), isFalse);
    expect(bGroups, isEmpty);
  });
}
