import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import '../hand/handwriting.dart';
import '../models/models.dart';
import 'native_ink.dart';
import 'notebook_controller.dart';
import 'painters.dart';
import 'pen_history.dart';
import '../widgets/asset_image.dart';
import '../widgets/keyboard.dart';

const double kPageGap = 28;

/// All pages of a notebook in one continuous, zoomable column.
///
/// Input: a stylus (or one finger when "stylus only" is off) uses the current
/// tool on the page it touches. Two fingers scroll and pinch-zoom; with
/// "stylus only" on, one finger scrolls too, with momentum. The stylus eraser
/// end always erases.
class DocumentCanvas extends StatefulWidget {
  const DocumentCanvas({
    super.key,
    required this.c,
    required this.assetsDir,
    this.onVisiblePage,
    this.topInset = 16,
    this.bottomInset = 80,
    this.onOpenLink,
    this.onAudioTap,
    this.onTapGesture,
  });
  final NotebookController c;
  final String assetsDir;
  final ValueChanged<int>? onVisiblePage;

  /// Tapping a page link.
  final ValueChanged<PageLink>? onOpenLink;

  /// Tapping a word written or typed during a recording; the offset is where
  /// the tap was, in this widget.
  final void Function(AudioMoment, Offset)? onAudioTap;

  /// A two- or three-finger tap undid or redid something ("Undo"/"Redo").
  final ValueChanged<String>? onTapGesture;

  /// Space kept clear for the floating toolbars.
  final double topInset, bottomInset;

  @override
  State<DocumentCanvas> createState() => _DocumentCanvasState();
}

enum _Mode { none, draw, erase, lasso, move, resize, text, navigate, tape, tapeTap, laser, tap }

class _DocumentCanvasState extends State<DocumentCanvas> with SingleTickerProviderStateMixin {
  NotebookController get c => widget.c;

  double _scale = 1;
  Offset _offset = Offset.zero;
  bool _fitted = false;
  Size _viewport = Size.zero;

  final Map<int, Offset> _touches = {};
  final Map<int, VelocityTracker> _trackers = {};
  int? _toolPointer;
  _Mode _mode = _Mode.none;
  Offset? _downAt;
  Offset? _eraserAt;
  int _visiblePage = 0;
  Offset? _docDownAt; // on-page point where the tool pointer went down
  DateTime? _downTime;
  Tape? _tapeHit;

  // Ruler, in viewport coordinates.
  Offset? _rulerCenter;
  double _rulerAngle = -0.12;
  static const double _rulerHeight = 84;
  double get _rulerLength => math.max(_viewport.width * 0.8, 400);

  // Finger taps (when fingers don't draw) can reveal tapes and open links.
  Offset? _fingerDownAt;

  late final Ticker _ticker = createTicker(_onFling);
  Simulation? _flingX, _flingY;
  Duration? _flingStart;

  /// An eased move of the whole view (snap back after zooming out too far,
  /// fit width): from, to, and how long.
  (double, Offset, double, Offset)? _glide;
  static const _glideMs = 240.0;

  /// Bumped when only the view moved. Panning and zooming repaint just the
  /// transform; pages are rebuilt only when different ones come into view.
  final _viewTick = ValueNotifier<int>(0);
  (int, int) _builtRange = (-1, -1);

  /// The zoom level shown briefly while pinching ("150%").
  final _zoomLabel = ValueNotifier<String?>(null);
  Timer? _zoomLabelTimer;

  // ---- layout ----------------------------------------------------------------

  List<double> _tops = const [], _lefts = const [];
  double _docWidth = kPageWidth;
  double _docHeight = 0;
  double _maxW = kPageWidth, _maxH = 0;
  ViewMode? _laidOutAs;

  void _layout() {
    final pages = c.notebook.pages;
    final n = pages.length;
    _maxW = pages.fold<double>(0, (m, p) => math.max(m, p.width));
    _maxH = pages.fold<double>(0, (m, p) => math.max(m, p.height));
    final tops = List<double>.filled(n, 0), lefts = List<double>.filled(n, 0);
    switch (c.viewMode) {
      case ViewMode.scroll:
        var y = 0.0;
        for (var i = 0; i < n; i++) {
          tops[i] = y;
          lefts[i] = (_maxW - pages[i].width) / 2;
          y += pages[i].height + kPageGap;
        }
        _docWidth = _maxW;
        _docHeight = y - kPageGap;
      case ViewMode.twoUp:
        var y = 0.0;
        for (var i = 0; i < n; i += 2) {
          final rowH = math.max(pages[i].height, i + 1 < n ? pages[i + 1].height : 0.0);
          for (var k = i; k < math.min(i + 2, n); k++) {
            tops[k] = y;
            lefts[k] = (k - i) * (_maxW + kPageGap) + (_maxW - pages[k].width) / 2;
          }
          y += rowH + kPageGap;
        }
        _docWidth = n > 1 ? _maxW * 2 + kPageGap : _maxW;
        _docHeight = y - kPageGap;
      case ViewMode.book:
        for (var i = 0; i < n; i++) {
          lefts[i] = i * (_maxW + kPageGap * 3) + (_maxW - pages[i].width) / 2;
          tops[i] = (_maxH - pages[i].height) / 2;
        }
        _docWidth = n * (_maxW + kPageGap * 3) - kPageGap * 3;
        _docHeight = _maxH;
    }
    _tops = tops;
    _lefts = lefts;
  }

  /// A page added, removed or undone since the last build: positions have
  /// to follow before anything looks up a page by number.
  void _layoutIfStale() {
    if (_tops.length != c.notebook.pages.length) _layout();
  }

  Offset _pageOrigin(int i) {
    _layoutIfStale();
    return Offset(_lefts[i], _tops[i]);
  }

  Rect _pageRect(int i) => _pageOrigin(i) & Size(c.notebook.pages[i].width, c.notebook.pages[i].height);

  /// The page under a document point, or the nearest one.
  int _pageAt(Offset d) {
    _layoutIfStale();
    var best = 0;
    var bestDist = double.infinity;
    for (var i = 0; i < _tops.length; i++) {
      final r = _pageRect(i).inflate(kPageGap / 2);
      if (r.contains(d)) return i;
      final dx = math.max(0.0, math.max(r.left - d.dx, d.dx - r.right));
      final dy = math.max(0.0, math.max(r.top - d.dy, d.dy - r.bottom));
      final dist = dx * dx + dy * dy;
      if (dist < bestDist) {
        bestDist = dist;
        best = i;
      }
    }
    return best;
  }

  /// Scale that fits the layout on screen: page width, or a whole page in book mode.
  double get _fitScale => c.viewMode == ViewMode.book
      ? math
          .min(_viewport.width / (_maxW + 48), (_viewport.height - widget.topInset - widget.bottomInset) / (_maxH + 16))
          .clamp(0.05, 3.0)
      : math.min(_viewport.width / (_docWidth + 48), 3.0);

  /// Offset that shows page [i] (book mode: centred; otherwise at the top).
  Offset _offsetFor(int i) {
    if (c.viewMode == ViewMode.book) {
      final r = _pageRect(i);
      return Offset(_viewport.width / 2 - r.center.dx * _scale, widget.topInset + 8 - r.top * _scale);
    }
    return Offset((_viewport.width - _docWidth * _scale) / 2, widget.topInset - _tops[i] * _scale);
  }

  Offset _toDoc(Offset viewport) => (viewport - _offset) / _scale;

  /// How far out you can zoom: well past the page, so it floats on the desk.
  double get _minScale => _fitScale * 0.3;

  void _fit({int? toPage}) {
    if (_viewport.isEmpty) return;
    _scale = _fitScale;
    _offset = _offsetFor((toPage ?? 0).clamp(0, math.max(0, _tops.length - 1)));
    _fitted = true;
  }

