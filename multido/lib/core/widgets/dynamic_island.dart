import 'dart:ui';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../features/focus/presentation/focus_controller.dart';
import '../../features/groups/presentation/groups_providers.dart';
import '../../features/tasks/presentation/tasks_controller.dart';
import '../theme/app_palette.dart';
import '../theme/theme_controller.dart';

/// Floating Cupertino-style Dynamic Island + Undone Tasks Badge overlay.
///
/// Mounted inside [AppShell] above the tab body so it stays visible across
/// every screen with zero backend changes.
///
/// Features:
/// - **Dynamic Island Pomodoro Pill**: smoothly animates into view whenever
///   the focus timer is activated (`!focus.pristine`). Tap to expand into an
///   inline Cupertino control pill (play/pause, reset, jump to Focus tab).
/// - **Undone Tasks Counter Badge**: small circular Cupertino icon with a live
///   animated badge count. Tap to open a blurred Cupertino bottom sheet breaking
///   down undone day-to-day personal tasks, overdue items, and project tasks.
class DynamicIslandOverlay extends ConsumerStatefulWidget {
  const DynamicIslandOverlay({super.key});

  @override
  ConsumerState<DynamicIslandOverlay> createState() =>
      _DynamicIslandOverlayState();
}

class _DynamicIslandOverlayState extends ConsumerState<DynamicIslandOverlay>
    with SingleTickerProviderStateMixin {
  bool _expanded = false;
  late final AnimationController _pulseCtl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _pulseCtl.dispose();
    super.dispose();
  }

  static String _fmt(int totalSeconds) {
    final safe = totalSeconds < 0 ? 0 : totalSeconds;
    final h = safe ~/ 3600;
    final m = (safe % 3600) ~/ 60;
    final s = safe % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final focus = ref.watch(focusControllerProvider);
    final showTimer = !focus.pristine;
    final tasks = ref.watch(tasksControllerProvider).valueOrNull ?? const [];
    final undonePersonal = tasks.where((t) => !t.isCompleted).length;
    final overduePersonal = tasks
        .where((t) =>
            !t.isCompleted &&
            t.dueDate != null &&
            t.dueDate!.isBefore(DateTime.now()))
        .length;

    final groups = ref.watch(groupsControllerProvider).valueOrNull ?? const [];
    int undoneProjects = 0;
    for (final g in groups) {
      final gt = ref.watch(groupTasksProvider(g.id)).valueOrNull;
      if (gt != null) {
        undoneProjects += gt.where((t) => !t.isCompleted).length;
      }
    }
    final totalUndone = undonePersonal + undoneProjects;

    // Collapse automatically if timer is reset back to pristine.
    if (!showTimer && _expanded) {
      _expanded = false;
    }

    final topInset = MediaQuery.paddingOf(context).top;

    return Positioned(
      top: topInset + 6,
      left: 16,
      right: 16,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // ── Dynamic Island Pomodoro Pill ──
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 420),
            switchInCurve: Curves.easeOutBack,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (child, anim) => FadeTransition(
              opacity: anim,
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.72, end: 1.0).animate(anim),
                child: child,
              ),
            ),
            child: !showTimer
                ? const SizedBox.shrink()
                : _IslandPill(
                    key: const ValueKey('island-active'),
                    expanded: _expanded,
                    focus: focus,
                    pulse: _pulseCtl,
                    timeLabel: _fmt(focus.remainingSeconds),
                    accent: focus.running
                        ? p.accent
                        : const Color(0xFFFFD166), // amber when paused
                    onTap: () {
                      ref.read(hapticsProvider).selection();
                      setState(() => _expanded = !_expanded);
                    },
                    onToggle: () {
                      ref.read(focusControllerProvider.notifier).toggle();
                    },
                    onReset: () {
                      ref.read(focusControllerProvider.notifier).reset();
                      setState(() => _expanded = false);
                    },
                    onOpenFocus: () {
                      ref.read(hapticsProvider).light();
                      setState(() => _expanded = false);
                      context.go('/focus');
                    },
                  ),
          ),
          if (showTimer) const SizedBox(width: 8),

          // ── Undone Tasks Cupertino Counter Badge ──
          _UndoneBadgeButton(
            count: totalUndone,
            onTap: () {
              ref.read(hapticsProvider).selection();
              _showUndoneSheet(
                context,
                undonePersonal: undonePersonal,
                overduePersonal: overduePersonal,
                undoneProjects: undoneProjects,
                groupCount: groups.length,
              );
            },
          ),
        ],
      ),
    );
  }

  void _showUndoneSheet(
    BuildContext context, {
    required int undonePersonal,
    required int overduePersonal,
    required int undoneProjects,
    required int groupCount,
  }) {
    final p = context.palette;
    final total = undonePersonal + undoneProjects;

    showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
          child: Container(
            padding: EdgeInsets.fromLTRB(
              20,
              12,
              20,
              MediaQuery.paddingOf(ctx).bottom + 20,
            ),
            decoration: BoxDecoration(
              color: p.isDark
                  ? const Color(0xE6121718)
                  : const Color(0xF2FFFFFF),
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(28)),
              border: Border.all(
                color: p.isDark
                    ? Colors.white.withValues(alpha: 0.12)
                    : Colors.black.withValues(alpha: 0.08),
              ),
            ),
            child: Material(
              color: Colors.transparent,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 16),
                      decoration: BoxDecoration(
                        color: p.textMuted.withValues(alpha: 0.4),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      Icon(CupertinoIcons.checkmark_circle,
                          color: p.accent, size: 22),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Undone Tasks',
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: p.accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '$total left',
                          style: TextStyle(
                            color: p.accent,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  _BreakdownTile(
                    icon: CupertinoIcons.sun_max_fill,
                    iconColor: p.accent,
                    title: 'Day-to-Day Tasks',
                    subtitle: overduePersonal > 0
                        ? '$overduePersonal overdue'
                        : 'Personal today list',
                    count: undonePersonal,
                    onTap: () {
                      Navigator.of(ctx).pop();
                      context.go('/');
                    },
                  ),
                  const SizedBox(height: 10),
                  _BreakdownTile(
                    icon: CupertinoIcons.folder_fill,
                    iconColor: const Color(0xFFFFD166),
                    title: 'Projects & Groups',
                    subtitle: '$groupCount active workspace${groupCount == 1 ? '' : 's'}',
                    count: undoneProjects,
                    onTap: () {
                      Navigator.of(ctx).pop();
                      context.go('/projects');
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _IslandPill extends StatelessWidget {
  const _IslandPill({
    super.key,
    required this.expanded,
    required this.focus,
    required this.pulse,
    required this.timeLabel,
    required this.accent,
    required this.onTap,
    required this.onToggle,
    required this.onReset,
    required this.onOpenFocus,
  });

  final bool expanded;
  final FocusState focus;
  final Animation<double> pulse;
  final String timeLabel;
  final Color accent;
  final VoidCallback onTap;
  final VoidCallback onToggle;
  final VoidCallback onReset;
  final VoidCallback onOpenFocus;

  @override
  Widget build(BuildContext context) {
    final isWork = focus.phase == FocusPhase.work;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 380),
        curve: Curves.easeOutBack,
        padding: EdgeInsets.symmetric(
          horizontal: expanded ? 14 : 12,
          vertical: expanded ? 10 : 7,
        ),
        decoration: BoxDecoration(
          color: const Color(0xF20A0D0E), // OLED Dynamic Island black
          borderRadius: BorderRadius.circular(expanded ? 24 : 999),
          border: Border.all(
            color: accent.withValues(alpha: expanded ? 0.45 : 0.28),
            width: 1,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.45),
              blurRadius: expanded ? 28 : 18,
              offset: const Offset(0, 8),
            ),
            BoxShadow(
              color: accent.withValues(alpha: 0.14),
              blurRadius: expanded ? 22 : 12,
            ),
          ],
        ),
        child: AnimatedSize(
          duration: const Duration(milliseconds: 320),
          curve: Curves.easeOutCubic,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Animated glowing status dot
              AnimatedBuilder(
                animation: pulse,
                builder: (_, __) => Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: accent,
                    boxShadow: [
                      BoxShadow(
                        color: accent.withValues(
                            alpha: focus.running
                                ? 0.35 + 0.45 * pulse.value
                                : 0.25),
                        blurRadius: focus.running ? 8 + 4 * pulse.value : 4,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              // Progress mini ring
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  value: focus.progress,
                  strokeWidth: 2,
                  color: accent,
                  backgroundColor: Colors.white.withValues(alpha: 0.14),
                ),
              ),
              const SizedBox(width: 8),
              // Animated countdown digits
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                transitionBuilder: (child, anim) => FadeTransition(
                  opacity: anim,
                  child: SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(0, 0.22),
                      end: Offset.zero,
                    ).animate(anim),
                    child: child,
                  ),
                ),
                child: Text(
                  timeLabel,
                  key: ValueKey<String>(timeLabel),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              if (expanded) ...[
                const SizedBox(width: 8),
                Text(
                  isWork ? 'FOCUS' : 'BREAK',
                  style: TextStyle(
                    color: accent,
                    fontSize: 9,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.8,
                  ),
                ),
                const SizedBox(width: 8),
                _IslandAction(
                  icon: focus.running
                      ? CupertinoIcons.pause_fill
                      : CupertinoIcons.play_fill,
                  color: accent,
                  onTap: onToggle,
                ),
                const SizedBox(width: 4),
                _IslandAction(
                  icon: CupertinoIcons.arrow_counterclockwise,
                  color: Colors.white70,
                  onTap: onReset,
                ),
                const SizedBox(width: 4),
                _IslandAction(
                  icon: CupertinoIcons.chevron_right,
                  color: Colors.white70,
                  onTap: onOpenFocus,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _IslandAction extends StatelessWidget {
  const _IslandAction({
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 26,
        height: 26,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.10),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 13, color: color),
      ),
    );
  }
}

class _UndoneBadgeButton extends StatelessWidget {
  const _UndoneBadgeButton({required this.count, required this.onTap});
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xF20A0D0E),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: (count > 0 ? p.accent : Colors.white)
                .withValues(alpha: count > 0 ? 0.35 : 0.16),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.35),
              blurRadius: 14,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              CupertinoIcons.list_bullet,
              size: 14,
              color: count > 0 ? p.accent : Colors.white70,
            ),
            const SizedBox(width: 5),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              transitionBuilder: (child, anim) => ScaleTransition(
                scale: CurvedAnimation(parent: anim, curve: Curves.easeOutBack),
                child: child,
              ),
              child: Text(
                '$count',
                key: ValueKey<int>(count),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BreakdownTile extends StatelessWidget {
  const _BreakdownTile({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.count,
    required this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: p.surface1.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: p.border.withValues(alpha: 0.6)),
        ),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: iconColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: iconColor, size: 19),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      color: p.textMuted,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            Text(
              '$count',
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 6),
            Icon(CupertinoIcons.chevron_right, size: 14, color: p.textMuted),
          ],
        ),
      ),
    );
  }
}
