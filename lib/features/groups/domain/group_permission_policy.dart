import '../../../core/models/models.dart';

/// Centralized permission matrix for group and project operations.
/// Strictly aligned with TaskAPI backend authorization (`app/routes/groups.py`).
class GroupPermissionPolicy {
  final int? currentUserId;
  final Group? group;
  final Role userRole;

  const GroupPermissionPolicy({
    required this.currentUserId,
    required this.group,
    this.userRole = Role.member,
  });

  /// Check whether the current user is an owner of the group.
  bool get isOwner =>
      (group?.ownerId != null &&
          currentUserId != null &&
          group!.ownerId == currentUserId) ||
      userRole == Role.owner;

  /// Check whether the current user is an admin in the group.
  bool get isAdmin => userRole == Role.admin;

  /// Check whether the user can manage the group (owner).
  bool get canManageGroup => isOwner;

  /// Whether user can view all group tasks (vs only assigned tasks).
  /// Backend: owner or admin.
  bool get canViewAllTasks => isOwner || isAdmin;

  /// Whether user can invite members to this group.
  /// Backend: `group.owners_id == current_user["id"]`
  bool get canInviteMembers => isOwner;

  /// Whether user can promote/demote a member's role.
  /// Backend: owner only, target cannot be owner or self.
  bool canChangeMemberRole(GroupMemberResponse member) {
    if (!isOwner) return false;
    if (member.role == Role.owner) return false;
    if (member.userId == currentUserId) return false;
    return true;
  }

  /// Whether user can remove a member from this group.
  /// Backend: `current_member.role == Role.owner` and target member is not owner.
  bool canRemoveMember(GroupMemberResponse member) {
    if (!isOwner) return false;
    if (member.role == Role.owner) return false;
    if (member.userId == currentUserId) return false;
    return true;
  }

  /// Whether user can delete the group.
  /// Backend: `group.owners_id == current_user["id"]`
  bool get canDeleteGroup => isOwner;

  /// Whether user can edit group metadata.
  /// Backend: `group.owners_id == current_user["id"]`
  bool get canEditGroup => isOwner;

  /// Whether user can create tasks in this group.
  /// Backend: owner or admin.
  bool get canCreateTask => isOwner || isAdmin;

  /// Whether user can delete a task.
  /// Backend: `group.owners_id == current_user["id"]` (owner only!)
  bool get canDeleteTask => isOwner;

  /// Whether user can manage assignees on a task.
  /// Backend: owner or admin.
  bool get canAssignTask => isOwner || isAdmin;

  /// Whether user can edit task details (title, description, due date, priority).
  /// Backend: owner or admin.
  bool canEditTask(GroupTaskResponse task) => isOwner || isAdmin;

  /// Whether user can update their own assignment completion status.
  /// Backend: `PATCH /groups/{group_id}/tasks/{task_id}/my-assignment` (if assigned).
  bool canToggleTaskStatus(GroupTaskResponse task) =>
      task.isAssignedTo(currentUserId);

  /// Whether user can view/create/update/delete subtasks on a task.
  /// Backend: `_can_manage_group_task` (owner, admin, or assigned).
  bool canManageSubtasks(GroupTaskResponse task) =>
      isOwner || isAdmin || task.isAssignedTo(currentUserId);

  bool canCreateSubtask(GroupTaskResponse task) => canManageSubtasks(task);

  bool get canDeleteSubtask => isOwner || isAdmin;
}