  void _clamp() {
    final contentH = _docHeight * _scale;
    final contentW = _docWidth * _scale;
    final roomH = _viewport.height - widget.topInset - widget.bottomInset;
    // Zoomed out past the page, it can be moved around freely, as long as
    // its middle stays on screen.
    final loose = _scale < _fitScale * 0.995;
    final double minX, maxX, minY, maxY;
    if (contentW <= _viewport.width) {
      final centred = (_viewport.width - contentW) / 2;
      minX = loose ? -contentW / 2 : centred;
      maxX = loose ? _viewport.width - contentW / 2 : centred;
    } else {
      minX = _viewport.width - contentW - 24;
      maxX = 24;
    }
    if (loose && contentH <= roomH) {
      minY = widget.topInset - contentH / 2;
      maxY = _viewport.height - widget.bottomInset - contentH / 2;
    } else {
      final slack = loose ? roomH * 0.3 : 0.0;
      minY = math.min(widget.topInset, _viewport.height - contentH - widget.bottomInset) - slack;
      maxY = widget.topInset + slack;
    }
    _offset = Offset(_offset.dx.clamp(minX, maxX), _offset.dy.clamp(minY, maxY));
    final mid = _pageAt(_toDoc(Offset(_viewport.width / 2, _viewport.height / 3)));
    if (mid != _visiblePage) {
      _visiblePage = mid;
      widget.onVisiblePage?.call(mid);
    }
  }

  /// Pages close enough to the screen to be built.
  (int, int) _rangeNow() {
    _layoutIfStale();
    if (_viewport.isEmpty || _tops.isEmpty) return (-1, -1);
    final visible = Rect.fromPoints(_toDoc(Offset.zero), _toDoc(_viewport.bottomRight(Offset.zero)))
        .inflate(math.max(_viewport.width, _viewport.height) / _scale * 0.6);
    var first = -1, last = -1;
    for (var i = 0; i < _tops.length; i++) {
      if (!visible.overlaps(_pageRect(i))) continue;
      if (first < 0) first = i;
      last = i;
    }
    return (first, last);
  }

  /// Call after changing [_offset] or [_scale] outside build.
  void _moved() {
    _clamp();
    _reportView();
    if (_rangeNow() != _builtRange) {
      setState(() {});
    } else {
      _viewTick.value++;
    }
  }

  /// Tells the minimap what part of the page is on screen.
  void _reportView() {
    if (_tops.isEmpty || c.pageIndex >= _tops.length) return;
    final origin = _pageOrigin(c.pageIndex);
    final seen = Rect.fromPoints(_toDoc(Offset.zero) - origin, _toDoc(_viewport.bottomRight(Offset.zero)) - origin);
    if (c.viewRect.value != seen) c.viewRect.value = seen;
  }

  void _showZoom() {
    _zoomLabel.value = '${(_scale / _fitScale * 100).round()}%';
    _zoomLabelTimer?.cancel();
    _zoomLabelTimer = Timer(const Duration(milliseconds: 900), () => _zoomLabel.value = null);
  }

  /// Eases the view to [scale] and [offset].
  void _glideTo(double scale, Offset offset) {
    _flingX = _flingY = null;
    _glide = (_scale, _offset, scale, offset);
    _flingStart = null;
    _ticker
      ..stop()
      ..start();
  }

  /// After a pinch: zoomed past the limits springs back to them, around the
  /// same spot.
  void _settleZoom(Offset focal) {
    final target = _scale.clamp(_minScale, 8.0);
    if ((target - _scale).abs() < 0.001) return;
    final docPt = _toDoc(focal);
    final from = (_scale, _offset);
    _scale = target;
    _offset = focal - docPt * target;
    _clamp();
    final to = (_scale, _offset);
    _scale = from.$1;
    _offset = from.$2;
    _glideTo(to.$1, to.$2);
  }

  void _jumpTo(int i) {
    _ticker.stop();
    setState(() {
      _layout();
      _offset = c.viewMode == ViewMode.book ? _offsetFor(i) : Offset(_offset.dx, _offsetFor(i).dy);
      _clamp();
    });
  }

  @override
  void initState() {
    super.initState();
    PenHistory.instance.start();
    NativeInk.instance.init();
    c.inkRev.addListener(_inkChanged);
    c.onJumpToPage = _jumpTo;
    c.onFitWidth = () {
      final from = (_scale, _offset);
      _fit(toPage: _visiblePage);
      _clamp();
      final to = (_scale, _offset);
      _scale = from.$1;
      _offset = from.$2;
      _glideTo(to.$1, to.$2);
    };
  }

