import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import '../../../../core/models/models.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/confirm_dialog.dart';
import '../../../../core/widgets/user_avatar.dart';
import '../../../tasks/presentation/task_format.dart';
import '../../../tasks/presentation/widgets/animated_check.dart';
import '../../../tasks/presentation/widgets/motion_widgets.dart';
import '../../../tasks/presentation/widgets/priority_badge.dart';
import 'group_task_editor_sheet.dart';

class GroupTaskRow extends StatefulWidget {
  const GroupTaskRow({
    super.key,
    required this.task,
    required this.index,
    required this.rich,
    this.assignee,
    this.members = const [],
    this.currentUserId,
    this.onToggle,
    required this.onOpen,
    this.onEdit,
    this.onDelete,
  });
  final GroupTaskResponse task;
  final int index;
  final bool rich;
  final GroupMemberResponse? assignee;
  final List<GroupMemberResponse> members;
  final int? currentUserId;
  final VoidCallback? onToggle;
  final VoidCallback onOpen;
  final VoidCallback? onEdit;
  final Future<bool> Function()? onDelete;

  @override
  State<GroupTaskRow> createState() => _GroupTaskRowState();
}

class _GroupTaskRowState extends State<GroupTaskRow> {
  bool _removing = false;

  Future<void> _confirmDelete() async {
    final deleteFn = widget.onDelete;
    if (deleteFn == null) return;
    final t = widget.task;
    final ok = await showConfirmDialog(
      context,
      title: 'Delete Task?',
      message: TextSpan(children: [
        const TextSpan(text: 'Are you sure you want to delete '),
        TextSpan(
            text: '"${t.title}"',
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w500)),
        const TextSpan(text: '? This cannot be undone.'),
      ]),
      confirmLabel: 'Delete Task',
    );
    if (!ok || !mounted) return;
    setState(() => _removing = true);
    await Future<void>.delayed(const Duration(milliseconds: 280));
    final done = await deleteFn();
    if (!done && mounted) setState(() => _removing = false);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final task = widget.task;
    final done = task.isCompleted;
    final myAssignment = task.assignmentFor(widget.currentUserId);
    final canToggle = widget.onToggle != null && myAssignment != null;
    final checkValue = myAssignment != null ? myAssignment.completed : done;
    final radius = BorderRadius.circular(p.isTerminal ? 4 : 14);
    final due = task.dueDate;
    final overdue = !done &&
        due != null &&
        (TaskFmt.hasTime(due) ? due.isBefore(DateTime.now()) : due.isBefore(TaskFmt.startOfToday()));
    final memberMap = {for (final m in widget.members) m.userId: m};
    final assignees = task.assignees;
    final fallbackName = widget.assignee?.displayName ?? task.assigneeName;

