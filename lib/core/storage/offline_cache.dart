import 'dart:async';
import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../models/models.dart';

/// Offline-first cache service backed by Hive with an in-memory read-through
/// cache and microtask-coalesced disk flushes.
///
/// Reads are O(1) synchronous memory lookups after initial load, and rapid
/// mutations within the same frame/turn serialize and write to Hive once.
class OfflineCache {
  OfflineCache(this._box);
  final Box<dynamic> _box;

  static const String boxName = 'multido_offline_cache';
  static const String _kOwnerKey = 'cached_owner_key_v1';
  static const String _kUserKey = 'cached_user_profile_v1';
  static const String _kTasksKey = 'cached_personal_tasks_v1';
  static const String _kGroupsKey = 'cached_workspaces_v1';
  static const String _kGroupTasksPrefix = 'cached_gtasks_';
  static const String _kPendingActionsKey = 'cached_pending_actions_v1';

  UserPost? _user;
  bool _userLoaded = false;

  List<Tasks>? _tasks;
  List<Group>? _groups;
  final Map<int, List<GroupTaskResponse>> _groupTasks = {};
  List<Map<String, dynamic>>? _pendingActions;

  bool _tasksFlushScheduled = false;
  bool _groupsFlushScheduled = false;
  bool _pendingFlushScheduled = false;
  final Set<int> _dirtyGroupTaskIds = {};

  /// Ensures cached workspace/task data belongs to [ownerKey]. If a different
  /// account signs in, stale data from the previous account is cleared.
  Future<void> ensureOwner(String ownerKey) async {
    try {
      final stored = _box.get(_kOwnerKey) as String?;
      if (stored != null && stored != ownerKey) {
        await clearAll();
      }
      if (stored != ownerKey) {
        await _box.put(_kOwnerKey, ownerKey);
      }
    } catch (_) {}
  }

  /// Synchronously loads cached user profile for instant offline cold start.
  UserPost? getUser() {
    if (_userLoaded) return _user;
    try {
      final raw = _box.get(_kUserKey);
      if (raw != null) {
        final Map<String, dynamic> decoded = raw is String
            ? Map<String, dynamic>.from(jsonDecode(raw) as Map)
            : Map<String, dynamic>.from(raw as Map);
        _user = UserPost.fromJson(decoded);
      }
    } catch (_) {}
    _userLoaded = true;
    return _user;
  }

  Future<void> saveUser(UserPost user) async {
    _user = user;
    _userLoaded = true;
    try {
      await _box.put(_kUserKey, jsonEncode(user.toJson()));
    } catch (_) {}
  }

  Future<void> clearUser() async {
    _user = null;
    _userLoaded = true;
    try {
      await _box.delete(_kUserKey);
    } catch (_) {}
  }