  /// Ink changed: redraw the pages (not the whole screen).
  void _inkChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    c.inkRev.removeListener(_inkChanged);
    if (c.onJumpToPage == _jumpTo) c.onJumpToPage = null;
    c.onFitWidth = null;
    _ticker.dispose();
    _zoomLabelTimer?.cancel();
    _viewTick.dispose();
    _zoomLabel.dispose();
    _hoverAt.dispose();
    super.dispose();
  }

  // ---- momentum --------------------------------------------------------------

  void _startFling(Velocity v) {
    final px = v.pixelsPerSecond;
    if (c.viewMode == ViewMode.book && (_scale - _fitScale).abs() < 0.02) {
      // Book mode: a swipe turns the page; otherwise settle on the nearest one.
      final here = _pageAt(_toDoc(_viewport.center(Offset.zero)));
      final to = (px.dx < -300
              ? here + 1
              : px.dx > 300
                  ? here - 1
                  : here)
          .clamp(0, _tops.length - 1);
      final target = _offsetFor(to);
      _glide = null;
      _flingX = SpringSimulation(
          SpringDescription.withDampingRatio(mass: 1, stiffness: 260, ratio: 1), _offset.dx, target.dx, px.dx);
      _flingY = SpringSimulation(
          SpringDescription.withDampingRatio(mass: 1, stiffness: 260, ratio: 1), _offset.dy, target.dy, 0);
      _flingStart = null;
      _ticker
        ..stop()
        ..start();
      return;
    }
    if (px.distance < 200) return;
    _glide = null;
    // The glide keeps to the scroll's direction too.
    final vx = _panAxis == Axis.vertical ? 0.0 : px.dx;
    final vy = _panAxis == Axis.horizontal ? 0.0 : px.dy;
    _flingX = FrictionSimulation(0.12, _offset.dx, vx);
    _flingY = FrictionSimulation(0.12, _offset.dy, vy);
    _flingStart = null;
    _ticker
      ..stop()
      ..start();
  }

  void _onFling(Duration elapsed) {
    _flingStart ??= elapsed;
    final t = (elapsed - _flingStart!).inMicroseconds / 1e6;
    if (_glide case (final s0, final o0, final s1, final o1)) {
      final k = Curves.easeOutCubic.transform((t * 1000 / _glideMs).clamp(0.0, 1.0));
      _scale = s0 + (s1 - s0) * k;
      _offset = Offset.lerp(o0, o1, k)!;
      _moved();
      if (k >= 1) {
        _glide = null;
        _ticker.stop();
      }
      return;
    }
    final fx = _flingX, fy = _flingY;
    if (fx == null || fy == null) return _ticker.stop();
    _offset = Offset(fx.x(t), fy.x(t));
    _moved();
    if (fx.isDone(t) && fy.isDone(t)) _ticker.stop();
  }

  // ---- input -----------------------------------------------------------------

  /// Hands a pen stroke that just started to fast ink (Android draws it
  /// straight to the screen) when it is plain solid ink.
  void _beginFastInk(PointerDownEvent e) {
    final s = c.liveStroke;
    c.liveIsNative = false;
    if (s == null || !c.fastInk || e.kind != PointerDeviceKind.stylus || c.tool != Tool.pen) return;
    if (c.strokeGuide != null || (s.tool != StrokeTool.pen && s.tool != StrokeTool.fountain)) return;
    if ((s.color >> 24) & 0xFF != 0xFF) return; // see-through ink would double up
    final px = _scale * MediaQuery.devicePixelRatioOf(context);
    c.liveIsNative = NativeInk.instance.begin(
      color: s.color,
      widthPx: s.width * px,
      fountain: s.tool == StrokeTool.fountain,
      pressure: c.pressureOn,
      feel: c.pressureFeel,
      smoothing: c.smoothing,
      unitPx: px,
    );
  }

  bool _isStylus(PointerEvent e) => e.kind == PointerDeviceKind.stylus || e.kind == PointerDeviceKind.invertedStylus;

  /// Palm rejection. By default only the pen draws and fingers pan and zoom.
  /// While the pen is near or on the glass (and for a moment after), new
  /// touches are ignored entirely, so a resting hand does nothing at all.
  bool _penSeen = false;
  DateTime _penActiveAt = DateTime(0);
  bool get _fingersDraw => !c.stylusOnly;
  int get _sincePenMs => DateTime.now().difference(_penActiveAt).inMilliseconds;

  /// Where the pen last was (hovering or writing), in viewport coordinates.
  Offset? _penAt;

  /// The writing hand rests within a hand's length of the pen tip; the other
  /// hand scrolling is usually further away.
  bool _nearPen(Offset p) => _penAt != null && (p - _penAt!).distance < 420;

  /// A touch is the hand holding the pen when it is palm-sized, or when it
  /// is wider than a fingertip and lands beside a pen that is over the glass
  /// right now (hovering or writing, so it keeps reporting). A fingertip is
  /// never held back, so switching from writing to scrolling has no pause.
  bool _handLike(PointerEvent e, Offset p) =>
      isPalmContact(e) || (_penSeen && _sincePenMs < 120 && _nearPen(p) && e.radiusMajor >= 26);

  /// Touches that were wider than a fingertip at some point.
  final Set<int> _wideTouches = {};

  /// Touches judged to be a hand: ignored until they lift.
  final Set<int> _ignored = {};

  /// A contact much bigger than a fingertip (about 15 mm across or more) is
  /// the side of a hand. Checked when it lands and again as it moves, since
  /// a palm often touches down small and then flattens.
  static bool isPalmContact(PointerEvent e) =>
      e.kind == PointerDeviceKind.touch && (e.radiusMajor > 48 || e.size > 0.35);

  /// Where the view was when the current finger gesture began, so that if it
  /// turns out to be a hand (the pen arrives, or the contact grows), the page
  /// goes back to where it was instead of staying moved.
  ({Offset offset, double scale, DateTime at})? _viewAtTouch;

  /// The touches so far were a hand, not fingers: forget them and undo any
  /// scrolling or zooming they caused.
  void _rejectTouchesAsPalm({bool restore = true}) {
    if (_touches.isEmpty) return;
    if (_toolPointer != null && _touches.containsKey(_toolPointer)) _cancelToolGesture();
    _ignored.addAll(_touches.keys);
    _touches.clear();
    _trackers.clear();
    _tapGestureAt = null;
    _fingerDownAt = null;
    _pinchFocal = null;
    final v = _viewAtTouch;
    _viewAtTouch = null;
    if (restore && v != null && DateTime.now().difference(v.at).inMilliseconds < 2500) {
      _ticker.stop();
      _glide = null;
      _scale = v.scale;
      _offset = v.offset;
      _moved();
    }
  }

  void _notePen(PointerEvent e) {
    if (!_isStylus(e)) return;
    _penActiveAt = DateTime.now();
    _penAt = e.localPosition;
    // The pen came near while a "finger" close to it had just started moving
    // the page: that was the writing hand resting on the glass.
    final v = _viewAtTouch;
    if (_touches.isNotEmpty &&
        _toolPointer == null &&
        v != null &&
        DateTime.now().difference(v.at).inMilliseconds < 1500 &&
        _touches.entries.any((t) => _wideTouches.contains(t.key) && _nearPen(t.value))) {
      _rejectTouchesAsPalm();
    }
    if (_penSeen) return;
    _penSeen = true;
    c.penDetected();
  }

  /// Holding the pen's side button (Lenovo Precision Pen, most active pens)
  /// erases while held, like flipping the pen over.
  static bool _barrelButton(PointerEvent e) =>
      (e.kind == PointerDeviceKind.stylus || e.kind == PointerDeviceKind.invertedStylus) &&
      e.buttons & (kPrimaryStylusButton | kSecondaryStylusButton) != 0;

  void _onHover(PointerHoverEvent e) {
    _notePen(e);
    // A pen hovering just above the screen shows where its tip will land.
    final show = c.hoverDot && _isStylus(e) && (c.tool == Tool.pen || c.tool == Tool.highlighter);
    _hoverAt.value = show ? e.localPosition : null;
  }

  /// Where a hovering pen will touch down, in viewport coordinates.
  final _hoverAt = ValueNotifier<Offset?>(null);

  /// Pressure from the device's own range, 0..1; 0.5 for fingers and mice.
  double _pressure(PointerEvent e) => _isStylus(e) ? _pressureOf(e, e.pressure) : 0.5;

  /// [raw] pressure scaled by [e]'s device range.
  double _pressureOf(PointerEvent e, double raw) {
    final lo = e.pressureMin, hi = e.pressureMax;
    final range = hi - lo;
    final p = (range > 0 ? (raw - lo) / range : raw).clamp(0.0, 1.0);
    // The pen panel's "Pressure feel": soft gives a full line with a light
    // hand, firm needs a heavier press for a thick line.
    return switch (c.pressureFeel) {
      0 => math.pow(p, 0.6).toDouble(),
      2 => math.pow(p, 1.6).toDouble(),
      _ => p,
    };
  }

  /// When the event happened, in the same milliseconds Android uses.
  static double _ms(PointerEvent e) => e.timeStamp.inMicroseconds / 1000.0;

  /// Points closer than about a third of a screen pixel add nothing.
  double get _minStep => 0.35 / _scale;

  /// Converts a viewport point to (page index, point on that page).
  (int, Offset) _hit(Offset viewport) {
    final d = _toDoc(viewport);
    final i = _pageAt(d);
    return (i, d - _pageOrigin(i));
  }

  Offset _onActivePage(Offset viewport) => _toDoc(viewport) - _pageOrigin(c.pageIndex);

  // Two-finger tap undoes, three-finger tap redoes.
  DateTime? _tapGestureAt;
  int _tapFingers = 0;
  bool _tapMoved = false;
  final Map<int, Offset> _touchStart = {};

  void _noteTouchDown(PointerDownEvent e) {
    if (_touches.isEmpty && _toolPointer == null) {
      _tapGestureAt = DateTime.now();
      _tapFingers = 0;
      _tapMoved = false;
    }
    _tapFingers++;
    _touchStart[e.pointer] = e.localPosition;
  }

  void _onDown(PointerDownEvent e) {
    _hoverAt.value = null;
    _ticker.stop();
    _glide = null;
    _notePen(e);
    final local = e.localPosition;
    final touch = e.kind == PointerDeviceKind.touch;
    if (touch && e.radiusMajor >= 26) _wideTouches.add(e.pointer);
    if (touch && (_handLike(e, local) || (_toolPointer != null && _penSeen))) {
      _ignored.add(e.pointer); // palm
      return;
    }
    if (_isStylus(e) && _touches.isNotEmpty) {
      // The hand landed first (moving the page, or drawing when fingers may
      // draw): the pen wins and the hand is ignored from here on.
      // Undo what the touches did only if they were by the pen (the hand
      // holding it), not the other hand scrolling.
      _rejectTouchesAsPalm(restore: _touches.values.any(_nearPen));
    }
    if (touch) _noteTouchDown(e);
    final canUseTool = _toolPointer == null &&
        (_isStylus(e) || e.kind == PointerDeviceKind.mouse || (touch && _fingersDraw && _touches.isEmpty));

    if (!canUseTool) {
      if (touch) {
        // A second finger while a finger was drawing means "pinch": cancel it.
        if (_toolPointer != null && _mode != _Mode.navigate && _fingersDraw) _cancelToolGesture();
        if (_touches.isEmpty) {
          _viewAtTouch = (offset: _offset, scale: _scale, at: DateTime.now());
          _panAxis = null;
          _panDecided = false;
          _panTravel = Offset.zero;
        }
        _fingerDownAt = _touches.isEmpty ? local : null;
        _touches[e.pointer] = local;
        _trackers[e.pointer] = VelocityTracker.withKind(e.kind)..addPosition(e.timeStamp, local);
      }
      return;
    }

    final (index, p) = _hit(local);
    // Writing on a different page than last time (after scrolling): the
    // page that shows the stroke in progress changes, so the pages must be
    // rebuilt now, or the ink only appears when the pen lifts.
    final pageChanged = index != c.pageIndex;
    if (pageChanged) c.activatePage(index);
    // Writing on the page never leaves a text field listening: the keyboard
    // only comes up for the text tool.
    if (c.tool != Tool.text) dropTextFocus();
    _toolPointer = e.pointer;
    _downAt = local;
    _docDownAt = p;
    _downTime = DateTime.now();

    final link = c.tool == Tool.text ? null : c.linkAt(p);
    final isEraser =
        e.kind == PointerDeviceKind.invertedStylus || (c.sideButtonErases && _barrelButton(e)) || c.tool == Tool.eraser;
    if (link != null && !isEraser && c.tool != Tool.lasso) {
      _mode = _Mode.tap;
    } else if (c.tapToPlay && !isEraser) {
      _mode = _Mode.tap;
    } else if (isEraser) {
      _mode = _Mode.erase;
      _eraserAt = p;
      c.eraseAt(p);
    } else {
      switch (c.tool) {
        case Tool.pen:
        case Tool.highlighter:
          _mode = _Mode.draw;
          c.beginStroke(p, _pressure(e), guide: _rulerGuide(local), timeMs: _ms(e));
          _beginFastInk(e);
        case Tool.lasso:
          final box = c.selectionBounds;
          final handle = c.resizeHandle;
          if (handle != null && (handle - p).distance < 34 / _scale.clamp(0.5, 2.0)) {
            _mode = _Mode.resize;
            c.beginResize();
          } else if (box != null && box.inflate(12).contains(p)) {
            _mode = _Mode.move;
          } else {
            _mode = _Mode.lasso;
            c.beginLasso(p);
          }
        case Tool.text:
          _mode = _Mode.text;
        case Tool.tape:
          _tapeHit = c.tapeAt(p);
          _mode = _tapeHit != null ? _Mode.tapeTap : _Mode.tape;
        case Tool.laser:
          _mode = _Mode.laser;
          c.laserTo(p);
        case Tool.eraser:
          break;
      }
    }
    if (e.kind == PointerDeviceKind.touch) _touches[e.pointer] = local;
    // Drawing shows on the overlay by itself: rebuilding the pages here would
    // only delay the first bit of ink.
    if (_mode != _Mode.draw || pageChanged) setState(() {});
  }

  /// When the ruler is out and the pen starts right along one of its long
  /// edges, the stroke follows that edge.
  (Offset, Offset)? _rulerGuide(Offset local) {
    final rc = _rulerCenter;
    if (!c.rulerOn || rc == null) return null;
    final u = Offset(math.cos(_rulerAngle), math.sin(_rulerAngle));
    final n = Offset(-u.dy, u.dx);
    final rel = local - rc;
    final along = rel.dx * u.dx + rel.dy * u.dy;
    final across = rel.dx * n.dx + rel.dy * n.dy;
    if (along.abs() > _rulerLength / 2 + 20) return null;
    final edge = across.sign * _rulerHeight / 2;
    if ((across.abs() - _rulerHeight / 2).abs() > 30) return null;
    final a = rc + n * edge - u * (_rulerLength / 2), b = rc + n * edge + u * (_rulerLength / 2);
    final origin = _pageOrigin(c.pageIndex);
    return (_toDoc(a) - origin, _toDoc(b) - origin);
  }

  void _cancelToolGesture() {
    if (_mode == _Mode.draw) c.cancelStroke();
    if (_mode == _Mode.resize) c.endResize();
    if (_mode == _Mode.tape) c.liveTape = null;
    if (_mode == _Mode.lasso) c.lassoPath = [];
    if (_mode == _Mode.erase) c.endErase();
    if (_mode == _Mode.move) c.endMove();
    _toolPointer = null;
    _mode = _Mode.navigate;
    _eraserAt = null;
    setState(() {});
  }

  void _onMove(PointerMoveEvent e) {
    _notePen(e);
    if (_ignored.contains(e.pointer)) return;
    if (e.kind == PointerDeviceKind.touch && e.radiusMajor >= 26) _wideTouches.add(e.pointer);
    if (_touches.containsKey(e.pointer) && e.pointer != _toolPointer && _handLike(e, e.localPosition)) {
      _rejectTouchesAsPalm(); // it flattened out: a hand, not a finger
      return;
    }
    final local = e.localPosition;
    final start = _touchStart[e.pointer];
    if (start != null && (local - start).distance > 14) _tapMoved = true;
    if (e.pointer == _toolPointer && _mode != _Mode.navigate) {
      final p = _onActivePage(local);
      switch (_mode) {
        case _Mode.draw:
          // The pen samples Flutter skipped since the last move, then this one.
          if (_isStylus(e)) {
            final dpr = View.maybeOf(context)?.devicePixelRatio ?? 1.0;
            for (final h in PenHistory.instance.takeFor(e.timeStamp, dpr)) {
              final at = _onActivePage(PointerEvent.transformPosition(e.transform, e.position + h.delta));
              c.extendStroke(at, _pressureOf(e, h.pressure), minStep: _minStep, timeMs: h.timeMs);
            }
          }
          c.extendStroke(p, _pressure(e), minStep: _minStep, timeMs: _ms(e));
        case _Mode.erase:
          // Erase along the whole swipe, not just where each event landed,
          // so a quick swipe can't skip over a stroke.
          final from = _eraserAt;
          final step = math.max(2.0, c.eraserRadius / 2);
          if (from != null && (p - from).distance > step) {
            final n = ((p - from).distance / step).ceil();
            for (var k = 1; k < n; k++) {
              c.eraseAt(Offset.lerp(from, p, k / n)!);
            }
          }
          _eraserAt = p;
          c.eraseAt(p);
          setState(() {});
        case _Mode.lasso:
          c.extendLasso(p);
        case _Mode.move:
          c.moveSelection(e.delta / _scale);
        case _Mode.resize:
          c.resizeTo(p);
        case _Mode.tape:
          c.dragTape(_docDownAt!, p);
        case _Mode.laser:
          c.laserTo(p);
        default:
          break;
      }
      if (e.kind == PointerDeviceKind.touch) _touches[e.pointer] = local;
      return;
    }
    if (!_touches.containsKey(e.pointer)) return;
    _trackers[e.pointer]?.addPosition(e.timeStamp, local);
    final before = Map<int, Offset>.from(_touches);
    _touches[e.pointer] = local;
    _navigate(before, _touches);
  }

  /// One-finger scrolling sticks to the direction it started in, so going
  /// down the page doesn't drift left and right. Decided after a short move.
  Axis? _panAxis;
  bool _panDecided = false;
  Offset _panTravel = Offset.zero;

  void _navigate(Map<int, Offset> before, Map<int, Offset> after) {
    if (after.length == 1) {
      var d = after.values.first - before.values.first;
      if (!_panDecided) {
        _panTravel += d;
        if (_panTravel.distance > 14) {
          _panDecided = true;
          final ax = _panTravel.dx.abs(), ay = _panTravel.dy.abs();
          _panAxis = ay > ax * 1.4 ? Axis.vertical : (ax > ay * 1.4 ? Axis.horizontal : null);
        }
      }
      if (_panAxis == Axis.vertical) d = Offset(0, d.dy);
      if (_panAxis == Axis.horizontal) d = Offset(d.dx, 0);
      _offset += d;
      _moved();
      return;
    }
    _panAxis = null; // pinching: free movement
    final ids = after.keys.take(2).toList();
    final a0 = before[ids[0]]!, b0 = before[ids[1]]!;
    final a1 = after[ids[0]]!, b1 = after[ids[1]]!;
    final c0 = (a0 + b0) / 2, c1 = (a1 + b1) / 2;
    final d0 = (a0 - b0).distance, d1 = (a1 - b1).distance;
    // Past the limits the pinch gets stiffer instead of stopping dead.
    final lo = _minScale, hi = 8.0;
    var newScale = d0 > 0 ? _scale * d1 / d0 : _scale;
    if (newScale < lo) newScale = lo - (lo - newScale) * 0.25;
    if (newScale > hi) newScale = hi + (newScale - hi) * 0.25;
    newScale = newScale.clamp(lo * 0.7, 10.0);
    final docPt = _toDoc(c0);
    _scale = newScale;
    _offset = c1 - docPt * _scale;
    _pinchFocal = c1;
    if ((d1 - d0).abs() > 0.01) _showZoom();
    _moved();
  }

  Offset? _pinchFocal;

  void _onUp(PointerEvent e) {
    _notePen(e);
    _wideTouches.remove(e.pointer);
    if (_ignored.remove(e.pointer)) {
      _touchStart.remove(e.pointer);
      return;
    }
    if (_touchStart.remove(e.pointer) != null && _tapGesture(e)) return;
    final wasNav = _touches.containsKey(e.pointer) && e.pointer != _toolPointer;
    if (wasNav &&
        _touches.length == 1 &&
        e is PointerUpEvent &&
        _fingerDownAt != null &&
        (e.localPosition - _fingerDownAt!).distance < 10) {
      _fingerTap(e.localPosition);
    }
    _fingerDownAt = null;
    _touches.remove(e.pointer);
    final tracker = _trackers.remove(e.pointer);
    if (wasNav && _touches.length == 1 && _pinchFocal != null) {
      // A pinch just ended: settle the zoom.
      _settleZoom(_pinchFocal!);
      _pinchFocal = null;
    }
    if (wasNav && _touches.isEmpty && tracker != null && e is PointerUpEvent && _glide == null) {
      _startFling(tracker.getVelocity());
    }
    if (e.pointer != _toolPointer) return;
    final cancelled = e is PointerCancelEvent;
    final still = _downAt != null && (e.localPosition - _downAt!).distance < 12;
    switch (_mode) {
      case _Mode.draw:
        cancelled ? c.cancelStroke() : c.endStroke();
      case _Mode.resize:
        c.endResize();
      case _Mode.tape:
        cancelled ? c.liveTape = null : c.endTape();
      case _Mode.tapeTap:
        final t = _tapeHit;
        if (t != null && !cancelled && still) {
          final held = DateTime.now().difference(_downTime ?? DateTime.now()).inMilliseconds;
          held > 650 ? c.deleteTape(t.id) : c.toggleTape(t.id);
        }
        _tapeHit = null;
      case _Mode.tap:
        if (!cancelled && still && _docDownAt != null) {
          final held = DateTime.now().difference(_downTime ?? DateTime.now()).inMilliseconds;
          final link = held > 650 ? c.linkAt(_docDownAt!) : null;
          link != null ? c.deleteLink(link.id) : _tapAt(_docDownAt!, e.localPosition); // hold a link to remove it
        }
      case _Mode.erase:
        c.endErase();
        _eraserAt = null;
      case _Mode.lasso:
        c.endLasso();
      case _Mode.move:
        c.endMove();
      case _Mode.text:
        final moved = _downAt == null ? 0.0 : (e.localPosition - _downAt!).distance;
        if (!cancelled && moved < 12) {
          final p = _onActivePage(e.localPosition);
          if (c.editingTextId != null) {
            if (c.textAt(p)?.id == c.editingTextId) break; // tap inside the open box
            c.finishTextEdit();
          } else {
            c.tapText(p);
          }
        }
      default:
        break;
    }
    _toolPointer = null;
    _mode = _touches.isEmpty ? _Mode.none : _Mode.navigate;
    setState(() {});
  }

  /// Two fingers tapped together: undo. Three: redo. Returns true when the
  /// last finger of such a tap lifted.
  bool _tapGesture(PointerEvent e) {
    final at = _tapGestureAt;
    final others =
        _touches.keys.where((k) => k != e.pointer).length + (_toolPointer != null && _toolPointer != e.pointer ? 1 : 0);
    if (at == null || others > 0 || e is! PointerUpEvent) {
      if (others == 0) _tapGestureAt = null;
      return false;
    }
    _tapGestureAt = null;
    final quick = DateTime.now().difference(at).inMilliseconds < 300;
    final penAway = DateTime.now().difference(_penActiveAt).inMilliseconds > 1500;
    if (!c.tapGestures || !quick || !penAway || _tapMoved || _tapFingers < 2 || _tapFingers > 3) return false;
    _touches.remove(e.pointer);
    _trackers.remove(e.pointer);
    if (_toolPointer == e.pointer) _cancelToolGesture();
    _fingerDownAt = null;
    _tapFingers == 2 ? c.undo() : c.redo();
    widget.onTapGesture?.call(_tapFingers == 2 ? 'Undo' : 'Redo');
    _mode = _Mode.none;
    setState(() {});
    return true;
  }

  /// A tap that isn't drawing, at [p] on the active page: links and audio.
  void _tapAt(Offset p, Offset local) {
    final link = c.linkAt(p);
    if (link != null) {
      widget.onOpenLink?.call(link);
      return;
    }
    if (c.notebook.recordings.isEmpty || c.recordingId != null) return;
    final m = _textMomentAt(p) ?? c.inkMomentAt(p);
    if (m != null) widget.onAudioTap?.call(m, local);
  }

  /// The typed word at [p] on the active page, if it was typed while recording.
  AudioMoment? _textMomentAt(Offset p) {
    for (final t in c.page.texts.reversed) {
      if (t.audio.isEmpty) continue;
      // Laid out just as [_TextView] shows it.
      final tp = TextPainter(
        text: TextSpan(text: t.text, style: DefaultTextStyle.of(context).style.merge(_style(t))),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: math.max(0, t.width - 8));
      try {
        final box = Rect.fromLTWH(t.x, t.y, t.width, tp.height + 8);
        var q = p;
        if (t.rotation != 0) {
          final a = -t.rotation * math.pi / 180, d = p - box.center;
          q = box.center + Offset(d.dx * math.cos(a) - d.dy * math.sin(a), d.dx * math.sin(a) + d.dy * math.cos(a));
        }
        if (!box.contains(q)) continue;
        final origin = box.topLeft + const Offset(4, 4);
        final at = tp.getPositionForOffset(q - origin);
        final offset = at.affinity == TextAffinity.upstream ? at.offset - 1 : at.offset;
        // The far half of a letter gives the position after it.
        Rect boxOf(AudioSpan a) {
          final boxes = tp.getBoxesForSelection(TextSelection(baseOffset: a.start, extentOffset: a.end));
          if (t.rotation != 0 || boxes.isEmpty) return box;
          return boxes.map((b) => b.toRect()).reduce((a, b) => a.expandToInclude(b)).shift(origin);
        }

        for (final o in [offset, offset - 1]) {
          final m = c.textMomentAt(t, o, boxOf);
          if (m != null) return m;
        }
      } finally {
        tp.dispose();
      }
    }
    return null;
  }

  /// A one-finger tap when fingers only scroll: reveal tape, open a link.
  void _fingerTap(Offset local) {
    // A hand brushing the glass while writing must not flip tape or boxes.
    if (_penSeen && DateTime.now().difference(_penActiveAt).inMilliseconds < 1500) return;
    final (index, p) = _hit(local);
    if (index != c.pageIndex) c.activatePage(index);
    final tape = c.tapeAt(p);
    if (tape != null) {
      c.toggleTape(tape.id);
      return;
    }
    if (c.toggleCheckboxAt(p)) return;
    _tapAt(p, local);
  }

  void _onSignal(PointerSignalEvent e) {
    final ctrl = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
    if (e is PointerScrollEvent && ctrl) {
      _zoomAround(e.localPosition, math.pow(0.998, e.scrollDelta.dy).toDouble());
    } else if (e is PointerScrollEvent) {
      _offset -= e.scrollDelta;
      _moved();
    } else if (e is PointerScaleEvent) {
      _zoomAround(e.localPosition, e.scale);
    }
  }

  void _zoomAround(Offset focal, double factor) {
    final docPt = _toDoc(focal);
    _scale = (_scale * factor).clamp(_minScale, 8.0);
    _offset = focal - docPt * _scale;
    _showZoom();
    _moved();
  }

  // ---- build -------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final resized = _viewport != box.biggest;
      final widthChanged = _fitted && _viewport.width != box.biggest.width;
      _viewport = box.biggest;
      _layout();
      if (!_fitted) _fit();
      if (_laidOutAs != null && _laidOutAs != c.viewMode) {
        _fit(toPage: c.pageIndex);
      } else if (widthChanged && c.viewMode != ViewMode.scroll) {
        _fit(toPage: c.pageIndex);
      } else if (widthChanged) {
        // Sidebar opened/closed or split screen resized: keep the page fitted,
        // staying at the same place in the document.
        final anchor = _toDoc(Offset(0, widget.topInset)).dy;
        _scale = math.min(_viewport.width / (_docWidth + 48), 3.0);
        _offset = Offset((_viewport.width - _docWidth * _scale) / 2, widget.topInset - anchor * _scale);
      }
      if (resized) _clamp();

      _laidOutAs = c.viewMode;
      if (c.pendingCenter case final p?) {
        c.pendingCenter = null;
        _ticker.stop();
        _offset = _viewport.center(Offset.zero) - (_pageOrigin(c.pageIndex) + p) * _scale;
        _clamp();
      }
      // Tell the minimap what part of the page is on screen.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _reportView();
      });

      // Only build pages near the screen so long PDFs stay smooth. Each page
      // is its own layer, so moving the view never repaints the pages.
      final pages = c.notebook.pages;
      final children = <Widget>[];
      final (first, last) = _builtRange = _rangeNow();
      for (var i = math.max(0, first); i <= last; i++) {
        final o = _pageOrigin(i);
        children.add(Positioned(
          left: o.dx,
          top: o.dy,
          child: RepaintBoundary(
            child: _PageView(
              key: ValueKey(pages[i].id),
              page: pages[i],
              c: c,
              active: i == c.pageIndex,
              assetsDir: widget.assetsDir,
              eraserAt: i == c.pageIndex ? _eraserAt : null,
            ),
          ),
        ));
      }

      if (c.rulerOn) _rulerCenter ??= Offset(_viewport.width / 2, _viewport.height * 0.45);

      return ClipRect(
        child: Stack(children: [
          Positioned.fill(
              child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _onDown,
            onPointerHover: _onHover,
            onPointerMove: _onMove,
            onPointerPanZoomStart: (_) => _hoverAt.value = null,
            onPointerUp: _onUp,
            onPointerCancel: _onUp,
            onPointerSignal: _onSignal,
            child: ColoredBox(
              color: context.pal.desk,
              child: Stack(children: [
                Positioned(
                  left: 0,
                  top: 0,
                  child: ValueListenableBuilder<int>(
                    valueListenable: _viewTick,
                    builder: (context, _, child) => Transform(
                      transform: Matrix4.identity()
                        ..translateByDouble(_offset.dx, _offset.dy, 0, 1)
                        ..scaleByDouble(_scale, _scale, 1, 1),
                      child: child,
                    ),
                    child: SizedBox(
                      width: _docWidth,
                      height: _docHeight,
                      child: Stack(clipBehavior: Clip.none, children: children),
                    ),
                  ),
                ),
              ]),
            ),
          )),
          if (c.rulerOn && _rulerCenter != null) _buildRuler(),
          ValueListenableBuilder<Offset?>(
            valueListenable: _hoverAt,
            builder: (context, at, _) {
              if (at == null) return const SizedBox.shrink();
              final hl = c.tool == Tool.highlighter;
              final d = ((hl ? c.highlighterWidth : c.penWidth) * _scale).clamp(5.0, 60.0);
              final ink = Color(hl ? c.highlighterColor : c.penColor);
              return Positioned(
                left: at.dx - d / 2,
                top: at.dy - d / 2,
                child: IgnorePointer(
                  child: Container(
                    key: const ValueKey('pen-hover'),
                    width: d,
                    height: d,
                    decoration: BoxDecoration(
                      shape: hl ? BoxShape.rectangle : BoxShape.circle,
                      color: ink.withValues(alpha: hl ? 0.35 : 0.45),
                      border: Border.all(color: Colors.white.withValues(alpha: 0.9), width: 1),
                    ),
                  ),
                ),
              );
            },
          ),
          Positioned(
            top: widget.topInset + 8,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: Center(
                child: ValueListenableBuilder<String?>(
                  valueListenable: _zoomLabel,
                  builder: (context, label, _) => AnimatedOpacity(
                    opacity: label == null ? 0 : 1,
                    duration: const Duration(milliseconds: 160),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.66), borderRadius: BorderRadius.circular(16)),
                      child: Text(label ?? '',
                          style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontFeatures: [FontFeature.tabularFigures()])),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ]),
      );
    });
  }

  double _rulerStartAngle = 0;

  Widget _buildRuler() {
    final rc = _rulerCenter!;
    final len = _rulerLength;
    return Positioned(
      left: rc.dx - len / 2,
      top: rc.dy - _rulerHeight / 2,
      width: len,
      height: _rulerHeight,
      child: Transform.rotate(
        angle: _rulerAngle,
        child: GestureDetector(
          onScaleStart: (_) => _rulerStartAngle = _rulerAngle,
          onScaleUpdate: (d) => setState(() {
            _rulerCenter = _rulerCenter! + d.focalPointDelta;
            if (d.pointerCount > 1) _rulerAngle = _rulerStartAngle + d.rotation;
          }),
          onDoubleTap: () => setState(() => _rulerAngle = 0),
          child: CustomPaint(painter: _RulerPainter(_rulerAngle)),
        ),
      ),
    );
  }
}

