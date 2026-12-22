import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../features/focus/presentation/focus_controller.dart';
import '../theme/app_palette.dart';
import '../theme/theme_controller.dart';
import '../widgets/dynamic_island.dart';

class _NavItem {
  const _NavItem(this.icon, this.label);
  final IconData icon;
  final String label;
}

const _items = <_NavItem>[
  _NavItem(Icons.task_alt_rounded, 'Today'),
  _NavItem(Icons.timer_outlined, 'Focus'),
  _NavItem(Icons.folder_outlined, 'Projects'),
  _NavItem(Icons.insights_rounded, 'Analytics'),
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
    return PopScope(
      canPop: shell.currentIndex == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && shell.currentIndex != 0) {
          ref.read(hapticsProvider).selection();
          shell.goBranch(0);
        }
      },
      child: Scaffold(
      extendBody: true,
      resizeToAvoidBottomInset: false,
      body: Stack(
        children: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 340),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (child, anim) {
              final slide = Tween<Offset>(
                begin: const Offset(0, 0.04),
                end: Offset.zero,
              ).animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic));
              final scale = Tween<double>(begin: 0.96, end: 1.0).animate(
                CurvedAnimation(parent: anim, curve: Curves.easeOutCubic),
              );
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
          ),
          const DynamicIslandOverlay(),
        ],
      ),
      bottomNavigationBar: _LiquidNavBar(
        index: shell.currentIndex,
        onTap: (i) {
          ref.read(hapticsProvider).selection();
          shell.goBranch(i, initialLocation: i == shell.currentIndex);
        },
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
