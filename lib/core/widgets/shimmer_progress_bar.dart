import 'package:flutter/material.dart';
import '../theme/app_palette.dart';

/// Smooth GPU-friendly progress bar with a crisp highlight gradient.
/// Avoids continuous per-card `AnimationController.repeat()` repaints.
class ShimmerProgressBar extends StatelessWidget {
  const ShimmerProgressBar(
      {super.key,
      required this.value,
      this.height = 6,
      this.color,
      this.glow = true});
  final double value; // 0..1
  final double height;
  final Color? color;
  final bool glow;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final color = this.color ?? p.accent;
    final r = BorderRadius.circular(p.isTerminal ? 2 : 999);
    final clamped = value.clamp(0.0, 1.0);

    return RepaintBoundary(
      child: Container(
        height: height,
        width: double.infinity,
        decoration: BoxDecoration(
          color: const Color(0x0FFFFFFF),
          borderRadius: r,
        ),
        alignment: Alignment.centerLeft,
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: clamped),
          duration: const Duration(milliseconds: 550),
          curve: const Cubic(0.16, 1, 0.3, 1),
          builder: (_, v, __) {
            if (v < 0.005) return const SizedBox.shrink();
            return FractionallySizedBox(
              widthFactor: v,
              heightFactor: 1.0,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: r,
                  gradient: LinearGradient(
                    colors: [
                      color,
                      Color.lerp(color, Colors.white, 0.22) ?? color,
                      color,
                    ],
                  ),
                  boxShadow: glow
                      ? [
                          BoxShadow(
                            color: color.withValues(alpha: 0.35),
                            blurRadius: 6,
                          )
                        ]
                      : null,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
