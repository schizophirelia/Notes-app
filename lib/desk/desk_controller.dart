import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../data/local_store.dart';
import '../models/models.dart';
import 'desk_layout.dart';
import 'desk_sprites.dart';

/// What is under the finger while something is moved: a notebook, or a mat
/// with everything lying on it.
sealed class DeskGrab {}

class GrabbedItem extends DeskGrab {
  GrabbedItem(this.item);
  final DeskItem item;
}

class GrabbedMat extends DeskGrab {
  GrabbedMat(this.mat);
  final DeskMat mat;
}

/// The desk's camera, what lies on it, and moving both around. Listeners
/// (just the painter) are told whenever a new frame is needed; no widget is
/// rebuilt while the desk moves.
class DeskController extends ChangeNotifier {
  DeskController(this.store, TickerProvider vsync) {
    _ticker = vsync.createTicker(_tick);
    sprites = DeskSprites(store, onReady: _paintSoon, isMoving: () => moving, now: () => _clock.elapsed);
    _clock.start();
  }

  final LocalStore store;
  late final Ticker _ticker;
  late final DeskSprites sprites;
  final _clock = Stopwatch();

  DeskLayout layout = DeskLayout();
  Map<String, DeskBook> books = {};
  Map<String, Folder> folders = {};

  /// Notebooks matching the search, or null when not searching.
  Set<String>? matches;

  // ---- camera --------------------------------------------------------------------

  static const maxScale = 7.0;

  Size view = Size.zero;

  /// The spot on the desk in the middle of the screen.
  Offset centre = Offset.zero;
  double scale = 1;

  Offset toDesk(Offset screen) => (screen - view.center(Offset.zero)) / scale + centre;
  Offset toScreen(Offset desk) => (desk - centre) * scale + view.center(Offset.zero);
  Rect get visible => Rect.fromCenter(center: centre, width: view.width / scale, height: view.height / scale);

  /// Zoomed out until everything fits, and a little further.
  double get minScale {
    final b = layout.bounds;
    return b == null ? 0.3 : math.min(0.3, _fitScale(b) * 0.7);
  }

  double _fitScale(Rect r) => math.min(view.width / r.width, view.height / r.height);

  /// Changes whenever a finger is on the desk or it is still gliding.
  bool get moving => _touching || _glide != null || _flight != null;
  bool _touching = false;

  void setView(Size size) {
    if (size == view) return;
    view = size;
    if (_needsFirstLook && books.isNotEmpty) _firstLook();
  }

  bool _needsFirstLook = true;

  void _firstLook() {
    if (view.isEmpty) return;
    _needsFirstLook = false;
    if (layout.cameraCentre case final c?) {
      centre = c;
      scale = layout.cameraScale.clamp(minScale, maxScale);
      _keepInReach();
    } else if (_showing(layout.bounds) case (final c, final s)?) {
      centre = c;
      scale = s;
    }
  }

  /// The camera that shows all of [area], clear of the bar on top.
  (Offset, double)? _showing(Rect? area, {double most = 1.6}) {
    if (area == null || view.isEmpty) return null;
    const top = 84.0, side = 28.0;
    final s = math
        .min((view.width - 2 * side) / area.width, (view.height - top - side) / area.height)
        .clamp(0.02, most)
        .toDouble();
    return (area.center - Offset(0, (top - side) / 2 / s), s);
  }

  /// Some of the desk always stays on screen, so it can't get lost.
  void _keepInReach() {
    final b = layout.bounds;
    if (b == null) return;
    final keep = math.min(120.0, view.shortestSide / 3) / scale;
    final half = Offset(view.width, view.height) / 2 / scale;
    double hold(double v, double lo, double hi) => lo > hi ? (lo + hi) / 2 : v.clamp(lo, hi);
    centre = Offset(hold(centre.dx, b.left - half.dx + keep, b.right + half.dx - keep),
        hold(centre.dy, b.top - half.dy + keep, b.bottom + half.dy - keep));
  }

  void touchDown() {
    _glide = null;
    _flight = null;
    _touching = true;
  }

  void touchUp() {
    if (!_touching) return;
    _touching = false;
    sprites.settled();
  }

  /// Zooms by [factor] around [focus], which moved by [pan] (both on screen).
  void zoomPan(Offset focus, Offset pan, double factor) {
    final under = toDesk(focus - pan);
    scale = (scale * factor).clamp(minScale, maxScale);
    centre = under - (focus - view.center(Offset.zero)) / scale;
    _keepInReach();
    notifyListeners();
  }