class _RulerPainter extends CustomPainter {
  _RulerPainter(this.angle);
  final double angle;

  @override
  void paint(Canvas canvas, Size size) {
    final r = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(10));
    canvas.drawRRect(r.shift(const Offset(0, 4)), Paint()..color = const Color(0x22000000));
    canvas.drawRRect(r, Paint()..color = const Color(0xE6F7F8FC));
    canvas.drawRRect(
        r,
        Paint()
          ..color = const Color(0xFFB8BED0)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2);
    final tick = Paint()
      ..color = const Color(0xFF5B6275)
      ..strokeWidth = 1.2;
    var n = 0;
    for (double x = 12; x < size.width - 8; x += 10, n++) {
      final h = n % 10 == 0 ? 22.0 : (n % 5 == 0 ? 15.0 : 9.0);
      canvas.drawLine(Offset(x, 0), Offset(x, h), tick);
      canvas.drawLine(Offset(x, size.height), Offset(x, size.height - h), tick);
      if (n % 10 == 0 && n > 0) {
        final tp = TextPainter(
          text: TextSpan(
              text: '${n ~/ 10}', style: const TextStyle(fontSize: 12, color: Color(0xFF5B6275), fontFamily: 'Roboto')),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(x - tp.width / 2, 24));
      }
    }
    var deg = (angle * 180 / math.pi) % 180;
    if (deg > 90) deg -= 180;
    final label = TextPainter(
      text: TextSpan(
          text: '${deg.round().abs()}°',
          style: const TextStyle(
              fontSize: 15, fontWeight: FontWeight.w700, color: Color(0xFF4C5FD5), fontFamily: 'Roboto')),
      textDirection: TextDirection.ltr,
    )..layout();
    label.paint(canvas, Offset(size.width / 2 - label.width / 2, size.height / 2 - label.height / 2 + 6));
  }

  @override
  bool shouldRepaint(_RulerPainter old) => old.angle != angle;
}

