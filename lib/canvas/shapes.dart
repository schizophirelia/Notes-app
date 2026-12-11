import 'dart:math' as math;
import 'dart:ui';

/// Turns a hand-drawn stroke into a clean shape, or returns null when it
/// doesn't look like one. Recognises straight lines, bent lines (two to four
/// straight segments, e.g. an arrow drawn in one go), circles, ellipses,
/// triangles, rectangles and other polygons.
List<Offset>? recognizeShape(List<Offset> pts) {
  if (pts.length < 6) return null;
  final bounds = _bounds(pts);
  final diag = math.sqrt(bounds.width * bounds.width + bounds.height * bounds.height);
  if (diag < 24) return null;
  var length = 0.0;
  for (var i = 1; i < pts.length; i++) {
    length += (pts[i] - pts[i - 1]).distance;
  }
  final closed = (pts.first - pts.last).distance < math.max(0.16 * length, 18);

  if (!closed) {
    final chord = (pts.last - pts.first).distance;
    if (chord > 30) {
      var maxDev = 0.0;
      for (final p in pts) {
        maxDev = math.max(maxDev, _distToSegment(p, pts.first, pts.last));
      }
      if (maxDev < 0.07 * chord) return _densify([pts.first, pts.last], closed: false);
    }
    final simple = _rdp(pts, 0.07 * diag);
    if (simple.length >= 3 && simple.length <= 5) return _densify(simple, closed: false);
    return null;
  }

  // Ellipse: in box-normalised coordinates every point is ~1 from the centre.
  final c = bounds.center;
  final rx = bounds.width / 2, ry = bounds.height / 2;
  if (rx > 8 && ry > 8) {
    final radii = [
      for (final p in pts) math.sqrt(math.pow((p.dx - c.dx) / rx, 2) + math.pow((p.dy - c.dy) / ry, 2))
    ];
    final mean = radii.reduce((a, b) => a + b) / radii.length;
    final sd = math.sqrt(radii.map((r) => (r - mean) * (r - mean)).reduce((a, b) => a + b) / radii.length);
    if (sd < 0.09 && mean > 0.75) {
      final round = (rx / ry - 1).abs() < 0.15;
      final ex = round ? (rx + ry) / 2 : rx, ey = round ? (rx + ry) / 2 : ry;
      return [
        for (var i = 0; i <= 72; i++)
          Offset(c.dx + ex * math.cos(i / 72 * 2 * math.pi), c.dy + ey * math.sin(i / 72 * 2 * math.pi))
      ];
    }
  }

  // Polygon: simplify, drop near-straight corners, then square up rectangles.
  final ring = _rdp([...pts, pts.first], 0.06 * diag);
  if (ring.length > 1 && (ring.first - ring.last).distance < 1) ring.removeLast();
  final corners = _dropFlatCorners(ring);
  if (corners.length == 4 && _axisAligned(corners)) {
    return _densify([bounds.topLeft, bounds.topRight, bounds.bottomRight, bounds.bottomLeft], closed: true);
  }
  if (corners.length >= 3 && corners.length <= 6) return _densify(corners, closed: true);
  return null;
}

Rect _bounds(List<Offset> pts) {
  var l = pts.first.dx, t = pts.first.dy, r = l, b = t;
  for (final p in pts) {
    l = math.min(l, p.dx);
    r = math.max(r, p.dx);
    t = math.min(t, p.dy);
    b = math.max(b, p.dy);
  }
  return Rect.fromLTRB(l, t, r, b);
}

double _distToSegment(Offset p, Offset a, Offset b) {
  final ab = b - a;
  final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
  if (len2 == 0) return (p - a).distance;
  final t = (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2).clamp(0.0, 1.0);
  return (p - (a + ab * t)).distance;
}

/// Ramer-Douglas-Peucker simplification.
List<Offset> _rdp(List<Offset> pts, double eps) {
  if (pts.length < 3) return [...pts];
  var maxD = 0.0, idx = 0;
  for (var i = 1; i < pts.length - 1; i++) {
    final d = _distToSegment(pts[i], pts.first, pts.last);
    if (d > maxD) {
      maxD = d;
      idx = i;
    }
  }
  if (maxD <= eps) return [pts.first, pts.last];
  final left = _rdp(pts.sublist(0, idx + 1), eps);
  final right = _rdp(pts.sublist(idx), eps);
  return [...left.sublist(0, left.length - 1), ...right];
}

/// Removes corners whose turn is under ~25° (they're points along an edge).
List<Offset> _dropFlatCorners(List<Offset> ring) {
  var pts = [...ring];
  var changed = true;
  while (changed && pts.length > 3) {
    changed = false;
    for (var i = 0; i < pts.length; i++) {
      final a = pts[(i - 1 + pts.length) % pts.length], b = pts[i], c = pts[(i + 1) % pts.length];
      final v1 = b - a, v2 = c - b;
      final turn = (math.atan2(v2.dy, v2.dx) - math.atan2(v1.dy, v1.dx)).abs() % (2 * math.pi);
      final t = turn > math.pi ? 2 * math.pi - turn : turn;
      if (t < 0.44 || v1.distance < 6) {
        pts.removeAt(i);
        changed = true;
        break;
      }
    }
  }
  return pts;
}

bool _axisAligned(List<Offset> quad) {
  for (var i = 0; i < 4; i++) {
    final d = quad[(i + 1) % 4] - quad[i];
    final a = math.atan2(d.dy.abs(), d.dx.abs()); // 0 = horizontal, pi/2 = vertical
    if (a > 0.21 && a < math.pi / 2 - 0.21) return false;
  }
  return true;
}

/// Adds points along each edge so pressure-width rendering stays smooth.
List<Offset> _densify(List<Offset> corners, {required bool closed}) {
  final pts = closed ? [...corners, corners.first] : corners;
  final out = <Offset>[];
  for (var i = 0; i < pts.length - 1; i++) {
    final a = pts[i], b = pts[i + 1];
    final n = math.max(2, ((b - a).distance / 12).ceil());
    for (var k = 0; k < n; k++) {
      out.add(Offset.lerp(a, b, k / n)!);
    }
  }
  out.add(pts.last);
  return out;
}