  /// Synchronously loads cached personal tasks (O(1) after first read).
  List<Tasks> getTasks() {
    if (_tasks != null) return _tasks!;
    try {
      final raw = _box.get(_kTasksKey);
      if (raw != null) {
        final List<dynamic> decoded =
            raw is String ? jsonDecode(raw) as List : (raw as List);
        _tasks = decoded
            .map((e) => Tasks.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(growable: false);
        return _tasks!;
      }
    } catch (_) {}
    _tasks = const [];
    return _tasks!;
  }

  /// Updates in-memory tasks synchronously and coalesces the Hive JSON write.
  Future<void> saveTasks(List<Tasks> tasks) async {
    _tasks = List<Tasks>.unmodifiable(tasks);
    if (_tasksFlushScheduled) return;
    _tasksFlushScheduled = true;
    scheduleMicrotask(() async {
      _tasksFlushScheduled = false;
      final snapshot = _tasks;
      if (snapshot == null) return;
      try {
        final jsonList = snapshot.map((t) => t.toJson()).toList();
        await _box.put(_kTasksKey, jsonEncode(jsonList));
      } catch (_) {}
    });
  }

  /// Synchronously loads cached workspaces/groups (O(1) after first read).
  List<Group> getGroups() {
    if (_groups != null) return _groups!;
    try {
      final raw = _box.get(_kGroupsKey);
      if (raw != null) {
        final List<dynamic> decoded =
            raw is String ? jsonDecode(raw) as List : (raw as List);
        _groups = decoded
            .map((e) => Group.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(growable: false);
        return _groups!;
      }
    } catch (_) {}
    _groups = const [];
    return _groups!;
  }

  /// Saves workspaces/groups to Hive (coalesced).
  Future<void> saveGroups(List<Group> groups) async {
    _groups = List<Group>.unmodifiable(groups);
    if (_groupsFlushScheduled) return;
    _groupsFlushScheduled = true;
    scheduleMicrotask(() async {
      _groupsFlushScheduled = false;
      final snapshot = _groups;
      if (snapshot == null) return;
      try {
        final jsonList = snapshot.map((g) => g.toJson()).toList();
        await _box.put(_kGroupsKey, jsonEncode(jsonList));
      } catch (_) {}
    });
  }

  /// Synchronously loads cached tasks for a specific group workspace.
  List<GroupTaskResponse> getGroupTasks(int groupId) {
    final mem = _groupTasks[groupId];
    if (mem != null) return mem;
    try {
      final raw = _box.get('$_kGroupTasksPrefix$groupId');
      if (raw != null) {
        final List<dynamic> decoded =
            raw is String ? jsonDecode(raw) as List : (raw as List);
        final parsed = decoded
            .map((e) =>
                GroupTaskResponse.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(growable: false);
        _groupTasks[groupId] = parsed;
        return parsed;
      }
    } catch (_) {}
    return const [];
  }

  /// Saves tasks for a specific group workspace (coalesced per group).
  Future<void> saveGroupTasks(
      int groupId, List<GroupTaskResponse> tasks) async {
    _groupTasks[groupId] = List<GroupTaskResponse>.unmodifiable(tasks);
    if (!_dirtyGroupTaskIds.add(groupId)) return;
    scheduleMicrotask(() async {
      if (!_dirtyGroupTaskIds.remove(groupId)) return;
      final snapshot = _groupTasks[groupId];
      if (snapshot == null) return;
      try {
        final jsonList = snapshot.map((t) => t.toJson()).toList();
        await _box.put('$_kGroupTasksPrefix$groupId', jsonEncode(jsonList));
      } catch (_) {}
    });
  }

  // ── pending offline mutation queue ────────────────────────────

  List<Map<String, dynamic>> getPendingActions() {
    if (_pendingActions != null) {
      return [for (final a in _pendingActions!) Map<String, dynamic>.from(a)];
    }
    try {
      final raw = _box.get(_kPendingActionsKey);
      if (raw != null) {
        final List<dynamic> decoded =
            raw is String ? jsonDecode(raw) as List : (raw as List);
        _pendingActions = decoded
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList(growable: true);
        return [for (final a in _pendingActions!) Map<String, dynamic>.from(a)];
      }
    } catch (_) {}
    _pendingActions = <Map<String, dynamic>>[];
    return const [];
  }

  Future<void> savePendingActions(List<Map<String, dynamic>> actions) async {
    _pendingActions = [
      for (final a in actions) Map<String, dynamic>.from(a),
    ];
    if (_pendingFlushScheduled) return;
    _pendingFlushScheduled = true;
    scheduleMicrotask(() async {
      _pendingFlushScheduled = false;
      final snapshot = _pendingActions;
      if (snapshot == null) return;
      try {
        await _box.put(_kPendingActionsKey, jsonEncode(snapshot));
      } catch (_) {}
    });
  }

  Future<void> addPendingAction(Map<String, dynamic> action) async {
    final list = [...getPendingActions(), Map<String, dynamic>.from(action)];
    await savePendingActions(list);
  }

  Future<void> removePendingAction(String actionId) async {
    final list = getPendingActions()
        .where((a) => a['action_id'] != actionId)
        .toList();
    await savePendingActions(list);
  }

  /// Clears cache on logout or account switch.
  Future<void> clearAll() async {
    _user = null;
    _userLoaded = true;
    _tasks = const [];
    _groups = const [];
    _groupTasks.clear();
    _pendingActions = <Map<String, dynamic>>[];
    _tasksFlushScheduled = false;
    _groupsFlushScheduled = false;
    _pendingFlushScheduled = false;
    _dirtyGroupTaskIds.clear();
    try {
      await _box.clear();
    } catch (_) {}
  }
}

final offlineCacheProvider = Provider<OfflineCache>((ref) {
  throw UnimplementedError(
      'offlineCacheProvider must be overridden in ProviderScope');
});
