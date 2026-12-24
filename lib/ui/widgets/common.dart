import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../analysis/motion.dart';

const passColor = Color(0xFF2E7D32);
const failColor = Color(0xFFC62828);

/// Small labelled value tile.
class StatTile extends StatelessWidget {
  const StatTile({super.key, required this.label, required this.value, this.icon, this.color, this.sub});
  final String label;
  final String value;
  final IconData? icon;
  final Color? color;
  final String? sub;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          if (icon != null) Icon(icon, size: 16, color: color ?? t.colorScheme.onSurfaceVariant),
          if (icon != null) const SizedBox(width: 4),
          Flexible(child: Text(label, style: t.textTheme.labelMedium, overflow: TextOverflow.ellipsis)),
        ]),
        const SizedBox(height: 4),
        Text(value,
            style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700, color: color),
            maxLines: 1,
            overflow: TextOverflow.ellipsis),
        if (sub != null) Text(sub!, style: t.textTheme.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis),
      ]),
    );
  }
}

/// Semicircular tilt gauge, ±60°.
class TiltGauge extends StatelessWidget {
  const TiltGauge({super.key, required this.tilt, this.fallAngle = 45, this.size = 150});
  final double? tilt;
  final double fallAngle;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final v = tilt;
    final color = v == null
        ? t.disabledColor
        : (v.abs() >= fallAngle ? failColor : (v.abs() >= 8 ? Colors.orange : passColor));
    return SizedBox(
      width: size,
      height: size * 0.62,
      child: CustomPaint(
        painter: _GaugePainter(v, color, t.colorScheme.outlineVariant, fallAngle),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Text(v == null ? '—' : '${v.toStringAsFixed(1)}°',
              style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold, color: color)),
        ),
      ),
    );
  }
}

class _GaugePainter extends CustomPainter {
  _GaugePainter(this.value, this.color, this.track, this.fall);
  final double? value;
  final Color color, track;
  final double fall;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height * 0.95);
    final r = size.width / 2 - 8;
    final rect = Rect.fromCircle(center: c, radius: r);
    const range = 60.0;
    double ang(double deg) => -math.pi / 2 + (deg.clamp(-range, range) / range) * (math.pi / 2);
    canvas.drawArc(rect, math.pi, math.pi, false, Paint()
      ..color = track
      ..style = PaintingStyle.stroke
      ..strokeWidth = 10);
    // Danger zones.
    final danger = Paint()
      ..color = failColor.withValues(alpha: 0.5)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 10;
    canvas.drawArc(rect, math.pi, ang(-fall) + math.pi, false, danger);
    canvas.drawArc(rect, ang(fall), -ang(fall), false, danger);
    if (value != null) {
      final a = ang(value!);
      canvas.drawLine(c, c + Offset(math.cos(a), math.sin(a)) * (r - 4), Paint()
        ..color = color
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round);
    }
    canvas.drawCircle(c, 5, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _GaugePainter old) => old.value != value || old.color != color;
}

/// Minimal line chart for a time series.
class Sparkline extends StatelessWidget {
  const Sparkline({super.key, required this.values, this.height = 60, this.color, this.symmetric = true});
  final List<double> values;
  final double height;
  final Color? color;
  final bool symmetric;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: height,
        width: double.infinity,
        child: CustomPaint(
          painter: _SparkPainter(values, color ?? Theme.of(context).colorScheme.primary,
              Theme.of(context).colorScheme.outlineVariant, symmetric),
        ),
      );
}

class _SparkPainter extends CustomPainter {
  _SparkPainter(this.v, this.color, this.axis, this.symmetric);
  final List<double> v;
  final Color color, axis;
  final bool symmetric;

  @override
  void paint(Canvas canvas, Size size) {
    if (v.length < 2) return;
    var lo = v.reduce(math.min), hi = v.reduce(math.max);
    if (symmetric) {
      final m = math.max(5.0, math.max(lo.abs(), hi.abs()));
      lo = -m;
      hi = m;
      final y0 = size.height / 2;
      canvas.drawLine(Offset(0, y0), Offset(size.width, y0), Paint()..color = axis);
    }
    if (hi - lo < 1e-6) hi = lo + 1;
    final path = Path();
    for (var i = 0; i < v.length; i++) {
      final x = i / (v.length - 1) * size.width;
      final y = size.height - (v[i] - lo) / (hi - lo) * size.height;
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    canvas.drawPath(path, Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}

class VerdictBadge extends StatelessWidget {
  const VerdictBadge({super.key, required this.passed, this.big = false});
  final bool passed;
  final bool big;

  @override
  Widget build(BuildContext context) => Container(
        padding: EdgeInsets.symmetric(horizontal: big ? 20 : 10, vertical: big ? 8 : 4),
        decoration: BoxDecoration(color: passed ? passColor : failColor, borderRadius: BorderRadius.circular(20)),
        child: Text(passed ? 'GEÇTİ' : 'KALDI',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: big ? 22 : 12)),
      );
}

String batteryText(double? b) => b == null ? '—' : '%${b.toStringAsFixed(0)}';

IconData batteryIcon(double? b, bool charging) {
  if (charging) return Icons.battery_charging_full;
  if (b == null) return Icons.battery_unknown;
  if (b > 85) return Icons.battery_full;
  if (b > 60) return Icons.battery_5_bar;
  if (b > 40) return Icons.battery_4_bar;
  if (b > 20) return Icons.battery_2_bar;
  return Icons.battery_alert;
}

/// Large card showing what the robot is doing right now.
class MotionCard extends StatelessWidget {
  const MotionCard({super.key, required this.motion, this.margin, this.compact = false});
  final MotionSnapshot motion;
  final EdgeInsetsGeometry? margin;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final m = motion;
    final color = switch (m.state) {
      MotionState.fallen => failColor,
      MotionState.recovering => Colors.orange,
      MotionState.staticBalance => passColor,
      MotionState.unknown => Colors.grey,
      _ => t.colorScheme.primary,
    };
    final icon = switch (m.dir) {
      MoveDir.forward => Icons.arrow_upward_rounded,
      MoveDir.backward => Icons.arrow_downward_rounded,
      MoveDir.left => Icons.rotate_left_rounded,
      MoveDir.right => Icons.rotate_right_rounded,
      MoveDir.none => switch (m.state) {
          MotionState.staticBalance => Icons.accessibility_new_rounded,
          MotionState.recovering => Icons.sync_problem_rounded,
          MotionState.fallen => Icons.warning_rounded,
          _ => Icons.help_outline_rounded,
        },
    };
    return Card(
      margin: margin,
      child: Padding(
        padding: EdgeInsets.all(compact ? 10 : 16),
        child: Row(children: [
          Container(
            width: compact ? 44 : 64,
            height: compact ? 44 : 64,
            decoration: BoxDecoration(color: color.withValues(alpha: 0.12), shape: BoxShape.circle),
            child: Icon(icon, size: compact ? 28 : 38, color: color),
          ),
          SizedBox(width: compact ? 10 : 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(m.state.label,
                  style: (compact ? t.textTheme.titleMedium : t.textTheme.headlineSmall)?.copyWith(fontWeight: FontWeight.w700, color: color)),
              const SizedBox(height: 2),
              Text(
                m.dir == MoveDir.none
                    ? 'Yön: —'
                    : 'Yön: ${m.dir.label}  ·  ${m.state == MotionState.turning ? '${m.yawRateDps.abs().toStringAsFixed(0)}°/s' : '${(m.speed * 100).toStringAsFixed(0)} cm/s'}',
                style: t.textTheme.bodyMedium,
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}
