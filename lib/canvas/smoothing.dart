import 'dart:math' as math;

/// The "One Euro" filter (Casiez et al.), run on each pen point as it
/// arrives: steady when the pen moves slowly (no digitiser jitter), quick
/// when it moves fast (little lag). Because it smooths while you write, the
/// line you see is the line that stays: nothing shifts when the pen lifts.
class OneEuro2D {
  OneEuro2D({required this.minCutoff, required this.beta, this.dCutoff = 1.0});

  /// [level] 1 is light, 2 is strong (the pen panel's smoothing setting).
  factory OneEuro2D.forLevel(int level) =>
      level >= 2 ? OneEuro2D(minCutoff: 4.0, beta: 0.06) : OneEuro2D(minCutoff: 10.0, beta: 0.2);

  /// Cutoff in Hz when the pen is still, and how fast it rises with speed
  /// (in page units per second).
  final double minCutoff, beta, dCutoff;

  double? _t;
  double _x = 0, _y = 0, _dx = 0, _dy = 0;

  static double _alpha(double cutoff, double dt) {
    final tau = 1.0 / (2 * math.pi * cutoff);
    return 1.0 / (1.0 + tau / dt);
  }

  void reset(double x, double y, double timeMs) {
    _x = x;
    _y = y;
    _dx = 0;
    _dy = 0;
    _t = timeMs;
  }

  /// Filters a point taken at [timeMs] and returns the smoothed (x, y).
  (double, double) filter(double x, double y, double timeMs) {
    final t0 = _t;
    if (t0 == null) {
      reset(x, y, timeMs);
      return (x, y);
    }
    // Samples with the same or a wrong time still count as a short step.
    final dt = math.max(timeMs - t0, 1.0) / 1000.0;
    _t = math.max(timeMs, t0);
    final ad = _alpha(dCutoff, dt);
    _dx += ad * ((x - _x) / dt - _dx);
    _dy += ad * ((y - _y) / dt - _dy);
    final speed = math.sqrt(_dx * _dx + _dy * _dy);
    final a = _alpha(minCutoff + beta * speed, dt);
    _x += a * (x - _x);
    _y += a * (y - _y);
    return (_x, _y);
  }
}
