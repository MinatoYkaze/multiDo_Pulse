import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../features/auth/presentation/auth_controller.dart';
import '../../features/focus/presentation/focus_controller.dart';
import '../theme/app_palette.dart';
import '../theme/theme_controller.dart';
import '../widgets/apple_motion.dart';
import '../widgets/dynamic_island.dart';

class _NavItem {
  const _NavItem(this.icon, this.desktopIcon, this.label, this.desktopLabel);
  final IconData icon;
  final IconData desktopIcon;
  final String label;
  final String desktopLabel;
}

const _items = <_NavItem>[
  _NavItem(Icons.task_alt_rounded, Icons.check_circle_rounded, 'Today', 'Today'),
  _NavItem(Icons.timer_outlined, Icons.timer_outlined, 'Focus', 'Focus Mode'),
  _NavItem(Icons.folder_outlined, Icons.folder_outlined, 'Projects', 'Projects'),
  _NavItem(Icons.insights_rounded, Icons.insights_rounded, 'Analytics', 'Analytics'),
];

class AppShell extends ConsumerWidget {
  const AppShell({super.key, required this.shell});
  final StatefulNavigationShell shell;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // A finished focus block pops the milestone screen, whichever tab is open.
    ref.listen(focusControllerProvider.select((s) => s.milestone), (prev, next) {
      if (prev == null && next != null) {
        context.go('/focus/milestone');
      }
    });

    final isDesktop = MediaQuery.sizeOf(context).width >= 900;

    final animatedShell = AnimatedSwitcher(
      duration: Duration(milliseconds: isDesktop ? 360 : 340),
      switchInCurve: isDesktop ? AppleMotion.enterCurve : Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, anim) {
        final curve = isDesktop ? AppleMotion.enterCurve : Curves.easeOutCubic;
        final slide = Tween<Offset>(
          begin: Offset(0, isDesktop ? 0.03 : 0.04),
          end: Offset.zero,
        ).animate(CurvedAnimation(parent: anim, curve: curve));
        final scale = Tween<double>(
          begin: isDesktop ? 0.985 : 0.96,
          end: 1.0,
        ).animate(CurvedAnimation(parent: anim, curve: curve));
        return FadeTransition(
          opacity: anim,
          child: SlideTransition(
            position: slide,
            child: ScaleTransition(scale: scale, child: child),
          ),
        );
      },
      child: KeyedSubtree(
        key: ValueKey<int>(shell.currentIndex),
        child: shell,
      ),
    );

    void onSelectTab(int i) {
      ref.read(hapticsProvider).selection();
      shell.goBranch(i, initialLocation: i == shell.currentIndex);
    }

    return PopScope(
      canPop: shell.currentIndex == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && shell.currentIndex != 0) {
          ref.read(hapticsProvider).selection();
          shell.goBranch(0);
        }
      },
      child: isDesktop
          ? Scaffold(
              body: Row(
                children: [
                  _DesktopSidebar(
                    index: shell.currentIndex,
                    onTap: onSelectTab,
                  ),
                  Expanded(
                    child: Stack(
                      children: [
                        animatedShell,
                        const DynamicIslandOverlay(),
                      ],
                    ),
                  ),
                ],
              ),
            )
          : Scaffold(
              extendBody: true,
              resizeToAvoidBottomInset: false,
              body: Stack(
                children: [
                  animatedShell,
                  const DynamicIslandOverlay(),
                ],
              ),
              bottomNavigationBar: _LiquidNavBar(
                index: shell.currentIndex,
                onTap: onSelectTab,
              ),
            ),
    );
  }
}