  // Gliding on after a flick, in screen pixels.
  FrictionSimulation? _glide;
  Offset _glideDirection = Offset.zero;
  double _glided = 0;
  Duration? _glideStart;

  void fling(Offset velocity) {
    final speed = velocity.distance;
    if (speed < 80) return;
    _glideDirection = velocity / speed;
    _glide = FrictionSimulation(0.045, 0, math.min(speed, 7000), tolerance: const Tolerance(velocity: 12));
    _glided = 0;
    _glideStart = null;
    _run();
  }

  // Flying to a spot.
  (Rect, Rect)? _flight;
  Duration? _flightStart;
  static const _flightTime = Duration(milliseconds: 480);

  void flyTo(Rect? area, {double most = 1.6}) {
    final to = _showing(area, most: most);
    if (to == null) return;
    _glide = null;
    final (c, s) = to;
    _flight = (visible, Rect.fromCenter(center: c, width: view.width / s, height: view.height / s));
    _flightStart = null;
    _run();
  }

  void showAll() => flyTo(layout.bounds);

  // ---- frames ----------------------------------------------------------------------

  bool fading = false;
  bool _paintPlanned = false;

  void _paintSoon() {
    if (_paintPlanned || _disposed) return;
    _paintPlanned = true;
    _run();
  }

  void _run() {
    if (!_ticker.isActive && !_disposed) _ticker.start();
  }

  void _tick(Duration t) {
    final wasMoving = moving;
    var more = false;
    if (_glide case final g?) {
      final s = (t - (_glideStart ??= t)).inMicroseconds / 1e6;
      final x = g.x(s);
      centre -= _glideDirection * (x - _glided) / scale;
      _glided = x;
      _keepInReach();
      g.isDone(s) ? _glide = null : more = true;
    }
    if (_flight case (final from, final to)?) {
      final p = ((t - (_flightStart ??= t)).inMicroseconds / _flightTime.inMicroseconds).clamp(0.0, 1.0);
      final r = Rect.lerp(from, to, Curves.easeInOutCubic.transform(p))!;
      centre = r.center;
      scale = view.width / r.width;
      p >= 1 ? _flight = null : more = true;
    }
    if (_grabbed != null && _edgePan()) more = true;
    if (_slideFrom != null) {
      final p = ((t - (_slideStart ??= t)).inMicroseconds / _flightTime.inMicroseconds).clamp(0.0, 1.0);
      slide = Curves.easeInOutCubic.transform(p);
      p >= 1 ? _slideFrom = null : more = true;
    }
    _paintPlanned = false;
    notifyListeners();
    // Painting says whether pictures are still fading in, a frame late.
    if (!more && !fading && !_paintPlanned) _ticker.stop();
    if (wasMoving && !moving) sprites.settled();
  }

  /// Called by the painter: some pictures are still fading in.
  void keepFading(bool still) {
    fading = still;
    if (still && !_ticker.isActive) SchedulerBinding.instance.addPostFrameCallback((_) => _run());
  }

  // ---- moving things -----------------------------------------------------------------

  DeskGrab? _grabbed;
  DeskGrab? get grabbed => _grabbed;
  Offset _grabOffset = Offset.zero;
  Offset _finger = Offset.zero;

  DeskItem? itemAt(Offset screen) {
    final p = toDesk(screen);
    return layout.items.reversed.where((i) => i.fullRect.contains(p)).firstOrNull;
  }

  bool grab(Offset screen, {bool mats = true}) {
    final p = toDesk(screen);
    if (itemAt(screen) case final item?) {
      layout.items
        ..remove(item)
        ..add(item); // on top of the others from now on
      _grabbed = GrabbedItem(item);
      _grabOffset = item.pos - p;
    } else if (layout.mats.reversed.where((m) => m.rect.contains(p)).firstOrNull case final mat? when mats) {
      layout.mats
        ..remove(mat)
        ..add(mat);
      _grabbed = GrabbedMat(mat);
      _grabOffset = mat.rect.topLeft - p;
    } else {
      return false;
    }
    _finger = screen;
    notifyListeners();
    return true;
  }

  void dragTo(Offset screen) {
    if (_grabbed == null) return;
    _finger = screen;
    _placeGrabbed();
    if (_edgeSpeed != Offset.zero) _run();
    notifyListeners();
  }

  void _placeGrabbed() {
    final to = toDesk(_finger) + _grabOffset;
    switch (_grabbed!) {
      case GrabbedItem(:final item):
        item.pos = to;
      case GrabbedMat(:final mat):
        layout.moveMat(mat, to - mat.rect.topLeft);
    }
  }

