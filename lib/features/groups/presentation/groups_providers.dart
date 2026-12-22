import 'dart:async';
import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/models/models.dart';
import '../../../core/storage/offline_cache.dart';
import '../../../core/theme/theme_controller.dart';
import '../../analytics/data/activity_log.dart';
import '../../auth/presentation/auth_controller.dart';
import '../data/groups_repository.dart';
import '../domain/group_permission_policy.dart';

// ═════════════════════════ groups list ═════════════════════════

class GroupsController extends AsyncNotifier<List<Group>> {
  GroupsRepository get _repo => ref.read(groupsRepositoryProvider);
  OfflineCache get _cache => ref.read(offlineCacheProvider);
  List<Group> get _cur => state.valueOrNull ?? const [];

  @override
  Future<List<Group>> build() async {
    final uid = ref.watch(currentUserProvider.select((u) => u?.id ?? u?.email));
    if (uid == null) return const <Group>[];
    try {
      _cache.setActiveUser(uid);
    } catch (_) {}

    final cached = _cache.getGroups();
    if (cached.isNotEmpty) {
      state = AsyncData(cached);
    }
    try {
      final fresh = await _repo.groups();
      await _cache.saveGroups(fresh);
      return fresh;
    } catch (e) {
      if (cached.isNotEmpty) return state.valueOrNull ?? cached;
      rethrow;
    }
  }

  Future<void> reload({bool silent = false}) async {
    try {
      final fresh = await _repo.groups();
      state = AsyncData(fresh);
      await _cache.saveGroups(fresh);
    } catch (e, s) {
      if (!silent && !state.hasValue) state = AsyncError(e, s);
    }
  }

  Future<void> create(GroupPost b) async {
    final g = await _repo.create(b);
    if (g == null) {
      await reload();
    } else {
      final next = [g, ..._cur];
      state = AsyncData(next);
      await _cache.saveGroups(next);
    }
  }

  Future<void> edit(Group g, UpdateGroup b) async {
    final old = _cur;
    final updated = [
      for (final x in old)
        x.id == g.id
            ? Group(
                id: x.id,
                name: b.name ?? x.name,
                description: b.description ?? x.description,
                ownerId: x.ownerId,
                createdAt: x.createdAt,
                memberCount: x.memberCount,
                taskCount: x.taskCount,
                completedTaskCount: x.completedTaskCount)
            : x
    ];
    state = AsyncData(updated);
    await _cache.saveGroups(updated);
    try {
      final saved = await _repo.update(g.id, b);
      if (saved != null) {
        final cur = state.valueOrNull ?? updated;
        final synced = [
          for (final x in cur) x.id == g.id ? saved : x,
        ];
        state = AsyncData(synced);
        await _cache.saveGroups(synced);
      }
      ref.invalidate(groupDetailProvider(g.id));
    } catch (_) {
      state = AsyncData(old);
      await _cache.saveGroups(old);
      rethrow;
    }
  }

  /// Deletes on the server first, then drops it locally.
  Future<void> remove(int id) async {
    await _repo.delete(id);
    final updated = _cur.where((g) => g.id != id).toList();
    state = AsyncData(updated);
    await _cache.saveGroups(updated);
    await _cache.clearGroupTasks(id);
    ref.invalidate(groupTasksProvider(id));
    ref.invalidate(myGroupTasksProvider(id));
    ref.invalidate(groupMembersProvider(id));
    ref.invalidate(groupDetailProvider(id));
  }

  void dropLocal(int id) {
    final updated = _cur.where((g) => g.id != id).toList();
    state = AsyncData(updated);
    _cache.saveGroups(updated);
    _cache.clearGroupTasks(id);
  }
}

final groupsControllerProvider =
    AsyncNotifierProvider<GroupsController, List<Group>>(GroupsController.new);

enum GroupFilter { all, active, completed }

final groupFilterProvider = StateProvider<GroupFilter>((_) => GroupFilter.all);

