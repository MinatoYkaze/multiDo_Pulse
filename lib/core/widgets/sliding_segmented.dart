import 'package:flutter/material.dart';
import '../theme/app_palette.dart';

/// Segmented control with a spring-sliding pill (`selectSegmentTab` in
/// projects_lists_with_animated_swipe_shimmer).
class SlidingSegmented extends StatelessWidget {
  const SlidingSegmented({
    super.key,
    required this.labels,
    required this.index,
    required this.onChanged,
  });
  final List<String> labels;
  final int index;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final r = p.isTerminal ? 4.0 : 10.0;
    return Container(
      height: 40,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: p.surface2,
        borderRadius: BorderRadius.circular(r),
      ),
      child: LayoutBuilder(builder: (_, c) {
        final w = c.maxWidth / labels.length;
        return Stack(children: [
          AnimatedPositioned(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            left: w * index,
            top: 0,
            bottom: 0,
            width: w,
            child: Container(
              decoration: BoxDecoration(
                color: p.surface3,
                borderRadius: BorderRadius.circular(p.isTerminal ? 2.0 : 6.0),
              ),
            ),
          ),
          Row(children: [
            for (var i = 0; i < labels.length; i++)
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onChanged(i),
                  child: Center(
                    child: AnimatedDefaultTextStyle(
                      duration: const Duration(milliseconds: 120),
                      style: t.labelLarge!.copyWith(
                        color: i == index ? p.textPrimary : p.textMuted,
                        fontWeight: FontWeight.w500,
                      ),
                      child: Text(labels[i], maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ),
              ),
          ]),
        ]);
      }),
    );
  }
}