  /// How fast the desk moves along while something is held near its edge.
  Offset get _edgeSpeed {
    const edge = 56.0, fastest = 11.0;
    double push(double at, double size) => at < edge
        ? -(edge - at) / edge
        : at > size - edge
            ? (at - size + edge) / edge
            : 0;
    return Offset(push(_finger.dx, view.width).clamp(-1.0, 1.0), push(_finger.dy, view.height).clamp(-1.0, 1.0)) *
        fastest;
  }

  bool _edgePan() {
    final v = _edgeSpeed;
    if (v == Offset.zero) return false;
    centre += v / scale;
    _placeGrabbed();
    return true;
  }

  /// Puts down what was held, where it is.
  Future<void> drop() async {
    if (_grabbed == null) return;
    _grabbed = null;
    notifyListeners();
    await save();
  }

  // Sliding into place after tidying up.
  Map<String, Offset>? _slideFrom;
  Map<String, Rect> _slideMats = const {};
  Duration? _slideStart;
  double slide = 1;

  Offset posOf(DeskItem i) {
    final from = _slideFrom?[i.id];
    return from == null ? i.pos : Offset.lerp(from, i.pos, slide)!;
  }

  Rect rectOf(DeskMat m) {
    final from = _slideFrom == null ? null : _slideMats[m.folderId];
    return from == null ? m.rect : Rect.lerp(from, m.rect, slide)!;
  }

  /// Swaps in another layout, sliding everything to its new place.
  Future<void> _rearrange(DeskLayout to) async {
    _slideFrom = {for (final i in layout.items) i.id: i.pos};
    _slideMats = {for (final m in layout.mats) m.folderId: m.rect};
    _slideStart = null;
    slide = 0;
    layout = to;
    showAll();
    await save();
  }

  /// Lays everything out in rows again. Returns how it was, for undoing.
  Future<Map<String, dynamic>> tidy() async {
    final before = layout.toJson();
    await _rearrange(DeskLayout()..tidy([for (final b in books.values) b.meta], folders.values.toList()));
    return before;
  }

  Future<void> undoTidy(Map<String, dynamic> before) async {
    final old = DeskLayout.fromJson(before)..update([for (final b in books.values) b.meta], folders.values.toList());
    await _rearrange(old);
  }

  // ---- library ------------------------------------------------------------------------

  bool loaded = false;
  int _loads = 0;

  Future<void> load({required String? Function(DateTime?) examBadge}) async {
    final turn = ++_loads;
    final saved = loaded ? null : await store.loadDesk();
    final list = await store.listNotebooks();
    final f = await store.loadFolders();
    if (_disposed || turn != _loads) return;
    if (!loaded) layout = DeskLayout.fromJson(saved);
    final all = [
      for (final m in list)
        if (m.deletedAt == null) DeskBook(m, badge: examBadge(m.examDate))
    ];
    folders = {for (final x in f) x.id: x};
    books = {for (final b in all) b.meta.id: b};
    final changed = layout.update([for (final b in all) b.meta], f);
    if (_grabbed case GrabbedItem(:final item) when !layout.items.contains(item)) _grabbed = null;
    if (_grabbed case GrabbedMat(:final mat) when !layout.mats.contains(mat)) _grabbed = null;
    loaded = true;
    sprites.setBooks(all);
    if (_needsFirstLook && all.isNotEmpty) _firstLook();
    notifyListeners();
    // Not waited for: the desk can be used while its places are being saved.
    if (changed) unawaited(save());
  }

  /// Dims everything whose title doesn't contain [query] and moves to what does.
  void search(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) {
      matches = null;
      notifyListeners();
      return;
    }
    final inFolders = {
      for (final f in folders.values)
        if (f.name.toLowerCase().contains(q)) f.id
    };
    matches = {
      for (final b in books.values)
        if (b.meta.title.toLowerCase().contains(q) || inFolders.contains(b.meta.folderId)) b.meta.id
    };
    Rect? area;
    for (final i in layout.items.where((i) => matches!.contains(i.id))) {
      area = area?.expandToInclude(i.fullRect) ?? i.fullRect;
    }
    area == null ? notifyListeners() : flyTo(area.inflate(30));
  }

  Future<void> save() async {
    if (!loaded) return;
    if (!_needsFirstLook) {
      layout
        ..cameraCentre = centre
        ..cameraScale = scale;
    }
    try {
      await store.saveDesk(layout.toJson());
    } catch (_) {
      // A full disk must not get in the way of using the desk.
    }
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _ticker.dispose();
    sprites.dispose();
    super.dispose();
  }
}