/// Single group (uses the list cache, falls back to GET /groups/{id}).
final groupDetailProvider =
    FutureProvider.autoDispose.family<Group, int>((ref, id) async {
  final cached = ref
      .watch(groupsControllerProvider)
      .valueOrNull
      ?.firstWhereOrNull((g) => g.id == id);
  if (cached != null) return cached;
  return ref.read(groupsRepositoryProvider).group(id);
});

/// Pin state is local-only (the API has no pin field), persisted in prefs.
class PinnedGroups extends Notifier<Set<int>> {
  static const _k = 'pinned_groups';
  @override
  Set<int> build() => (ref.read(sharedPrefsProvider).getStringList(_k) ?? const [])
      .map(int.tryParse)
      .whereType<int>()
      .toSet();

  void toggle(int id) {
    final next = {...state};
    next.contains(id) ? next.remove(id) : next.add(id);
    state = next;
    ref
        .read(sharedPrefsProvider)
        .setStringList(_k, next.map((e) => e.toString()).toList());
  }
}

final pinnedGroupsProvider =
    NotifierProvider<PinnedGroups, Set<int>>(PinnedGroups.new);

// ═════════════════════════ group tasks ═════════════════════════

class GroupTasksController
    extends FamilyAsyncNotifier<List<GroupTaskResponse>, int> {
  GroupsRepository get _repo => ref.read(groupsRepositoryProvider);
  OfflineCache get _cache => ref.read(offlineCacheProvider);
  List<GroupTaskResponse> get _cur => state.valueOrNull ?? const [];
  DateTime lastSync = DateTime.now();

  @override
  Future<List<GroupTaskResponse>> build(int arg) async {
    final uid = ref.watch(currentUserProvider.select((u) => u?.id ?? u?.email));
    if (uid == null) return const <GroupTaskResponse>[];
    try {
      _cache.setActiveUser(uid);
    } catch (_) {}

    final cached = _cache.getGroupTasks(arg);
    if (cached.isNotEmpty) {
      state = AsyncData(cached);
    }
    try {
      final r = await _repo.tasks(arg);
      lastSync = DateTime.now();
      await _cache.saveGroupTasks(arg, r);
      return r;
    } catch (e) {
      if (cached.isNotEmpty) return state.valueOrNull ?? cached;
      rethrow;
    }
  }

  void _refreshMine() => ref.invalidate(myGroupTasksProvider(arg));

  void _syncGroupsSummary() {
    if (ref.exists(groupsControllerProvider)) {
      unawaited(ref.read(groupsControllerProvider.notifier).reload(silent: true));
    }
  }

  Future<void> reload({bool silent = false}) async {
    try {
      final fresh = await _repo.tasks(arg);
      state = AsyncData(fresh);
      lastSync = DateTime.now();
      await _cache.saveGroupTasks(arg, fresh);
      _refreshMine();
    } catch (e, s) {
      if (!silent && !state.hasValue) state = AsyncError(e, s);
    }
  }

  void _patch(GroupTaskResponse t) {
    final updated = [for (final x in _cur) x.id == t.id ? t : x];
    state = AsyncData(updated);
    _cache.saveGroupTasks(arg, updated);
  }

  void patchTask(GroupTaskResponse t) => _patch(t);

  Future<void> add(GroupTasksCreate b) async {
    final old = _cur;
    final members = ref.read(groupMembersProvider(arg)).valueOrNull ?? const [];
    final memberMap = {for (final m in members) m.userId: m};
    final optimisticAssignees = [
      for (final id in b.assigneeIds)
        GroupAssigneeResponse(
          userId: id,
          username: memberMap[id]?.displayName ?? 'User $id',
          completed: false,
          assignedAt: DateTime.now(),
        ),
    ];
    final tempId = -DateTime.now().millisecondsSinceEpoch;
    final local = GroupTaskResponse(
      id: tempId,
      groupId: arg,
      title: b.title,
      description: b.description,
      priority: b.priority,
      isCompleted: false,
      dueDate: b.dueDate,
      assignees: optimisticAssignees,
      assignedTo: b.assigneeIds.firstOrNull,
      assigneeName: optimisticAssignees.firstOrNull?.username,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    final next = [local, ...old];
    state = AsyncData(next);
    await _cache.saveGroupTasks(arg, next);
    _refreshMine();

    try {
      final t = await _repo.createTask(arg, b);
      if (t != null) {
        final cur = state.valueOrNull ?? next;
        final replaced = cur.map((x) => x.id == tempId ? t : x).toList();
        state = AsyncData(replaced);
        await _cache.saveGroupTasks(arg, replaced);
        _refreshMine();
      }
      _syncGroupsSummary();
    } catch (_) {
      state = AsyncData(old);
      await _cache.saveGroupTasks(arg, old);
      _refreshMine();
      rethrow;
    }
  }

  /// Toggles the current user's own assignment completion via
  /// `PATCH /groups/{group_id}/tasks/{task_id}/my-assignment`.
  /// The backend computes the parent task's `completed` state.
  Future<void> toggleMyAssignment(GroupTaskResponse t) async {
    final myId = ref.read(myUserIdProvider);
    final mine = t.assignmentFor(myId);
    if (mine == null) return;
    final nextCompleted = !mine.completed;
    final updatedAssignees = [
      for (final a in t.assignees)
        a.userId == myId ? a.copyWith(completed: nextCompleted) : a,
    ];
    final optimisticAllDone =
        updatedAssignees.isNotEmpty && updatedAssignees.every((a) => a.completed);
    final optimistic = t.copyWith(
      assignees: updatedAssignees,
      isCompleted: optimisticAllDone,
    );
    _patch(optimistic);
    try {
      final log = ref.read(activityLogProvider.notifier);
      nextCompleted
          ? log.logDone('g:$arg:${t.id}')
          : log.undo('g:$arg:${t.id}');
    } catch (_) {}
    if (t.id < 0) return;
    try {
      final saved = await _repo.updateMyAssignment(arg, t.id, nextCompleted);
      if (saved != null) {
        _patch(saved.copyWith(subtasks: saved.subtasks.isEmpty ? t.subtasks : saved.subtasks));
      }
      _refreshMine();
      _syncGroupsSummary();
    } catch (_) {
      _patch(t);
      _refreshMine();
      rethrow;
    }
  }

  Future<void> edit(GroupTaskResponse t, GroupTaskUpdate b) async {
    final members = ref.read(groupMembersProvider(arg)).valueOrNull ?? const [];
    final memberMap = {for (final m in members) m.userId: m};
    final existingMap = {for (final a in t.assignees) a.userId: a};
    final nextAssignees = b.assigneeIds == null
        ? t.assignees
        : [
            for (final id in b.assigneeIds!)
              existingMap[id] ??
                  GroupAssigneeResponse(
                    userId: id,
                    username: memberMap[id]?.displayName ?? 'User $id',
                    completed: false,
                    assignedAt: DateTime.now(),
                  ),
          ];
    final applied = GroupTaskResponse(
      id: t.id,
      groupId: t.groupId,
      title: b.title ?? t.title,
      description: b.description ?? t.description,
      priority: b.priority ?? t.priority,
      isCompleted: nextAssignees.isNotEmpty &&
          nextAssignees.every((a) => a.completed),
      dueDate: b.dueDate ?? t.dueDate,
      assignees: nextAssignees,
      assignedTo: nextAssignees.firstOrNull?.userId ?? t.assignedTo,
      assigneeName: nextAssignees.firstOrNull?.username ?? t.assigneeName,
      createdBy: t.createdBy,
      createdAt: t.createdAt,
      updatedAt: DateTime.now(),
      subtasks: t.subtasks,
    );
    _patch(applied);
    try {
      final server = await _repo.updateTask(arg, t.id, b);
      if (server != null) {
        _patch(server.copyWith(subtasks: server.subtasks.isEmpty ? t.subtasks : server.subtasks));
      }
      _refreshMine();
    } catch (_) {
      _patch(t);
      rethrow;
    }
  }

  Future<void> remove(GroupTaskResponse t) async {
    final old = _cur;
    final updated = old.where((x) => x.id != t.id).toList();
    state = AsyncData(updated);
    await _cache.saveGroupTasks(arg, updated);
    _refreshMine();
    if (t.id < 0) return;
    try {
      await _repo.deleteTask(arg, t.id);
      _syncGroupsSummary();
    } catch (_) {
      state = AsyncData(old);
      await _cache.saveGroupTasks(arg, old);
      _refreshMine();
      rethrow;
    }
  }
}

final groupTasksProvider = AsyncNotifierProvider.family<GroupTasksController,
    List<GroupTaskResponse>, int>(GroupTasksController.new);

/// GET /groups/{id}/my-tasks
class MyGroupTasksController
    extends AutoDisposeFamilyAsyncNotifier<List<GroupTaskResponse>, int> {
  GroupsRepository get _repo => ref.read(groupsRepositoryProvider);
  List<GroupTaskResponse> get _cur => state.valueOrNull ?? const [];

  @override
  Future<List<GroupTaskResponse>> build(int arg) async {
    final uid = ref.watch(currentUserProvider.select((u) => u?.id ?? u?.email));
    if (uid == null) return const <GroupTaskResponse>[];
    return _repo.myTasks(arg);
  }

  Future<void> reload({bool silent = false}) async {
    try {
      state = AsyncData(await _repo.myTasks(arg));
    } catch (e, s) {
      if (!silent && !state.hasValue) state = AsyncError(e, s);
    }
  }

  void patchTask(GroupTaskResponse t) {
    if (!state.hasValue) return;
    state = AsyncData([for (final x in _cur) x.id == t.id ? t : x]);
  }

  Future<void> toggleMyAssignment(GroupTaskResponse t) async {
    final myId = ref.read(myUserIdProvider);
    final mine = t.assignmentFor(myId);
    if (mine == null) return;
    final nextCompleted = !mine.completed;
    final updatedAssignees = [
      for (final a in t.assignees)
        a.userId == myId ? a.copyWith(completed: nextCompleted) : a,
    ];
    final optimisticAllDone =
        updatedAssignees.isNotEmpty && updatedAssignees.every((a) => a.completed);
    final optimistic = t.copyWith(
      assignees: updatedAssignees,
      isCompleted: optimisticAllDone,
    );
    patchTask(optimistic);
    try {
      final log = ref.read(activityLogProvider.notifier);
      nextCompleted
          ? log.logDone('g:$arg:${t.id}')
          : log.undo('g:$arg:${t.id}');
    } catch (_) {}
    if (t.id < 0) return;
    try {
      final saved = await _repo.updateMyAssignment(arg, t.id, nextCompleted);
      if (saved != null) {
        final merged = saved.copyWith(subtasks: t.subtasks);
        patchTask(merged);
        if (ref.exists(groupTasksProvider(arg))) {
          ref.read(groupTasksProvider(arg).notifier).patchTask(merged);
        }
      }
    } catch (_) {
      patchTask(t);
      rethrow;
    }
  }
}

final myGroupTasksProvider = AsyncNotifierProvider.autoDispose
    .family<MyGroupTasksController, List<GroupTaskResponse>, int>(
        MyGroupTasksController.new);

class GroupStats {
  const GroupStats(this.total, this.done, this.critical);
  final int total, done, critical;
  int get pending => total - done;
  double get progress => total == 0 ? 0 : done / total;
  int get percent => (progress * 100).round();
  bool get complete => total > 0 && done == total;

  factory GroupStats.of(List<GroupTaskResponse> l) => GroupStats(
        l.length,
        l.where((t) => t.isCompleted).length,
        l.where((t) => !t.isCompleted && t.priority == Priority.high).length,
      );
}

/// null while the group's tasks are still loading / failed.
final groupStatsProvider = Provider.family<GroupStats?, int>((ref, id) {
  final l = ref.watch(groupTasksProvider(id)).valueOrNull;
  return l == null ? null : GroupStats.of(l);
});

// ═════════════════════════ subtasks ═════════════════════════

typedef GroupTaskKey = ({int groupId, int taskId});

class GroupSubtasksController extends AutoDisposeFamilyAsyncNotifier<
    List<GroupSubtaskResponse>, GroupTaskKey> {
  GroupsRepository get _repo => ref.read(groupsRepositoryProvider);
  List<GroupSubtaskResponse> get _cur => state.valueOrNull ?? const [];

  @override
  Future<List<GroupSubtaskResponse>> build(GroupTaskKey arg) async {
    final subs = await _repo.subtasks(arg.groupId, arg.taskId);
    _syncParent(subs);
    return subs;
  }

  void _syncParent(List<GroupSubtaskResponse> subs) {
    try {
      if (ref.exists(groupTasksProvider(arg.groupId))) {
        final tasks = ref.read(groupTasksProvider(arg.groupId)).valueOrNull;
        final t = tasks?.firstWhereOrNull((x) => x.id == arg.taskId);
        if (t != null) {
          ref
              .read(groupTasksProvider(arg.groupId).notifier)
              .patchTask(t.copyWith(subtasks: subs));
        }
      }
      if (ref.exists(myGroupTasksProvider(arg.groupId))) {
        final myTasks = ref.read(myGroupTasksProvider(arg.groupId)).valueOrNull;
        final mt = myTasks?.firstWhereOrNull((x) => x.id == arg.taskId);
        if (mt != null) {
          ref
              .read(myGroupTasksProvider(arg.groupId).notifier)
              .patchTask(mt.copyWith(subtasks: subs));
        }
      }
    } catch (_) {}
  }

  Future<void> add(String title, {String? description, DateTime? dueDate}) async {
    final s = await _repo.addSubtask(
        arg.groupId,
        arg.taskId,
        GroupSubtaskCreate(
          title: title,
          description: description,
          groupTaskId: arg.taskId,
          dueDate: dueDate,
        ));
    if (s == null) {
      final subs = await _repo.subtasks(arg.groupId, arg.taskId);
      state = AsyncData(subs);
      _syncParent(subs);
    } else {
      final subs = [..._cur, s];
      state = AsyncData(subs);
      _syncParent(subs);
    }
  }

  List<GroupSubtaskResponse> _swap(GroupSubtaskResponse s) =>
      [for (final x in _cur) x.id == s.id ? s : x];

  Future<void> toggle(GroupSubtaskResponse s) async {
    final old = _cur;
    final next = s.copyWith(isCompleted: !s.isCompleted);
    final swapped = _swap(next);
    state = AsyncData(swapped);
    _syncParent(swapped);
    try {
      final saved = await _repo.updateSubtask(
          arg.groupId, s.id, GroupSubtaskUpdate(isCompleted: next.isCompleted));
      if (saved != null) {
        final confirmed = _swap(saved);
        state = AsyncData(confirmed);
        _syncParent(confirmed);
      }
    } catch (_) {
      state = AsyncData(old);
      _syncParent(old);
      rethrow;
    }
  }

  Future<void> rename(GroupSubtaskResponse s, String title) async {
    final old = _cur;
    final swapped = _swap(s.copyWith(title: title));
    state = AsyncData(swapped);
    _syncParent(swapped);
    try {
      final saved = await _repo.updateSubtask(
          arg.groupId, s.id, GroupSubtaskUpdate(title: title));
      if (saved != null) {
        final confirmed = _swap(saved);
        state = AsyncData(confirmed);
        _syncParent(confirmed);
      }
    } catch (_) {
      state = AsyncData(old);
      _syncParent(old);
      rethrow;
    }
  }

  Future<void> remove(GroupSubtaskResponse s) async {
    final old = _cur;
    final filtered = old.where((x) => x.id != s.id).toList();
    state = AsyncData(filtered);
    _syncParent(filtered);
    try {
      await _repo.deleteSubtask(arg.groupId, s.id);
    } catch (_) {
      state = AsyncData(old);
      _syncParent(old);
      rethrow;
    }
  }
}

final groupSubtasksProvider = AsyncNotifierProvider.autoDispose.family<
    GroupSubtasksController,
    List<GroupSubtaskResponse>,
    GroupTaskKey>(GroupSubtasksController.new);

// ═════════════════════════ members ═════════════════════════

class GroupMembersController
    extends AutoDisposeFamilyAsyncNotifier<List<GroupMemberResponse>, int> {
  GroupsRepository get _repo => ref.read(groupsRepositoryProvider);

  @override
  Future<List<GroupMemberResponse>> build(int arg) async {
    final uid = ref.watch(currentUserProvider.select((u) => u?.id ?? u?.email));
    if (uid == null) return const <GroupMemberResponse>[];
    return _repo.members(arg);
  }

  Future<void> reload({bool silent = false}) async {
    try {
      state = AsyncData(await _repo.members(arg));
    } catch (e, s) {
      if (!silent && !state.hasValue) state = AsyncError(e, s);
    }
  }

  Future<GroupInvitationResponse> invite(String email, [Role role = Role.member]) async {
    final res = await _repo.invite(arg, GroupInvitationBase(email: email, invitedRole: role));
    await reload(silent: true);
    return res;
  }

  Future<GroupMemberResponse> updateRole(
      GroupMemberResponse m, Role newRole) async {
    final updated = await _repo.updateMemberRole(arg, m.userId, newRole);
    final cur = state.valueOrNull ?? const [];
    state = AsyncData([
      for (final x in cur) x.userId == m.userId ? updated : x,
    ]);
    return updated;
  }

  Future<void> remove(GroupMemberResponse m) async {
    final old = state.valueOrNull ?? const [];
    state = AsyncData(old.where((x) => x.userId != m.userId).toList());
    try {
      await _repo.removeMember(arg, m.userId);
      if (ref.exists(groupsControllerProvider)) {
        unawaited(ref.read(groupsControllerProvider.notifier).reload(silent: true));
      }
      if (ref.exists(groupTasksProvider(arg))) {
        unawaited(ref.read(groupTasksProvider(arg).notifier).reload(silent: true));
      }
    } catch (_) {
      state = AsyncData(old);
      rethrow;
    }
  }

  Future<void> leave() async {
    await _repo.leave(arg);
    if (ref.exists(groupsControllerProvider)) {
      ref.read(groupsControllerProvider.notifier).dropLocal(arg);
    } else {
      await ref.read(offlineCacheProvider).clearGroupTasks(arg);
    }
    ref.invalidate(groupDetailProvider(arg));
    ref.invalidate(groupTasksProvider(arg));
    ref.invalidate(myGroupTasksProvider(arg));
    ref.invalidate(groupMembersProvider(arg));
  }
}

final groupMembersProvider = AsyncNotifierProvider.autoDispose
    .family<GroupMembersController, List<GroupMemberResponse>, int>(
        GroupMembersController.new);

/// Current user's id as the backend sees it (UserPost.id is a string).
final myUserIdProvider = Provider<int?>(
    (ref) => int.tryParse(ref.watch(currentUserProvider)?.id ?? ''));

/// Current user's role in a group (null until members/group are known).
final myRoleProvider = Provider.autoDispose.family<Role?, int>((ref, g) {
  final user = ref.watch(currentUserProvider);
  final uid = ref.watch(myUserIdProvider);
  final members = ref.watch(groupMembersProvider(g)).valueOrNull;
  final me = members?.firstWhereOrNull((m) =>
      (uid != null && m.userId == uid) ||
      (user?.email != null && m.email == user!.email));
  if (me != null) return me.role;
  final grp = ref
      .watch(groupsControllerProvider)
      .valueOrNull
      ?.firstWhereOrNull((x) => x.id == g);
  if (uid != null && grp?.ownerId == uid) return Role.owner;
  return null;
});

final groupPermissionProvider =
    Provider.autoDispose.family<GroupPermissionPolicy, int>((ref, g) {
  final uid = ref.watch(myUserIdProvider);
  final grp = ref.watch(groupDetailProvider(g)).valueOrNull;
  final role = ref.watch(myRoleProvider(g)) ?? Role.member;
  return GroupPermissionPolicy(
    currentUserId: uid,
    group: grp,
    userRole: role,
  );
});
