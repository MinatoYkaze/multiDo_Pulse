import 'dart:async';
import 'package:flutter/material.dart';

/// Animated strike-through across single-line text without expensive
/// `LayoutBuilder` or `TextPainter.layout()` calls during `build()`.
class StrikeText extends StatelessWidget {
  const StrikeText(this.text,
      {super.key,
      required this.struck,
      required this.style,
      required this.lineColor});
  final String text;
  final bool struck;
  final TextStyle style;
  final Color lineColor;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Stack(
            alignment: Alignment.centerLeft,
            children: [
              AnimatedDefaultTextStyle(
                style: style,
                duration: const Duration(milliseconds: 220),
                child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
              Positioned.fill(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween<double>(end: struck ? 1.0 : 0.0),
                    duration: const Duration(milliseconds: 260),
                    curve: const Cubic(0.16, 1, 0.3, 1),
                    builder: (_, v, __) => v <= 0.001
                        ? const SizedBox.shrink()
                        : FractionallySizedBox(
                            widthFactor: v,
                            child: Container(height: 1.5, color: lineColor),
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// GPU-composited staggered entrance animation for the first visible items.
/// Items beyond index 11 render immediately without allocating controllers.
class Entrance extends StatefulWidget {
  const Entrance(
      {super.key,
      required this.index,
      required this.enabled,
      required this.child});
  final int index;
  final bool enabled;
  final Widget child;

  @override
  State<Entrance> createState() => _EntranceState();
}

class _EntranceState extends State<Entrance>
    with SingleTickerProviderStateMixin {
  AnimationController? _c;
  Animation<double>? _fade;
  Animation<Offset>? _slide;
  Timer? _timer;

  bool get _shouldAnimate => widget.enabled && widget.index < 12;

  @override
  void initState() {
    super.initState();
    if (!_shouldAnimate) return;
    final c = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 360),
    );
    final curved = CurvedAnimation(
      parent: c,
      curve: const Cubic(0.16, 1, 0.3, 1),
    );
    _c = c;
    _fade = curved;
    _slide = Tween<Offset>(
      begin: const Offset(0, 0.04),
      end: Offset.zero,
    ).animate(curved);

    final delay = 25 + 35 * widget.index;
    _timer = Timer(Duration(milliseconds: delay), () {
      if (mounted) c.forward();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fade = _fade;
    final slide = _slide;
    if (fade == null || slide == null) {
      return widget.child;
    }
    return FadeTransition(
      opacity: fade,
      child: SlideTransition(
        position: slide,
        child: widget.child,
      ),
    );
  }
}

/// Shared-element title. The flight lerps between the list and detail text
/// styles so the title grows smoothly instead of re-wrapping mid-flight.
class HeroTitle extends StatelessWidget {
  const HeroTitle({
    super.key,
    required this.tag,
    required this.text,
    required this.fromStyle,
    required this.toStyle,
    required this.child,
  });
  final Object tag;
  final String text;
  final TextStyle fromStyle; // list
  final TextStyle toStyle; // detail
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Hero(
      tag: tag,
      flightShuttleBuilder: (_, anim, __, ___, ____) => AnimatedBuilder(
        animation: anim,
        builder: (_, __) => Material(
          type: MaterialType.transparency,
          child: Text(
            text,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: TextStyle.lerp(fromStyle, toStyle, anim.value),
          ),
        ),
      ),
      child: Material(type: MaterialType.transparency, child: child),
    );
  }
}