class _PageView extends StatelessWidget {
  const _PageView({
    super.key,
    required this.page,
    required this.c,
    required this.active,
    required this.assetsDir,
    this.eraserAt,
    this.hideTapes = false,
    this.showZoomBox = true,
    this.shadow = true,
    this.shownWidth,
  });
  final NotePage page;
  final NotebookController c;
  final bool active;
  final String assetsDir;
  final Offset? eraserAt;
  final bool hideTapes, showZoomBox, shadow;

  /// How wide the page is on screen when it is a small preview, so its
  /// pictures are decoded small too. Null for the page being worked on.
  final double? shownWidth;

  @override
  Widget build(BuildContext context) {
    final hasImages = page.images.isNotEmpty;
    return Container(
      width: page.width,
      height: page.height,
      decoration: BoxDecoration(
        color: Color(page.paperColor),
        borderRadius: BorderRadius.circular(3),
        boxShadow: shadow
            ? const [
                BoxShadow(color: Color(0x14000000), blurRadius: 24, offset: Offset(0, 8)),
                BoxShadow(color: Color(0x1A000000), blurRadius: 3, offset: Offset(0, 1)),
              ]
            : null,
      ),
      child: Stack(children: [
        Positioned.fill(
          child: RepaintBoundary(
            child: CustomPaint(painter: PaperPainter(page.paper, color: page.paperColor, background: !hasImages)),
          ),
        ),
        for (final img in page.images)
          Positioned(
            left: img.x,
            top: img.y,
            width: img.width,
            height: img.height,
            child: _CroppedImage(
                item: img,
                file: File('$assetsDir/${img.file}'),
                scale: shownWidth == null ? null : shownWidth! / page.width),
          ),
        for (final st in page.stickers)
          Positioned(
              left: st.x, top: st.y, child: StickerView(sticker: st, selected: active && c.selection.contains(st.id))),
        for (final t in page.texts)
          Positioned(
            left: t.x,
            top: t.y,
            width: t.width,
            child: active && t.id == c.editingTextId
                ? _TextEditor(key: ValueKey(t.id), block: t, c: c)
                : _TextView(block: t, selected: active && c.selection.contains(t.id), paper: page.paperColor),
          ),
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: InkPainter(
                  strokes: page.strokes,
                  selection: active ? c.selection : const {},
                  version: inkFingerprint(page.strokes),
                  replayId: c.replayId,
                  replayMs: c.replayMs,
                )..paper = page.paperColor,
              ),
            ),
          ),
        ),
        if (c.playingWord case (final id, final word) when id == page.id)
          Positioned.fromRect(
            key: const ValueKey('playing-word'),
            rect: word.inflate(8),
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: const Color(0x334C5FD5),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xCC4C5FD5), width: 2),
                ),
              ),
            ),
          ),
        if (c.answerFor(page) case final key?)
          Positioned.fill(
            child: IgnorePointer(
              child: Opacity(
                opacity: c.answersOpacity,
                child: Image(
                    image: assetImage(File('$assetsDir/$key')),
                    fit: BoxFit.fill,
                    gaplessPlayback: true,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink()),
              ),
            ),
          ),
        if (page.checked.isNotEmpty)
          Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: CheckPainter(page)))),
        if (page.tapes.isNotEmpty && !hideTapes)
          Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: TapePainter(page.tapes, c.revealedTapes)))),
        if (page.links.isNotEmpty)
          Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: LinkPainter(page.links)))),
        if (active)
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: OverlayPainter(
                    repaint: c.liveTick,
                    // Read when painting, so a tick alone shows them.
                    // Fast ink draws a pen stroke itself while it's written.
                    liveOf: () => c.liveIsNative ? null : c.liveStroke,
                    predicted: c.predicted,
                    lasso: c.lassoPath,
                    selectionBox: c.lassoPath.isEmpty ? c.selectionBounds : null,
                    eraserAt: eraserAt,
                    eraserRadius: c.eraserRadius,
                    liveTapeOf: () => c.liveTape,
                    laser: c.laser,
                    zoomBox: showZoomBox ? c.zoomBox : null,
                    highlight: c.highlight,
                  ),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

