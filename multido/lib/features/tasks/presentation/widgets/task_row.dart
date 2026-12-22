import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:intl/intl.dart';
import '../../../../core/models/models.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../../core/widgets/confirm_dialog.dart';
import '../task_format.dart';
import 'animated_check.dart';
import 'motion_widgets.dart';
import 'priority_badge.dart';

/// One card in the Today stream: spring checkbox, animated strike-through,
/// Hero title, trailing badge, swipe actions (right = complete, left = edit /
/// delete) and a collapse animation on delete.
class TaskRow extends StatefulWidget {
  const TaskRow({
    super.key,
    required this.task,
    required this.index,
    required this.rich,
    required this.onToggle,
    required this.onOpen,
    required this.onEdit,
    required this.onDelete,
  });

  final Tasks task;
  final int index;
  final bool rich;
  final VoidCallback onToggle;
  final VoidCallback onOpen;
  final VoidCallback onEdit;

  /// Performs the delete; resolves `true` on success.
  final Future<bool> Function() onDelete;

  @override
  State<TaskRow> createState() => _TaskRowState();
}

class _TaskRowState extends State<TaskRow> {
  bool _removing = false;

  Future<void> _confirmDelete() async {
    if (_removing) return;
    final t = widget.task;
    final ok = await showConfirmDialog(
      context,
      title: 'Delete Task?',
      message: TextSpan(children: [
        const TextSpan(text: 'Are you sure you want to delete '),
        TextSpan(
            text: '"${t.title}"',
            style: const TextStyle(
                color: Colors.white, fontWeight: FontWeight.w500)),
        const TextSpan(text: '? This cannot be undone.'),
      ]),
      confirmLabel: 'Delete Task',
    );
    if (!ok || !mounted) return;
    setState(() => _removing = true);
    await Future<void>.delayed(const Duration(milliseconds: 280));
    final done = await widget.onDelete();
    if (!done && mounted) setState(() => _removing = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.task;
    final done = t.isCompleted;
    final radius =
        BorderRadius.circular(context.palette.isTerminal ? 4 : 14);

    final content = Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Entrance(
        index: widget.index,
        enabled: widget.rich,
        child: Slidable(
          key: ValueKey('slide-${t.id}'),
          dragStartBehavior: DragStartBehavior.start,
          startActionPane: ActionPane(
            motion: const BehindMotion(),
            extentRatio: 0.26,
            children: [
              _SwipeAction(
                icon: done ? Icons.undo_rounded : Icons.check_rounded,
                label: done ? 'Undo' : 'Done',
                color: const Color(0xFF4ADE80), // Swipe-right complete/undo action: bright mint green
                radius: radius,
                onTap: widget.onToggle,
              ),
            ],
          ),
          endActionPane: ActionPane(
            motion: const BehindMotion(),
            extentRatio: 0.5,
            children: [
              _SwipeAction(
                icon: Icons.edit_outlined,
                label: 'Edit',
                color: const Color(0xFFF5E6D3), // Swipe-left edit action: warm cream backdrop
                radius: radius,
                onTap: widget.onEdit,
              ),
              _SwipeAction(
                icon: Icons.delete_outline_rounded,
                label: 'Delete',
                color: const Color(0xFFFF0000), // Swipe-left destructive delete action: pure red
                radius: radius,
                onTap: _confirmDelete,
              ),
            ],
          ),
          child: _Card(
            task: t,
            rich: widget.rich,
            radius: radius,
            onOpen: widget.onOpen,
            onToggle: widget.onToggle,
          ),
        ),
      ),
    );

    return AnimatedSize(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: _removing
          ? const SizedBox(width: double.infinity)
          : AnimatedOpacity(
              opacity: 1,
              duration: const Duration(milliseconds: 200),
              child: content),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({
    required this.task,
    required this.rich,
    required this.radius,
    required this.onOpen,
    required this.onToggle,
  });
  final Tasks task;
  final bool rich;
  final BorderRadius radius;
  final VoidCallback onOpen;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final done = task.isCompleted;

    final bg = done
        ? (p.usesGlass
            ? (p.isDark
                ? Colors.white.withValues(alpha: 0.015)
                : const Color(0xFFF1F3F6))
            : p.base)
        : p.accent;
    final border = done
        ? (p.usesGlass
            ? (p.isDark
                ? Colors.white.withValues(alpha: 0.04)
                : p.border.withValues(alpha: 0.5))
            : p.border.withValues(alpha: 0.5))
        : p.accent;

    final listStyle = done
        ? TaskFmt.listTitle(context, done: true)
        : TaskFmt.listTitle(context, done: false).copyWith(color: p.onAccent);
    final subtasks = task.subtasks;

    final slidable = Slidable.of(context);
    final swipeAnim = slidable?.animation;

    final priorityColor = task.priority.color(context);
    Widget buildCard(double swipe) {
      return AnimatedOpacity(
        opacity: done ? 0.5 : 1,
        duration: const Duration(milliseconds: 300),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 300),
          decoration: BoxDecoration(
            color: done ? bg : null,
            gradient: done
                ? null
                : LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Color.lerp(bg, Colors.white, p.isDark ? 0.24 : 0.28)!,
                      bg,
                      Color.lerp(bg, priorityColor, 0.38)!,
                    ],
                  ),
            borderRadius: radius,
            border: Border.all(color: border),
            boxShadow: swipe > 0.01
                ? [
                    BoxShadow(
                      color: p.base.withValues(alpha: (0.9 * swipe).clamp(0, 1)),
                      blurRadius: 28 * swipe,
                      spreadRadius: 4 * swipe,
                    ),
                    BoxShadow(
                      color: p.base.withValues(alpha: (0.55 * swipe).clamp(0, 1)),
                      blurRadius: 36 * swipe,
                      spreadRadius: 8 * swipe,
                    ),
                  ]
                : null,
          ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 16, 6),
          child: Row(children: [
            AnimatedCheck(
                value: done, onChanged: onToggle, rich: rich, size: 20),
            const SizedBox(width: 2),
            Expanded(
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: radius,
                  onTap: onOpen,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(children: [
                      Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              HeroTitle(
                                tag: 'task-title-${task.id}',
                                text: task.title,
                                fromStyle: TaskFmt.listTitle(context, done: false),
                                toStyle: TaskFmt.detailTitle(context),
                                child: StrikeText(
                                  task.title,
                                  struck: done,
                                  style: listStyle,
                                  lineColor: p.textMuted,
                                ),
                              ),
                              if (subtasks.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Row(children: [
                                    Icon(Icons.checklist_rounded,
                                        size: 13,
                                        color: done
                                            ? p.textMuted
                                            : p.onAccent.withValues(alpha: 0.75)),
                                    const SizedBox(width: 4),
                                    Text(
                                        '${subtasks.where((s) => s.isCompleted).length}/${subtasks.length}',
                                        style: t.bodySmall?.copyWith(
                                            color: done
                                                ? p.textMuted
                                                : p.onAccent.withValues(alpha: 0.75))),
                                  ]),
                                ),
                            ]),
                      ),
                      const SizedBox(width: 12),
                      _Trailing(task: task),
                    ]),
                  ),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
    }

    if (swipeAnim == null) return buildCard(0);
    return AnimatedBuilder(
      animation: swipeAnim,
      builder: (_, __) => buildCard(swipeAnim.value.abs()),
    );
  }
}

