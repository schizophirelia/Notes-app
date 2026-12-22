import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/local_store.dart';
import '../models/models.dart';
import '../sync/drive_sync.dart' show DriveSync;
import '../theme.dart';
import '../widgets/app_icons.dart';
import 'desk_controller.dart';
import 'desk_layout.dart';
import 'desk_painter.dart';

/// All notebooks and worksheets on one big desk: pinch to zoom, drag to move
/// around, hold a notebook (or drag it with the pen) to put it somewhere
/// else, tap to open. Folders show as coloured mats; the library itself is
/// not changed by anything here.
class DeskScreen extends StatefulWidget {
  const DeskScreen({super.key, required this.store, required this.onOpen, required this.examBadge});
  final LocalStore store;

  /// Opens a notebook (asking for its PIN first) and returns once it is closed.
  final Future<void> Function(NotebookMeta) onOpen;
  final String? Function(DateTime?) examBadge;

  @override
  State<DeskScreen> createState() => DeskScreenState();
}

class DeskScreenState extends State<DeskScreen> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final DeskController c = DeskController(widget.store, this);
  final _search = TextEditingController();
  bool _showHint = false;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    DriveSync.received.addListener(_load);
    _load();
    widget.store.loadPrefs().then((p) {
      if (mounted && p['deskHintSeen'] != true) setState(() => _showHint = true);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    c.sprites.setPalette(context.pal);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) unawaited(c.save());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    DriveSync.received.removeListener(_load);
    unawaited(c.save());
    _search.dispose();
    c.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final first = !c.loaded;
    final n = c.books.length;
    await c.load(examBadge: widget.examBadge);
    if (mounted && (first || n != c.books.length)) setState(() {});
  }

  Future<void> _open(DeskItem item) async {
    final book = c.books[item.id];
    if (book == null || _opening) return;
    _opening = true;
    try {
      await widget.onOpen(book.meta);
    } finally {
      _opening = false;
    }
    if (mounted) await _load();
  }

  Future<void> _tidy() async {
    final before = await c.tidy();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: const Text('Desk tidied up, folder by folder'),
        action: SnackBarAction(
            label: 'Undo',
            onPressed: () {
              if (mounted) c.undoTidy(before);
            }),
      ));
  }

  void _hintDone() {
    if (!_showHint) return;
    setState(() => _showHint = false);
    unawaited(widget.store.updatePrefs((p) => p['deskHintSeen'] = true));
  }

  // ---- gestures ------------------------------------------------------------------

  PointerDeviceKind _kind = PointerDeviceKind.touch;
  Offset _downAt = Offset.zero;
  double _lastScale = 1;

  void _scaleStart(ScaleStartDetails d) {
    _lastScale = 1;
    c.touchDown();
    // A pen or a mouse picks notebooks up right away; fingers move the desk.
    if (d.pointerCount == 1 && _kind != PointerDeviceKind.touch && _kind != PointerDeviceKind.trackpad) {
      if (c.grab(_downAt, mats: false)) c.dragTo(d.localFocalPoint);
    }
  }

  void _scaleUpdate(ScaleUpdateDetails d) {
    if (c.grabbed != null) return c.dragTo(d.localFocalPoint);
    c.zoomPan(d.localFocalPoint, d.focalPointDelta, d.scale / _lastScale);
    _lastScale = d.scale;
  }

  void _scaleEnd(ScaleEndDetails d) {
    if (c.grabbed != null) {
      c.touchUp();
      unawaited(c.drop());
      _hintDone();
      return;
    }
    // Only a flick glides on; lifting the fingers after a pinch doesn't.
    if (d.pointerCount == 0 && (_lastScale - 1).abs() < 0.02) c.fling(d.velocity.pixelsPerSecond);
    c.touchUp();
  }

  bool _holding = false;

  void _holdStart(LongPressStartDetails d) {
    _holding = true;
    c.touchDown();
    if (c.grab(d.localPosition)) HapticFeedback.mediumImpact();
  }

  void _holdEnd() {
    if (!_holding) return; // it became a drag or a tap instead
    _holding = false;
    c.touchUp();
    if (c.grabbed == null) return;
    unawaited(c.drop());
    _hintDone();
  }

  void _wheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (_) {
      c.touchDown();
      c.zoomPan(e.localPosition, Offset.zero, e.scrollDelta.dy > 0 ? 1 / 1.15 : 1.15);
      c.touchUp();
    });
  }

  Map<Type, GestureRecognizerFactory> get _gestures => {
        TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
            TapGestureRecognizer.new,
            (r) => r.onTapUp = (d) {
                  FocusManager.instance.primaryFocus?.unfocus();
                  if (c.itemAt(d.localPosition) case final item?) _open(item);
                }),
        LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
            () => LongPressGestureRecognizer(duration: const Duration(milliseconds: 300)),
            (r) => r
              ..onLongPressStart = _holdStart
              ..onLongPressMoveUpdate = ((d) => c.dragTo(d.localPosition))
              ..onLongPressEnd = ((_) => _holdEnd())
              ..onLongPressCancel = _holdEnd),
        ScaleGestureRecognizer: GestureRecognizerFactoryWithHandlers<ScaleGestureRecognizer>(
            ScaleGestureRecognizer.new,
            (r) => r
              ..onStart = _scaleStart
              ..onUpdate = _scaleUpdate
              ..onEnd = _scaleEnd),
      };

  // ---- build ---------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Scaffold(
      backgroundColor: pal.desk,
      resizeToAvoidBottomInset: false,
      body: Stack(children: [
        Positioned.fill(
          child: Listener(
            onPointerDown: (e) {
              _kind = e.kind;
              _downAt = e.localPosition;
              // Touching a gliding desk stops it.
              if (c.moving) {
                c
                  ..touchDown()
                  ..touchUp();
              }
            },
            onPointerSignal: _wheel,
            child: RawGestureDetector(
              behavior: HitTestBehavior.opaque,
              gestures: _gestures,
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: DeskPainter(c, pal: pal, pixelRatio: MediaQuery.devicePixelRatioOf(context)),
                  size: Size.infinite,
                  isComplex: true,
                  willChange: true,
                ),
              ),
            ),
          ),
        ),
        if (!c.loaded) const Center(child: CircularProgressIndicator()),
        if (c.loaded && c.books.isEmpty) _empty(pal),
        SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: Padding(padding: const EdgeInsets.fromLTRB(12, 10, 12, 0), child: _bar(pal)),
          ),
        ),
        if (_showHint && c.books.isNotEmpty)
          SafeArea(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(padding: const EdgeInsets.all(18), child: _hint(pal)),
            ),
          ),
      ]),
    );
  }

  Widget _card(Palette pal, Widget child) => DecoratedBox(
        decoration: BoxDecoration(
          color: pal.panel,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: pal.border),
          boxShadow: pal.shadowFor(4),
        ),
        child: Material(type: MaterialType.transparency, child: child),
      );

  Widget _bar(Palette pal) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: _card(
          pal,
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Row(children: [
              IconButton(
                  tooltip: 'Back to the library',
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: Icon(AppIcons.back)),
              const SizedBox(width: 4),
              Text('Desk', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
              const SizedBox(width: 14),
              Expanded(
                child: TextField(
                  controller: _search,
                  onChanged: (v) {
                    c.search(v);
                    setState(() {});
                  },
                  decoration: InputDecoration(
                    isDense: true,
                    filled: true,
                    fillColor: pal.panelAlt,
                    hintText: 'Find on the desk',
                    prefixIcon: Icon(AppIcons.search, size: 19),
                    contentPadding: const EdgeInsets.symmetric(vertical: 11),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(22), borderSide: BorderSide.none),
                    enabledBorder:
                        OutlineInputBorder(borderRadius: BorderRadius.circular(22), borderSide: BorderSide.none),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear',
                            icon: Icon(AppIcons.close, size: 17),
                            onPressed: () {
                              _search.clear();
                              c.search('');
                              setState(() {});
                            }),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              IconButton(tooltip: 'See everything', onPressed: c.showAll, icon: Icon(AppIcons.focus)),
              IconButton(tooltip: 'Tidy up the desk', onPressed: _tidy, icon: Icon(AppIcons.neaten)),
            ]),
          ),
        ),
      );

  Widget _hint(Palette pal) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: _card(
          pal,
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 6, 8),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(AppIcons.touchDraws, size: 20, color: pal.muted),
              const SizedBox(width: 10),
              Flexible(
                child: Text('Hold a notebook to move it, or drag it with your pen. Your folders stay as they are.',
                    style: TextStyle(color: pal.body, fontWeight: FontWeight.w600)),
              ),
              const SizedBox(width: 4),
              TextButton(onPressed: _hintDone, child: const Text('OK')),
            ]),
          ),
        ),
      );

  Widget _empty(Palette pal) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(AppIcons.emptyShelf, size: 64, color: pal.faint),
          const SizedBox(height: 12),
          Text('Your desk is empty. Notebooks you make in the library show up here.',
              textAlign: TextAlign.center, style: TextStyle(color: pal.muted)),
        ]),
      );
}