/// Shows the [cropTop, cropBottom] slice of an image file.
class _CroppedImage extends StatelessWidget {
  const _CroppedImage({required this.item, required this.file, this.scale});
  final ImageItem item;
  final File file;

  /// Set for small previews: how much smaller than the page they are shown.
  final double? scale;

  @override
  Widget build(BuildContext context) {
    final span = (item.cropBottom - item.cropTop).clamp(0.01, 1.0);
    final fullH = item.height / span;
    // Decode at about the size it is shown on this screen (a 2560 px Lenovo
    // panel needs more than a phone), in steps so zooming reuses the cache.
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final want = (item.width * (scale ?? 1) * dpr * 1.1 / 256).ceil() * 256;
    final image = Image(
      image: ResizeImage(assetImage(file), width: want.clamp(scale == null ? 512 : 256, 2048)),
      width: item.width,
      height: fullH,
      fit: BoxFit.fill,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      errorBuilder: (_, __, ___) => const ColoredBox(color: Color(0xFFF3F3F3)),
    );
    if (item.cropTop == 0 && item.cropBottom == 1) return image;
    return ClipRect(
      child: OverflowBox(
        alignment: Alignment.topLeft,
        minHeight: fullH,
        maxHeight: fullH,
        child: Transform.translate(offset: Offset(0, -item.cropTop * fullH), child: image),
      ),
    );
  }
}