class _DesktopSidebar extends ConsumerWidget {
  const _DesktopSidebar({required this.index, required this.onTap});
  final int index;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.palette;
    final user = ref.watch(authControllerProvider).valueOrNull;
    final displayName = user?.displayName ?? 'Pulse User';

    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: Container(
          width: 256,
          decoration: BoxDecoration(
            color: p.surface1.withValues(alpha: 0.82),
            border: Border(
              right: BorderSide(color: p.border, width: 1),
            ),
          ),
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Brand Mark
              AppleInteractiveSurface(
                hoverLift: 0,
                pressScale: 0.97,
                hoverScale: 1.02,
                onTap: () => onTap(0),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: const Color(0xFFB8F2E6),
                          borderRadius: BorderRadius.circular(14),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFFB8F2E6).withValues(alpha: 0.28),
                              blurRadius: 16,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        child: const Icon(
                          Icons.bolt_rounded,
                          color: Color(0xFF003731),
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Pulse',
                            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  color: p.textPrimary,
                                  height: 1.1,
                                ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Focus Suite',
                            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                  color: p.textMuted,
                                  fontWeight: FontWeight.w500,
                                ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 32),

              // Primary Navigation
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < _items.length; i++) ...[
                    _SidebarNavTile(
                      item: _items[i],
                      selected: i == index,
                      onTap: () => onTap(i),
                    ),
                    const SizedBox(height: 4),
                  ],
                ],
              ),

              const Spacer(),

              // Workspace Account Footer
              Container(
                padding: const EdgeInsets.only(top: 16),
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: p.border, width: 1)),
                ),
                child: AppleInteractiveSurface(
                  hoverLift: -1,
                  pressScale: 0.97,
                  onTap: () => context.push('/settings'),
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: p.surface2.withValues(alpha: 0.7),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: p.border, width: 1),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: p.accent.withValues(alpha: 0.16),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.person_rounded,
                            size: 18,
                            color: p.accent,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                                      color: p.textPrimary,
                                      fontWeight: FontWeight.w600,
                                    ),
                              ),
                              Text(
                                'Settings & Profile',
                                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                      color: p.textMuted,
                                    ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SidebarNavTile extends StatefulWidget {
  const _SidebarNavTile({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final _NavItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_SidebarNavTile> createState() => _SidebarNavTileState();
}

class _SidebarNavTileState extends State<_SidebarNavTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bgColor = widget.selected
        ? const Color(0xFFB8F2E6)
        : (_hovered ? p.surface3.withValues(alpha: 0.7) : Colors.transparent);
    final fgColor = widget.selected
        ? const Color(0xFF003731)
        : (_hovered ? p.textPrimary : p.textMuted);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AppleInteractiveSurface(
        hoverLift: 0,
        pressScale: 0.96,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: AppleMotion.springDuration,
          curve: AppleMotion.springCurve,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(14),
            boxShadow: widget.selected
                ? [
                    BoxShadow(
                      color: const Color(0xFFB8F2E6).withValues(alpha: 0.22),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          child: Row(
            children: [
              Icon(widget.item.desktopIcon, size: 20, color: fgColor),
              const SizedBox(width: 12),
              Text(
                widget.item.desktopLabel,
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      color: fgColor,
                      fontWeight: widget.selected ? FontWeight.w700 : FontWeight.w500,
                    ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LiquidNavBar extends StatelessWidget {
  const _LiquidNavBar({required this.index, required this.onTap});
  final int index;
  final ValueChanged<int> onTap;

  static const double _barHeight = 60.0;
  static const double _bumpHeight = 22.0;
  static const double _circleSize = 48.0;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final bottomPadding = bottomInset > 0 ? bottomInset : 10.0;
    final totalHeight = _barHeight + _bumpHeight + bottomPadding;

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: index.toDouble()),
      duration: const Duration(milliseconds: 800),
      curve: Curves.easeOutCubic,
      builder: (context, pos, _) {
        return SizedBox(
          height: totalHeight,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final tabWidth = width / _items.length;
              final centerX = tabWidth * (pos + 0.5);

              return Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _NavWavePainter(
                        centerX: centerX,
                        bumpHeight: _bumpHeight,
                        color: p.surface1,
                        borderColor: p.border,
                      ),
                    ),
                  ),
                  // Floating active circle inside the wave bump
                  Positioned(
                    left: centerX - _circleSize / 2,
                    top: _bumpHeight - (_circleSize * 0.36),
                    child: IgnorePointer(
                      child: Container(
                        width: _circleSize,
                        height: _circleSize,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              Color.lerp(p.accent, Colors.white, 0.32)!,
                              p.accent,
                              Color.lerp(p.accent, Colors.black, 0.16)!,
                            ],
                          ),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.35),
                            width: 1,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: p.accentGlow,
                              blurRadius: 18,
                              offset: const Offset(0, 6),
                            ),
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.45),
                              blurRadius: 10,
                              offset: const Offset(0, 5),
                            ),
                          ],
                        ),
                        child: Icon(
                          _items[index].icon,
                          size: 24,
                          color: p.onAccent,
                          shadows: [
                            Shadow(
                              color: Colors.black.withValues(alpha: 0.28),
                              offset: const Offset(0, 2),
                              blurRadius: 3,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  // Tap targets, swipe/drag gesture & inactive icons
                  Positioned(
                    left: 0,
                    right: 0,
                    top: _bumpHeight,
                    bottom: bottomPadding,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onHorizontalDragUpdate: (details) {
                        final target = (details.localPosition.dx / tabWidth)
                            .floor()
                            .clamp(0, _items.length - 1);
                        if (target != index) onTap(target);
                      },
                      child: Row(
                        children: [
                          for (var i = 0; i < _items.length; i++)
                            Expanded(
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => onTap(i),
                                child: Center(
                                  child: AnimatedOpacity(
                                    opacity: i == index ? 0.0 : 1.0,
                                    duration: const Duration(milliseconds: 650),
                                    child: Icon(
                                      _items[i].icon,
                                      size: 24,
                                      color: p.textMuted,
                                      shadows: [
                                        Shadow(
                                          color: Colors.black.withValues(alpha: 0.45),
                                          offset: const Offset(0, 2),
                                          blurRadius: 4,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}

class _NavWavePainter extends CustomPainter {
  const _NavWavePainter({
    required this.centerX,
    required this.bumpHeight,
    required this.color,
    required this.borderColor,
  });

  final double centerX;
  final double bumpHeight;
  final Color color;
  final Color borderColor;

  @override
  void paint(Canvas canvas, Size size) {
    const double spread = 58.0;
    const double cp = 28.0;
    final double y0 = bumpHeight;

    final path = Path()
      ..moveTo(0, y0)
      ..lineTo(centerX - spread, y0)
      ..cubicTo(
        centerX - cp, y0,
        centerX - cp, 0,
        centerX, 0,
      )
      ..cubicTo(
        centerX + cp, 0,
        centerX + cp, y0,
        centerX + spread, y0,
      )
      ..lineTo(size.width, y0)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();

    final fillPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    canvas.drawPath(path, fillPaint);

    final edgePath = Path()
      ..moveTo(0, y0)
      ..lineTo(centerX - spread, y0)
      ..cubicTo(
        centerX - cp, y0,
        centerX - cp, 0,
        centerX, 0,
      )
      ..cubicTo(
        centerX + cp, 0,
        centerX + cp, y0,
        centerX + spread, y0,
      )
      ..lineTo(size.width, y0);

    final strokePaint = Paint()
      ..color = borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    canvas.drawPath(edgePath, strokePaint);
  }

  @override
  bool shouldRepaint(covariant _NavWavePainter old) =>
      old.centerX != centerX ||
      old.bumpHeight != bumpHeight ||
      old.color != color ||
      old.borderColor != borderColor;
}
