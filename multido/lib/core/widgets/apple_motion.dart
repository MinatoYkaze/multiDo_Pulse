import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Shared Apple-precision motion tokens matching the Pulse Web design spec.
class AppleMotion {
  AppleMotion._();

  static const Curve enterCurve = Cubic(0.16, 1, 0.3, 1);
  static const Curve springCurve = Cubic(0.22, 1, 0.36, 1);
  static const Curve pressCurve = Cubic(0.2, 0, 0, 1);

  static const Duration pressDuration = Duration(milliseconds: 120);
  static const Duration springDuration = Duration(milliseconds: 280);
  static const Duration viewEnterDuration = Duration(milliseconds: 360);
}

/// Staggered entrance animation: fades in, rises 12px, and scales 0.985 -> 1.0.
class AppleEnter extends StatefulWidget {
  const AppleEnter({
    super.key,
    required this.child,
    this.delay = Duration.zero,
    this.duration = AppleMotion.viewEnterDuration,
    this.offsetY = 12.0,
    this.startScale = 0.985,
  });

  final Widget child;
  final Duration delay;
  final Duration duration;
  final double offsetY;
  final double startScale;

  @override
  State<AppleEnter> createState() => _AppleEnterState();
}

class _AppleEnterState extends State<AppleEnter>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _opacity;
  late final Animation<double> _slide;
  late final Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration);
    final curved = CurvedAnimation(
      parent: _controller,
      curve: AppleMotion.enterCurve,
    );
    _opacity = Tween<double>(begin: 0, end: 1).animate(
      CurvedAnimation(parent: _controller, curve: const Interval(0, 0.85, curve: Curves.easeOut)),
    );
    _slide = Tween<double>(begin: widget.offsetY, end: 0).animate(curved);
    _scale = Tween<double>(begin: widget.startScale, end: 1).animate(curved);

    if (widget.delay == Duration.zero) {
      _controller.forward();
    } else {
      Future.delayed(widget.delay, () {
        if (mounted) _controller.forward();
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) => Opacity(
        opacity: _opacity.value,
        child: Transform.translate(
          offset: Offset(0, _slide.value),
          child: Transform.scale(
            scale: _scale.value,
            child: child,
          ),
        ),
      ),
      child: widget.child,
    );
  }
}

/// Interactive spring-press & hover-lift wrapper for desktop cards/buttons.
class AppleInteractiveSurface extends StatefulWidget {
  const AppleInteractiveSurface({
    super.key,
    required this.child,
    this.onTap,
    this.hoverLift = -2.0,
    this.pressScale = 0.96,
    this.hoverScale = 1.0,
    this.borderRadius,
  });

  final Widget child;
  final VoidCallback? onTap;
  final double hoverLift;
  final double pressScale;
  final double hoverScale;
  final BorderRadius? borderRadius;

  @override
  State<AppleInteractiveSurface> createState() =>
      _AppleInteractiveSurfaceState();
}

class _AppleInteractiveSurfaceState extends State<AppleInteractiveSurface> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final scale = _pressed
        ? widget.pressScale
        : (_hovered ? widget.hoverScale : 1.0);
    final dy = _hovered && !_pressed ? widget.hoverLift : 0.0;

    return MouseRegion(
      cursor: widget.onTap != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: widget.onTap == null ? null : (_) => setState(() => _pressed = true),
        onTapUp: widget.onTap == null
            ? null
            : (_) => setState(() => _pressed = false),
        onTapCancel: widget.onTap == null ? null : () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: _pressed ? AppleMotion.pressDuration : AppleMotion.springDuration,
          curve: _pressed ? AppleMotion.pressCurve : AppleMotion.springCurve,
          transform: Matrix4.identity()
            ..translateByDouble(0.0, dy, 0.0, 1.0)
            ..scaleByDouble(scale, scale, 1.0, 1.0),
          transformAlignment: Alignment.center,
          child: widget.child,
        ),
      ),
    );
  }
}

/// Concentric breathing radar pulse rings used behind the desktop Sign-In card
/// and Focus Mode timer.
class RadarPulseRings extends StatefulWidget {
  const RadarPulseRings({
    super.key,
    required this.ringColor,
    this.innerSize = 420,
    this.outerSize = 640,
    this.strokeWidth = 1.0,
  });

  final Color ringColor;
  final double innerSize;
  final double outerSize;
  final double strokeWidth;

  @override
  State<RadarPulseRings> createState() => _RadarPulseRingsState();
}

class _RadarPulseRingsState extends State<RadarPulseRings>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 4500),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t1 = 0.5 - 0.5 * math.cos(_controller.value * 2 * math.pi);
          final t2 =
              0.5 - 0.5 * math.cos((_controller.value + 0.27) * 2 * math.pi);
          final scale1 = 1.0 + 0.045 * t1;
          final opacity1 = 0.35 + 0.30 * t1;
          final scale2 = 1.0 + 0.045 * t2;
          final opacity2 = 0.22 + 0.28 * t2;

          return Stack(
            alignment: Alignment.center,
            children: [
              Transform.scale(
                scale: scale2,
                child: Container(
                  width: widget.outerSize,
                  height: widget.outerSize,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: widget.ringColor.withValues(alpha: opacity2),
                      width: widget.strokeWidth,
                    ),
                  ),
                ),
              ),
              Transform.scale(
                scale: scale1,
                child: Container(
                  width: widget.innerSize,
                  height: widget.innerSize,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: widget.ringColor.withValues(alpha: opacity1),
                      width: widget.strokeWidth,
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