TextStyle _style(TextBlock t) {
  final s = TextStyle(
      fontSize: t.fontSize,
      color: Color(t.color),
      height: 1.35,
      fontWeight: t.bold ? FontWeight.w700 : FontWeight.w400);
  return t.hand ? handwriting.style(s) : s;
}

class _TextView extends StatelessWidget {
  const _TextView({required this.block, required this.selected, this.paper = 0xFFFFFFFF});
  final TextBlock block;
  final bool selected;
  final int paper;

  @override
  Widget build(BuildContext context) {
    final box = Container(
      padding: const EdgeInsets.all(4),
      decoration:
          selected ? BoxDecoration(color: const Color(0x142979FF), borderRadius: BorderRadius.circular(4)) : null,
      child: Text(block.text, style: _style(block).copyWith(color: Color(inkOn(paper, block.color)))),
    );
    if (block.rotation == 0) return box;
    return Transform.rotate(angle: block.rotation * math.pi / 180, child: box);
  }
}

class _TextEditor extends StatefulWidget {
  const _TextEditor({super.key, required this.block, required this.c});
  final TextBlock block;
  final NotebookController c;

  @override
  State<_TextEditor> createState() => _TextEditorState();
}

class _TextEditorState extends State<_TextEditor> {
  late final TextEditingController _ctl = TextEditingController(text: widget.block.text);

