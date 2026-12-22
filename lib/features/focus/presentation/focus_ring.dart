import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Progress ring with a soft glow under the arc and a glowing pointer dot
/// (`timerProgressRing` + `pointerGlowGroup` in the pulsing-timer design).
class FocusRingPainter extends CustomPainter {
  FocusRingPainter({
    required this.progress,
    required this.pulse,
    required this.accent,
    required this.track,
    required this.active,
    this.dialMinutes = 25,
    this.isTuning = false,
    this.isDark = true,
  });
  final double progress; // 0..1 elapsed
  final double pulse; // 0..1 breathing value
  final Color accent;
  final Color track;
  final bool active;
  final double dialMinutes; // target minutes on 60-min dial
  final bool isTuning;
  final bool isDark;

  static const _red = Color(0xFFEF4444);

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final outerR = size.width / 2 - 8;
    final midR = outerR * 0.72;
    final innerR = outerR * 0.44;
    final clamped = progress.clamp(0.0, 1.0);

    // Outer concentric plate
    final outerFill = isDark
        ? const Color(0xFF0B0E0F)
        : const Color(0xFFFFFFFF);
    final midFill = isDark
        ? const Color(0xFF121718)
        : const Color(0xFFF3F6F6);
    final rimStroke = isDark
        ? const Color(0xFF26302F)
        : const Color(0xFFD5DDDD);
    final inactiveTick = isDark
        ? const Color(0xFF899391)
        : const Color(0xFF475569);

    canvas.drawCircle(
      c,
      outerR,
      Paint()
        ..color = outerFill
        ..style = PaintingStyle.fill,
    );
    canvas.drawCircle(
      c,
      outerR,
      Paint()
        ..color = rimStroke
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );

    // Inner elevated ring plate
    canvas.drawCircle(
      c,
      midR,
      Paint()
        ..color = midFill
        ..style = PaintingStyle.fill,
    );
    canvas.drawCircle(
      c,
      midR,
      Paint()
        ..color = rimStroke
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );

    // Outer 60-tick precision scale
    for (var i = 0; i < 60; i++) {
      final isMajor = i % 5 == 0;
      final angle = -math.pi / 2 + (i / 60) * 2 * math.pi;
      final r1 = outerR - 4;
      final r2 = outerR - (isMajor ? 14 : 9);
      final p1 = Offset(c.dx + r1 * math.cos(angle), c.dy + r1 * math.sin(angle));
      final p2 = Offset(c.dx + r2 * math.cos(angle), c.dy + r2 * math.sin(angle));
      final passed = (i / 60) <= clamped;
      canvas.drawLine(
        p1,
        p2,
        Paint()
          ..color = passed
              ? accent.withValues(alpha: isMajor ? 0.95 : 0.7)
              : inactiveTick.withValues(alpha: isMajor ? 0.55 : 0.25)
          ..strokeWidth = isMajor ? 1.8 : 1.0
          ..strokeCap = StrokeCap.round,
      );
    }

    // Inner rim fine ticks
    for (var i = 0; i < 60; i++) {
      final isMajor = i % 5 == 0;
      final angle = -math.pi / 2 + (i / 60) * 2 * math.pi;
      final r1 = midR - 2;
      final r2 = midR - (isMajor ? 8 : 5);
      final p1 = Offset(c.dx + r1 * math.cos(angle), c.dy + r1 * math.sin(angle));
      final p2 = Offset(c.dx + r2 * math.cos(angle), c.dy + r2 * math.sin(angle));
      canvas.drawLine(
        p1,
        p2,
        Paint()
          ..color = inactiveTick.withValues(alpha: isMajor ? 0.45 : 0.2)
          ..strokeWidth = isMajor ? 1.2 : 0.8
          ..strokeCap = StrokeCap.round,
      );
    }

    // Progress arc along the outer rim
    final sweep = 2 * math.pi * clamped;
    if (sweep > 0.001) {
      final rect = Rect.fromCircle(center: c, radius: outerR - 1);
      canvas.drawArc(
        rect,
        -math.pi / 2,
        sweep,
        false,
        Paint()
          ..color = accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..strokeCap = StrokeCap.round,
      );
    }

    // Crisp red 12-o'clock indicator needle
    canvas.drawLine(
      Offset(c.dx, c.dy - outerR + 18),
      Offset(c.dx, c.dy - outerR - 1),
      Paint()
        ..color = _red
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(
      Offset(c.dx, c.dy - outerR - 1),
      3.5 + (active ? 1.2 * pulse : 0),
      Paint()..color = _red,
    );

    // Center dial bezel (theme-aware)
    canvas.drawCircle(
      c,
      innerR,
      Paint()
        ..color = isDark
            ? const Color(0xFF0A0C0D).withValues(alpha: 0.72)
            : const Color(0xFFFFFFFF)
        ..style = PaintingStyle.fill,
    );
    if (!isDark) {
      canvas.drawCircle(
        c,
        innerR,
        Paint()
          ..color = rimStroke
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
    }

    // Rotating live sweep hand in crisp red
    if (active || clamped > 0.001) {
      final handAngle = -math.pi / 2 + sweep;
      final tip = Offset(
        c.dx + (outerR - 18) * math.cos(handAngle),
        c.dy + (outerR - 18) * math.sin(handAngle),
      );
      canvas.drawLine(
        c,
        tip,
        Paint()
          ..color = _red.withValues(alpha: 0.85)
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawCircle(
        tip,
        4 + (active ? 1.5 * pulse : 0),
        Paint()
          ..color = _red.withValues(alpha: 0.35)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      );
      canvas.drawCircle(tip, 2.5, Paint()..color = _red);
    }

    // Target position indicator on the 60-minute rim (shows where user is dragging)
    final targetFrac = ((dialMinutes % 60) == 0 && dialMinutes > 0)
        ? 1.0
        : (dialMinutes % 60) / 60.0;
    final targetAngle = -math.pi / 2 + targetFrac * 2 * math.pi;
    final thumbPos = Offset(
      c.dx + outerR * math.cos(targetAngle),
      c.dy + outerR * math.sin(targetAngle),
    );
    final innerTick = Offset(
      c.dx + (outerR - 20) * math.cos(targetAngle),
      c.dy + (outerR - 20) * math.sin(targetAngle),
    );
    if (!active) {
      canvas.drawLine(
        innerTick,
        thumbPos,
        Paint()
          ..color = isTuning ? _red : accent
          ..strokeWidth = isTuning ? 2.5 : 2.0
          ..strokeCap = StrokeCap.round,
      );
    }
    canvas.drawCircle(
      thumbPos,
      isTuning ? 12 : 8,
      Paint()
        ..color = (isTuning ? _red : accent).withValues(alpha: isTuning ? 0.32 : 0.22)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, isTuning ? 8 : 5),
    );
    canvas.drawCircle(
      thumbPos,
      isTuning ? 7 : 5,
      Paint()..color = isTuning ? _red : accent,
    );
    canvas.drawCircle(
      thumbPos,
      isTuning ? 3 : 2,
      Paint()..color = Colors.white,
    );
  }

  @override
  bool shouldRepaint(FocusRingPainter o) =>
      o.progress != progress ||
      o.pulse != pulse ||
      o.active != active ||
      o.accent != accent ||
      o.dialMinutes != dialMinutes ||
      o.isTuning != isTuning ||
      o.isDark != isDark;
}
