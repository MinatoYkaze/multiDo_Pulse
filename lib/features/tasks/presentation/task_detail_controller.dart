import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/models/models.dart';
import '../../../core/storage/offline_cache.dart';
import '../data/task_repository.dart';
import 'tasks_controller.dart';

class TaskDetailState {
  const TaskDetailState({required this.task, required this.subtasks});
  final Tasks task;
  final List<SubtaskResponse> subtasks;

  int get doneCount => subtasks.where((s) => s.isCompleted).length;
  double get ratio => subtasks.isEmpty ? 0 : doneCount / subtasks.length;

  TaskDetailState copyWith({Tasks? task, List<SubtaskResponse>? subtasks}) =>
      TaskDetailState(
          task: task ?? this.task, subtasks: subtasks ?? this.subtasks);
}

/// One task + its checklist. Mutations are optimistic where safe and always
/// mirrored into [tasksControllerProvider] so the Today list stays in sync.
class TaskDetailController
    extends AutoDisposeFamilyAsyncNotifier<TaskDetailState, int> {
  TaskRepository get _repo => ref.read(taskRepositoryProvider);
  TasksController get _list => ref.read(tasksControllerProvider.notifier);

  @override
  Future<TaskDetailState> build(int arg) async {
    final cachedTask = ref
            .read(tasksControllerProvider)
            .valueOrNull
            ?.firstWhereOrNull((t) => t.id == arg) ??
        ref
            .read(offlineCacheProvider)
            .getTasks()
            .firstWhereOrNull((t) => t.id == arg);

    if (cachedTask != null) {
      state = AsyncData(
          TaskDetailState(task: cachedTask, subtasks: cachedTask.subtasks));
    }

    var effectiveId = arg;
    if (effectiveId < 0) {
      final resolved = await _list.waitForServerTaskId(effectiveId);
      if (resolved == null) {
        if (cachedTask != null) {
          return TaskDetailState(
              task: cachedTask, subtasks: cachedTask.subtasks);
        }
        throw StateError('Task not found in local cache.');
      }
      effectiveId = resolved;
    }

    try {
      final r = await Future.wait<dynamic>(
          [_repo.get(effectiveId), _repo.subtasks(effectiveId)]);
      final subs = r[1] as List<SubtaskResponse>;
      final task = (r[0] as Tasks).copyWith(subtasks: subs);
      _list.applyLocal(task);
      return TaskDetailState(task: task, subtasks: subs);
    } catch (_) {
      if (cachedTask != null) {
        return TaskDetailState(task: cachedTask, subtasks: cachedTask.subtasks);
      }
      rethrow;
    }
  }

  void _set(TaskDetailState s) => state = AsyncData(s);

  /// Replaces the checklist and mirrors it into the task (and the Today list).
  void _setSubs(TaskDetailState cur, List<SubtaskResponse> subs) {
    final task = cur.task.copyWith(subtasks: subs);
    _set(TaskDetailState(task: task, subtasks: subs));
    _list.applyLocal(task);
  }

  // ── the task itself ──────────────────────────────────────────

  Future<void> toggleTask() async {
    final s = state.valueOrNull;
    if (s == null) return;
    await _list.toggle(s.task);
    final curTask = ref
        .read(tasksControllerProvider)
        .valueOrNull
        ?.firstWhereOrNull((t) => t.id == s.task.id);
    if (curTask != null) {
      _set(s.copyWith(task: curTask));
    }
  }

  /// Edit (title, notes, priority, deadline).
  Future<void> edit(TasksPost body) async {
    final s = state.valueOrNull;
    if (s == null) return;
    final saved = await _list.edit(s.task, body);
    _set((state.valueOrNull ?? s).copyWith(task: saved));
  }

  Future<void> setPriority(Priority p) {
    final t = state.requireValue.task;
    return edit(TasksPost(
      title: t.title,
      description: t.description,
      priority: p,
      dueDate: t.dueDate,
      isCompleted: t.isCompleted,
      clearDueDate: t.dueDate == null,
    ));
  }

  Future<void> setDue(DateTime? due) {
    final t = state.requireValue.task;
    return edit(TasksPost(
      title: t.title,
      description: t.description,
      priority: t.priority,
      dueDate: due,
      isCompleted: t.isCompleted,
      clearDueDate: due == null,
    ));
  }

  // ── subtasks ─────────────────────────────────────────────────

  Future<void> addSubtask(String title) async {
    final s = state.valueOrNull;
    if (s == null) return;
    final tempSubId = -DateTime.now().microsecondsSinceEpoch;
    final currentTaskId = s.task.id;
    final localSub = SubtaskResponse(
        id: tempSubId, taskId: currentTaskId, title: title, isCompleted: false);
    final cur = state.valueOrNull ?? s;
    final updatedSubs = [...cur.subtasks, localSub];
    _setSubs(cur, updatedSubs);

    var targetTaskId = currentTaskId;
    if (targetTaskId < 0) {
      final resolved = await _list.waitForServerTaskId(targetTaskId);
      if (resolved == null) {
        await _list.queueSubtaskAction({
          'action_id': 'add_sub_$tempSubId',
          'type': 'create_subtask',
          'task_id': currentTaskId,
          'temp_sub_id': tempSubId,
          'title': title,
        });
        return;
      }
      targetTaskId = resolved;
    }

    try {
      final created = await _repo.addSubtask(targetTaskId, title);
      if (created != null) {
        final nowCur = state.valueOrNull ?? cur;
        _setSubs(
            nowCur,
            nowCur.subtasks
                .map((e) => e.id == tempSubId ? created : e)
                .toList());
      }
    } catch (e) {
      if (isTransientSyncError(e)) {
        await _list.queueSubtaskAction({
          'action_id': 'add_sub_$tempSubId',
          'type': 'create_subtask',
          'task_id': targetTaskId,
          'temp_sub_id': tempSubId,
          'title': title,
        });
      } else {
        _setSubs(cur, cur.subtasks);
        rethrow;
      }
    }
  }

  Future<void> toggleSubtask(SubtaskResponse st) async {
    final s = state.valueOrNull;
    if (s == null) return;
    final next = st.copyWith(isCompleted: !st.isCompleted);
    _setSubs(s, _swap(s.subtasks, next));
    if (st.id < 0 || s.task.id < 0) return;

    try {
      await _repo.updateSubtask(
          st.id, SubtaskUpdate(title: st.title, isCompleted: next.isCompleted));
    } catch (e) {
      if (isTransientSyncError(e)) {
        await _list.queueSubtaskAction({
          'action_id': 'toggle_sub_${st.id}_${DateTime.now().microsecondsSinceEpoch}',
          'type': 'toggle_subtask',
          'subtask_id': st.id,
          'title': st.title,
          'is_completed': next.isCompleted,
        });
      } else {
        _setSubs(s, s.subtasks);
        rethrow;
      }
    }
  }

  Future<void> deleteSubtask(SubtaskResponse st) async {
    final s = state.valueOrNull;
    if (s == null) return;
    _setSubs(s, s.subtasks.where((e) => e.id != st.id).toList());
    if (st.id < 0 || s.task.id < 0) return;

    try {
      await _repo.deleteSubtask(st.id);
    } catch (e) {
      if (isTransientSyncError(e)) {
        await _list.queueSubtaskAction({
          'action_id': 'del_sub_${st.id}_${DateTime.now().microsecondsSinceEpoch}',
          'type': 'delete_subtask',
          'subtask_id': st.id,
        });
      } else {
        _setSubs(s, s.subtasks);
        rethrow;
      }
    }
  }

  static List<SubtaskResponse> _swap(
          List<SubtaskResponse> l, SubtaskResponse next) =>
      [for (final e in l) e.id == next.id ? next : e];
}

final taskDetailProvider = AsyncNotifierProvider.autoDispose
    .family<TaskDetailController, TaskDetailState, int>(
        TaskDetailController.new);