  @override
  void initState() {
    super.initState();
    widget.c.startTextEdit(widget.block);
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Format buttons can change the text (bullet points); keep the field in step.
    if (_ctl.text != widget.block.text) {
      _ctl.value = TextEditingValue(
          text: widget.block.text, selection: TextSelection.collapsed(offset: widget.block.text.length));
    }
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: const Color(0xFF2979FF), width: 1.5),
        borderRadius: BorderRadius.circular(4),
        color: Colors.white.withValues(alpha: 0.85),
      ),
      padding: const EdgeInsets.all(3),
      child: TextField(
        controller: _ctl,
        autofocus: true,
        maxLines: null,
        stylusHandwritingEnabled: false,
        style: _style(widget.block),
        decoration: const InputDecoration.collapsed(hintText: 'Type here'),
        onChanged: (v) {
          // Keep a bulleted list going when Enter is pressed.
          final before = widget.block.text;
          if (widget.block.bullets && v.length == before.length + 1 && v.endsWith('\n')) {
            v = '$v${TextBlock.bullet}';
            _ctl.value = TextEditingValue(text: v, selection: TextSelection.collapsed(offset: v.length));
          }
          widget.c.updateText(widget.block.id, v);
        },
      ),
    );
  }
}

/// A sticker: an emoji, or a bold coloured label like "Exam!".
class StickerView extends StatelessWidget {
  const StickerView({super.key, required this.sticker, this.selected = false});
  final Sticker sticker;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final s = sticker;
    final b = s.bounds;
    final Widget child = s.kind == 'label'
        ? Container(
            width: b.width,
            height: b.height,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Color(s.color),
              borderRadius: BorderRadius.circular(b.height / 2),
              boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 6, offset: Offset(0, 3))],
            ),
            child: Text(s.value,
                maxLines: 1,
                style: TextStyle(fontSize: s.size * 0.62, fontWeight: FontWeight.w800, color: Colors.white, height: 1)),
          )
        : SizedBox(
            width: b.width,
            height: b.height,
            child: FittedBox(child: Text(s.value, style: const TextStyle(fontSize: 100, height: 1.1))),
          );
    if (!selected) return child;
    return DecoratedBox(
      decoration: BoxDecoration(color: const Color(0x142979FF), borderRadius: BorderRadius.circular(8)),
      child: child,
    );
  }
}

/// A page drawn read-only at a fixed width (sidebar thumbnails, flashcards).
class PagePreview extends StatelessWidget {
  const PagePreview(
      {super.key,
      required this.page,
      required this.c,
      required this.assetsDir,
      required this.width,
      this.hideTapes = false});
  final NotePage page;
  final NotebookController c;
  final String assetsDir;
  final double width;
  final bool hideTapes;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: SizedBox(
        width: width,
        height: width * page.height / page.width,
        child: FittedBox(
          child: _PageView(
              page: page,
              c: c,
              active: false,
              assetsDir: assetsDir,
              hideTapes: hideTapes,
              shadow: false,
              shownWidth: width),
        ),
      ),
    );
  }
}

/// Part of a page ([rect], in page coordinates) scaled to [width].
class PageRegion extends StatelessWidget {
  const PageRegion(
      {super.key,
      required this.page,
      required this.c,
      required this.assetsDir,
      required this.rect,
      required this.width,
      this.hideTapes = false});
  final NotePage page;
  final NotebookController c;
  final String assetsDir;
  final Rect rect;
  final double width;
  final bool hideTapes;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: SizedBox(
        width: width,
        height: width * rect.height / rect.width,
        child: FittedBox(
          child: ClipRect(
            child: SizedBox(
              width: rect.width,
              height: rect.height,
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minWidth: page.width,
                maxWidth: page.width,
                minHeight: page.height,
                maxHeight: page.height,
                child: Transform.translate(
                  offset: -rect.topLeft,
                  child: _PageView(
                      page: page, c: c, active: false, assetsDir: assetsDir, hideTapes: hideTapes, shadow: false),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The zoom writing window: a magnified strip of the page to write small
/// text comfortably. Writing here lands inside the box on the page; when you
/// reach the end of the box it moves on, like a typewriter.
class ZoomWindow extends StatefulWidget {
  const ZoomWindow({super.key, required this.c, required this.assetsDir});
  final NotebookController c;
  final String assetsDir;

  @override
  State<ZoomWindow> createState() => _ZoomWindowState();
}

class _ZoomWindowState extends State<ZoomWindow> {
  NotebookController get c => widget.c;
  int? _pointer;
  double _k = 1;

  Offset _toPage(Offset local) => c.zoomBox!.topLeft + local / _k;

  @override
  Widget build(BuildContext context) {
    final box = c.zoomBox;
    if (box == null) return const SizedBox.shrink();
    return LayoutBuilder(builder: (context, cons) {
      final w = cons.maxWidth;
      _k = w / box.width;
      final h = box.height * _k;
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) {
          if (_pointer != null) return;
          if (c.stylusOnly && e.kind == PointerDeviceKind.touch) return;
          if (_DocumentCanvasState.isPalmContact(e)) return;
          _pointer = e.pointer;
          if (c.tool != Tool.pen && c.tool != Tool.highlighter) c.setTool(Tool.pen);
          c.beginStroke(_toPage(e.localPosition), e.pressure);
        },
        onPointerMove: (e) {
          if (e.pointer == _pointer) c.extendStroke(_toPage(e.localPosition), e.pressure);
        },
        onPointerUp: (e) {
          if (e.pointer != _pointer) return;
          _pointer = null;
          c.endStroke();
          if (e.localPosition.dx > w * 0.82) c.advanceZoomBox();
        },
        onPointerCancel: (e) {
          if (e.pointer == _pointer) c.cancelStroke();
          _pointer = null;
        },
        child: ClipRect(
          child: SizedBox(
            width: w,
            height: h,
            child: Stack(children: [
              Positioned.fill(
                child: FittedBox(
                  fit: BoxFit.fill,
                  child: ClipRect(
                    child: SizedBox(
                      width: box.width,
                      height: box.height,
                      child: OverflowBox(
                        alignment: Alignment.topLeft,
                        minWidth: c.page.width,
                        maxWidth: c.page.width,
                        minHeight: c.page.height,
                        maxHeight: c.page.height,
                        child: Transform.translate(
                          offset: -box.topLeft,
                          child: _PageView(
                              page: c.page,
                              c: c,
                              active: true,
                              assetsDir: widget.assetsDir,
                              showZoomBox: false,
                              shadow: false),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              // Margin guide: writing past it moves the box on.
              Positioned(
                left: w * 0.82,
                top: 0,
                bottom: 0,
                child: Container(width: 2, color: const Color(0x334C5FD5)),
              ),
            ]),
          ),
        ),
      );
    });
  }
}