class _Trailing extends StatelessWidget {
  const _Trailing({required this.task});
  final Tasks task;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final done = task.isCompleted;
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(
        color: done ? p.textMuted : p.onAccent.withValues(alpha: 0.75),
        fontSize: 12);
    if (task.isCompleted) return Text('Done', style: style);
    if (TaskFmt.isOverdue(task)) {
      return Text('Overdue', style: style?.copyWith(color: p.warning));
    }
    if (TaskFmt.hasTime(task.dueDate)) {
      return Text(DateFormat.jm().format(task.dueDate!), style: style);
    }
    return const SizedBox.shrink();
  }
}

class _SwipeAction extends StatelessWidget {
  const _SwipeAction({
    required this.icon,
    required this.label,
    required this.color,
    required this.radius,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final Color color;
  final BorderRadius radius;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = color.computeLuminance() > 0.45 ? const Color(0xFF003733) : Colors.white;
    return CustomSlidableAction(
      autoClose: true,
      onPressed: (_) => onTap(),
      backgroundColor: Colors.transparent,
      padding: const EdgeInsets.only(left: 6),
      child: Container(
        decoration: BoxDecoration(
          color: color,
          borderRadius: radius,
        ),
        alignment: Alignment.center,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 20, color: fg),
          const SizedBox(height: 2),
          Text(label.toUpperCase(),
              style: Theme.of(context)
                  .textTheme
                  .labelSmall
                  ?.copyWith(color: fg, fontSize: 9, fontWeight: FontWeight.w700)),
        ]),
      ),
    );
  }
}