    final card = AnimatedOpacity(
      duration: const Duration(milliseconds: 250),
      opacity: done ? 0.55 : 1,
      child: Container(
        decoration: done
            ? AppDecor.card(p, dimmed: true)
            : BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Color.lerp(p.accent, Colors.white, p.isDark ? 0.24 : 0.28)!,
                    p.accent,
                    Color.lerp(p.accent, task.priority.color(context), 0.38)!,
                  ],
                ),
                borderRadius: radius,
                border: Border.all(color: p.accent),
              ),
        child: ClipRRect(
          borderRadius: radius,
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: canToggle
                      ? AnimatedCheck(
                          value: checkValue,
                          onChanged: widget.onToggle!,
                          size: 20,
                          rich: widget.rich,
                        )
                      : Opacity(
                          opacity: 0.55,
                          child: Icon(
                            done
                                ? Icons.check_circle_rounded
                                : Icons.radio_button_unchecked_rounded,
                            size: 20,
                            color: done ? p.accent : p.textMuted,
                          ),
                        ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onOpen,
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Expanded(
                          child: StrikeText(
                            task.title,
                            struck: done,
                            lineColor: p.textMuted,
                            style: t.bodyLarge!.copyWith(
                                fontWeight: FontWeight.w600,
                                color: done ? p.textMuted : p.onAccent),
                          ),
                        ),
                      ]),
                      if (task.description?.trim().isNotEmpty ?? false) ...[
                        const SizedBox(height: 4),
                        Text(task.description!.trim(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.bodySmall?.copyWith(
                                color: done
                                    ? p.textMuted
                                    : p.onAccent.withValues(alpha: 0.78))),
                      ],
                    ]),
                  ),
                ),
              ]),
            ),
            // footer strip: assignee · due · subtask count
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onOpen,
              child: Container(
                color: done
                    ? (p.isDark
                        ? Colors.white.withValues(alpha: 0.025)
                        : Colors.black.withValues(alpha: 0.025))
                    : Colors.black.withValues(alpha: 0.06),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: DefaultTextStyle.merge(
                  style: TextStyle(color: done ? p.textMuted : p.onAccent),
                  child: IconTheme.merge(
                    data: IconThemeData(color: done ? p.textMuted : p.onAccent),
                    child: Row(children: [
                  if (assignees.isNotEmpty) ...[
                    SizedBox(
                      height: 22,
                      width: 22.0 +
                          ((assignees.length.clamp(1, 3) - 1) * 14.0) +
                          (assignees.length > 3 ? 20.0 : 0.0),
                      child: Stack(children: [
                        for (var i = 0; i < assignees.take(3).length; i++)
                          Positioned(
                            left: i * 14.0,
                            child: Container(
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: assignees[i].completed ? p.accent : p.surface1,
                                  width: 1.5,
                                ),
                              ),
                              child: UserAvatar(
                                user: memberMap[assignees[i].userId] != null
                                    ? memberAsUser(memberMap[assignees[i].userId]!)
                                    : UserPost(
                                        email: '',
                                        name: assignees[i].username,
                                      ),
                                size: 18,
                              ),
                            ),
                          ),
                        if (assignees.length > 3)
                          Positioned(
                            left: 3 * 14.0,
                            child: Container(
                              width: 20,
                              height: 20,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: p.surface3,
                                shape: BoxShape.circle,
                                border: Border.all(color: p.surface1, width: 1.5),
                              ),
                              child: Text('+${assignees.length - 3}',
                                  style: t.labelSmall?.copyWith(fontSize: 9)),
                            ),
                          ),
                      ]),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        assignees.length == 1
                            ? assignees.first.username
                            : '${task.completedAssigneesCount}/${assignees.length} done',
                        overflow: TextOverflow.ellipsis,
                        style: t.labelSmall?.copyWith(
                          color: done
                              ? p.textMuted
                              : (p.isDark ? Colors.black : Colors.white),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ] else if (fallbackName != null) ...[
                    UserAvatar(
                        user: widget.assignee != null
                            ? memberAsUser(widget.assignee!)
                            : UserPost(email: '', name: fallbackName),
                        size: 20),
                    const SizedBox(width: 8),
                    Flexible(
                        child: Text(fallbackName,
                            overflow: TextOverflow.ellipsis,
                            style: t.labelSmall?.copyWith(
                              color: done
                                  ? p.textMuted
                                  : (p.isDark ? Colors.black : Colors.white),
                              fontWeight: FontWeight.w600,
                            ))),
                  ] else ...[
                    Icon(Icons.person_outline_rounded,
                        size: 16,
                        color: done
                            ? p.textMuted
                            : (p.isDark ? Colors.black : Colors.white)),
                    const SizedBox(width: 6),
                    Text('Unassigned',
                        style: t.labelSmall?.copyWith(
                            color: done
                                ? p.textMuted
                                : (p.isDark ? Colors.black : Colors.white))),
                  ],
                  const Spacer(),
                  if (task.subtasks.isNotEmpty) ...[
                    Icon(Icons.checklist_rounded,
                        size: 14,
                        color: done
                            ? p.textMuted
                            : (p.isDark ? Colors.black : Colors.white)),
                    const SizedBox(width: 3),
                    Text(
                        '${task.subtasks.where((s) => s.isCompleted).length}/${task.subtasks.length}',
                        style: t.labelSmall?.copyWith(
                            color: done
                                ? p.textMuted
                                : (p.isDark ? Colors.black : Colors.white))),
                    const SizedBox(width: 10),
                  ],
                  if (due != null && !done) ...[
                    // Overdue due-date icon & label use deep crimson (#991B1B) for contrast.
                    Icon(Icons.alarm_rounded,
                        size: 13,
                        color: overdue
                            ? const Color(0xFF991B1B)
                            : p.onAccent.withValues(alpha: 0.78)),
                    const SizedBox(width: 4),
                    Text(TaskFmt.dueLabel(due),
                        style: t.labelSmall?.copyWith(
                            color: overdue
                                ? const Color(0xFF991B1B)
                                : p.onAccent.withValues(alpha: 0.78),
                            fontWeight: FontWeight.w600)),
                  ],
                ]),
                  ),
                ),
              ),
            ),
          ]),
        ),
      ),
    );

    final hasEndActions = widget.onEdit != null || widget.onDelete != null;
    final slidable = Slidable(
      key: ValueKey('slide-gt-${task.id}'),
      dragStartBehavior: DragStartBehavior.start,
      startActionPane: canToggle
          ? ActionPane(
              motion: const BehindMotion(),
              extentRatio: 0.26,
              children: [
                _Act(
                  icon: checkValue ? Icons.undo_rounded : Icons.check_rounded,
                  label: checkValue ? 'Undo' : 'Done',
                  color: p.accent,
                  radius: radius,
                  onTap: widget.onToggle!,
                ),
              ],
            )
          : null,
      endActionPane: hasEndActions
          ? ActionPane(
              motion: const BehindMotion(),
              extentRatio:
                  (widget.onEdit != null && widget.onDelete != null) ? 0.5 : 0.26,
              children: [
                if (widget.onEdit != null)
                  _Act(
                      icon: Icons.edit_outlined,
                      label: 'Edit',
                      color: p.textPrimary,
                      radius: radius,
                      onTap: widget.onEdit!),
                if (widget.onDelete != null)
                  _Act(
                      icon: Icons.delete_outline_rounded,
                      label: 'Delete',
                      color: Theme.of(context).colorScheme.error,
                      radius: radius,
                      onTap: _confirmDelete),
              ],
            )
          : null,
      child: card,
    );

    return AnimatedSize(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: _removing
          ? const SizedBox(width: double.infinity)
          : Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Entrance(index: widget.index, enabled: widget.rich, child: slidable),
            ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({required this.priority});
  final Priority priority;
  @override
  Widget build(BuildContext context) {
    final c = priority.color(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(context.palette.isTerminal ? 2 : 6),
      ),
      child: Text(
        priority.tag,
        style: Theme.of(context)
            .textTheme
            .labelSmall
            ?.copyWith(color: c, fontWeight: FontWeight.w700, letterSpacing: 0.6),
      ),
    );
  }
}

class _Act extends StatelessWidget {
  const _Act(
      {required this.icon,
      required this.label,
      required this.color,
      required this.radius,
      required this.onTap});
  final IconData icon;
  final String label;
  final Color color;
  final BorderRadius radius;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    return CustomSlidableAction(
      autoClose: true,
      onPressed: (_) => onTap(),
      backgroundColor: Colors.transparent,
      padding: EdgeInsets.zero,
      borderRadius: radius,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: radius,
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 20, color: color),
            const SizedBox(height: 3),
            Text(label,
                style: Theme.of(context)
                    .textTheme
                    .labelSmall
                    ?.copyWith(color: color, fontWeight: FontWeight.w700)),
          ]),
        ),
      ),
    );
  }
}
