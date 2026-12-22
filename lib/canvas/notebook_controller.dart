import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../data/local_store.dart';
import '../hand/handwriting.dart';
import '../models/models.dart';
import '../models/page_ops.dart';
import '../sync/merge.dart';
import 'native_ink.dart';
import 'painters.dart' show checkboxRects;
import 'shapes.dart';
import 'smoothing.dart';
import '../search/handwriting.dart' show groupLines;

enum Tool { pen, highlighter, eraser, lasso, text, tape, laser }

/// How pages are laid out: one long scroll, two pages side by side, or a
/// book you turn one page at a time.
enum ViewMode { scroll, twoUp, book }

/// A saved pen: tool, colour and width, one tap away in the toolbar.
class PenPreset {
  const PenPreset(this.highlighter, this.color, this.width, [this.style = StrokeTool.pen]);
  final bool highlighter;
  final int color;
  final double width;
  final StrokeTool style;

  List<Object> toJson() => [highlighter, color, width, style.name];
  static PenPreset fromJson(List<dynamic> j) => PenPreset(j[0] as bool, j[1] as int, (j[2] as num).toDouble(),
      j.length > 3 ? StrokeTool.values.asNameMap()[j[3]] ?? StrokeTool.pen : StrokeTool.pen);

  @override
  bool operator ==(Object other) =>
      other is PenPreset &&
      other.highlighter == highlighter &&
      other.color == color &&
      other.width == width &&
      other.style == style;
  @override
  int get hashCode => Object.hash(highlighter, color, width, style);
}

/// The pen's starting colours (also its first quick colours).
const List<int> kPalette = [
  0xFF111111, // black
  0xFF1E4FD8, // blue
  0xFFD32F2F, // red
  0xFF2E7D32, // green
  0xFF7B1FA2, // purple
  0xFFEF6C00, // orange
];

/// Every pen colour in the pen's pop-up: a row of neutrals, then ten hues
/// from deep to light.
const List<int> kPenColors = [
  // neutrals and earth tones
  0xFF111111, 0xFF424242, 0xFF757575, 0xFFBDBDBD, 0xFFFFFFFF, //
  0xFF3E2723, 0xFF6D4C41, 0xFFA1887F, 0xFF0D1B4C, 0xFF1B3A2F, //
  // deep
  0xFFB71C1C, 0xFFE65100, 0xFFF57F17, 0xFF1B5E20, 0xFF00695C, //
  0xFF01579B, 0xFF0D47A1, 0xFF283593, 0xFF4A148C, 0xFF880E4F, //
  // bright
  0xFFE53935, 0xFFFB8C00, 0xFFFDD835, 0xFF43A047, 0xFF00897B, //
  0xFF039BE5, 0xFF1E4FD8, 0xFF5C6BC0, 0xFF8E24AA, 0xFFD81B60, //
  // soft
  0xFFEF9A9A, 0xFFFFCC80, 0xFFFFF59D, 0xFFA5D6A7, 0xFF80CBC4, //
  0xFF81D4FA, 0xFF90CAF9, 0xFF9FA8DA, 0xFFCE93D8, 0xFFF48FB1, //
];

const List<int> kHighlighterPalette = [
  0x66FFEB3B, // yellow
  0x6681D4FA, // blue
  0x66A5D6A7, // green
  0x66F48FB1, // pink
];

/// Every highlighter colour in the highlighter's pop-up.
const List<int> kHighlighterColors = [
  0x66FFEB3B, 0x66FFC107, 0x66FF9800, 0x66FF8A80, 0x66F48FB1, //
  0x66CE93D8, 0x669FA8DA, 0x6681D4FA, 0x6680DEEA, 0x6680CBC4, //
  0x66A5D6A7, 0x66C5E1A5, 0x66E6EE9C, 0x66BCAAA4, 0x66B0BEC5, //
];

/// A word on a page and the moment of a recording it was written or typed at.
class AudioMoment {
  const AudioMoment({required this.audioId, required this.ms, required this.pageId, required this.box});
  final String audioId, pageId;
  final int ms;
  final Rect box;
}

/// All editing state for one open notebook: current tool, the page being
/// edited, selection, and undo/redo (whole-page snapshots, so every kind of
/// edit is undoable the same way).
class NotebookController extends ChangeNotifier {
  NotebookController(this.notebook, this.store) {
    _open.putIfAbsent(notebook.id, () => []).add(this);
    openNotebooks.add(notebook.id);
    live[notebook.id] = this;
    handwriting.addListener(notifyListeners);
  }

  /// Every controller per notebook, oldest first: following links can open
  /// one notebook twice, on top of itself.
  static final _open = <String, List<NotebookController>>{};

  /// Work that finishes after the notebook was closed (a transcription, an
  /// answer from Claude) may still land here: it is saved, not shown.
  bool _disposed = false;

  /// The controller of each notebook open on screen, by notebook id.
  static final live = <String, NotebookController>{};

  /// Notebooks open on screen right now; background jobs leave them alone
  /// so they don't overwrite what you're writing.
  static final openNotebooks = <String>{};

  /// Ticks while a stroke, lasso or laser is being drawn. Only the overlay
  /// layer listens, so the rest of the screen is not rebuilt for every point.
  final ValueNotifier<int> liveTick = ValueNotifier(0);
  void _tick() {
    if (!_disposed) liveTick.value++;
  }

  /// Bumped on every real change; painters compare it to skip repaints.
  int rev = 0;

  @override
  void notifyListeners() {
    if (_disposed) return;
    _uiTimer?.cancel();
    _uiTimer = null;
    rev++;
    super.notifyListeners();
  }

  /// Bumped when ink on the page changes (a stroke written, erased, moved).
  /// The canvas listens and redraws just the page; the rest of the screen
  /// (toolbar, undo button) catches up a moment later, once the pen or
  /// eraser pauses, so writing and erasing never wait for it.
  final ValueNotifier<int> inkRev = ValueNotifier(0);
  Timer? _uiTimer;

  void inkChanged({bool save = true}) {
    if (!_disposed) {
      rev++;
      inkRev.value++;
      _notifySoon();
    }
    if (save) _scheduleSave();
  }

  void _notifySoon() {
    _uiTimer?.cancel();
    _uiTimer = Timer(const Duration(milliseconds: 400), notifyListeners);
  }

  final Notebook notebook;
  final LocalStore store;

  int pageIndex = 0;
  NotePage get page => notebook.pages[pageIndex];

  Tool tool = Tool.pen;
  int penColor = kPalette[0];
  double penWidth = 3;
  int highlighterColor = kHighlighterPalette[0];
  double highlighterWidth = 22;

  /// When true only the pen draws; fingers pan and zoom (palm rejection).
  /// On by default: a hand on the glass never leaves marks.
  bool stylusOnly = true;

  /// Whether a pen has ever been used in this app (remembered).
  bool penEverSeen = false;

  /// Two-finger tap undoes, three-finger tap redoes. Off by default: a
  /// resting hand can look like a two-finger tap.
  bool tapGestures = false;

  /// Holding the pen's side button erases.
  bool sideButtonErases = true;

  /// Eraser size (radius in page units).
  double eraserRadius = 14;

  /// Answer keys are hidden until you ask for them.
  bool showAnswers = false;
  bool get hasAnswers => notebook.answerKeys.isNotEmpty;

  /// How strongly the answers show over the page, 0.2 to 1.
  double answersOpacity = 1;

  void toggleAnswers() {
    showAnswers = !showAnswers;
    notifyListeners();
  }

  /// The answer picture for [p] from the key being shown, if any.
  String? answerFor(NotePage p) => showAnswers ? notebook.currentKey?.pages[p.id] : null;

  void setAnswersOpacity(double v) {
    answersOpacity = v.clamp(0.2, 1.0);
    notifyListeners();
  }

  /// Shows key [id] (and turns answers on).
  void showKey(String id) {
    notebook.activeKey = id;
    showAnswers = true;
    changed();
  }

  /// Call after adding, replacing, renaming or removing a key.
  void answerKeysChanged({bool show = false}) {
    if (show) showAnswers = true;
    if (notebook.answerKeys.isEmpty) showAnswers = false;
    changed();
  }

  /// Whole-stroke eraser (true) or one that rubs out only what it touches.
  bool eraseWhole = true; // pref 'eraseWhole'

  /// Colours used most recently, newest first: the quick colours in the bar.
  List<int> recentPenColors = [...kPalette.take(3)];
  List<int> recentHighlighterColors = [...kHighlighterPalette.take(3)];

  /// Stroke currently being drawn (not yet on the page).
  Stroke? liveStroke;

  /// Lasso polygon while drawing it.
  List<Offset> lassoPath = [];

  /// Selected item ids (strokes and text boxes) after a lasso.
  Set<String> selection = {};

  /// Text box currently open in the keyboard editor.
  String? editingTextId;

  /// History entries: a page snapshot ({'page': json}) or, for page
  /// add/delete/import, the whole page list ({'pages': [json...]}).
  final List<Map<String, dynamic>> _undoStack = [];
  final List<Map<String, dynamic>> _redoStack = [];
  Timer? _saveTimer;

  /// Colours picked with the colour picker, newest first (kept in prefs).
  List<int> customColors = [];
  List<int> customHighlighterColors = [];

  /// Saved pens shown in the toolbar.
  List<PenPreset> presets = [];

  /// Snap a stroke to a clean shape when the pen is held still at its end.
  bool shapeSnap = true;

  /// The ruler: when on, strokes that start along its edge come out straight.
  bool rulerOn = false;

  /// Revision tapes currently peeled back (not saved: tapes start hidden).
  final Set<String> revealedTapes = {};

  /// Tape rectangle being dragged out.
  Rect? liveTape;

  /// Laser pointer trail: points with the time they were drawn.
  final List<(Offset, DateTime)> laser = [];
  Timer? _laserTimer;

  /// Lasso clipboard: copied items as JSON (strokes, texts, stickers, images).
  /// Shared by every open notebook, so you can copy between notebooks (and
  /// between the two sides of split screen).
  static Map<String, List<Map<String, dynamic>>>? sharedClipboard;
  static String? _clipFrom; // notebook the clipboard's pictures live in
  Map<String, List<Map<String, dynamic>>>? get clipboard => sharedClipboard;
  set clipboard(Map<String, List<Map<String, dynamic>>>? v) {
    sharedClipboard = v;
    _clipFrom = notebook.id;
  }

  /// Audio: the recording in progress (strokes get stamped with its time).
  String? recordingId;
  DateTime? recordingStartedAt;

  /// When on, tapping ink written during a recording plays that moment.
  bool tapToPlay = false;

  /// A spot on the active page to flash (search results).
  Rect? highlight;

  /// Replay: while a recording plays, ink written after [replayMs] is faded.
  String? replayId;
  int replayMs = 0;

  /// The word that belongs to the moment being played, and its page.
  (String, Rect)? playingWord;

  /// Zoom writing window: the box on the active page shown magnified.
  Rect? zoomBox;

  /// Called when a shape snaps, so the canvas can give feedback.
  VoidCallback? onShapeSnapped;

  /// Set by the canvas so page jumps scroll there.
  void Function(int index)? onJumpToPage;
  VoidCallback? onFitWidth;

  bool get canUndo => _undoStack.isNotEmpty;
  bool get canRedo => _redoStack.isNotEmpty;

  // ---- history -----------------------------------------------------------

  /// Call before any change to the current page.
  void checkpoint() => _push(_undoStack, {'page': page.toJson()}, clearRedo: true);

  /// Call before adding, removing or reordering pages.
  void checkpointPages() => _push(_undoStack, _allPages(), clearRedo: true);

  Map<String, dynamic> _allPages() => {
        'pages': [for (final p in notebook.pages) p.toJson()],
        'index': pageIndex,
      };

  void _push(List<Map<String, dynamic>> stack, Map<String, dynamic> e, {bool clearRedo = false}) {
    stack.add(e);
    if (stack.length > 100) stack.removeAt(0);
    if (clearRedo) _redoStack.clear();
  }

  /// Restores [e] and returns the entry that undoes the restore.
  Map<String, dynamic> _restore(Map<String, dynamic> e) {
    if (e['pages'] != null) {
      final inverse = _allPages();
      notebook.pages = [for (final j in e['pages'] as List) NotePage.fromJson(j as Map<String, dynamic>)];
      pageIndex = (e['index'] as int).clamp(0, notebook.pages.length - 1);
      return inverse;
    }
    final json = e['page'] as Map<String, dynamic>;
    final i = notebook.pages.indexWhere((p) => p.id == json['id']);
    if (i < 0) return e;
    final inverse = {'page': notebook.pages[i].toJson()};
    notebook.pages[i] = NotePage.fromJson(json);
    pageIndex = i;
    return inverse;
  }

  void _replacePage(Map<String, dynamic> json) {
    notebook.pages[pageIndex] = NotePage.fromJson(json);
  }

  void undo() {
    if (!canUndo) return;
    _push(_redoStack, _restore(_undoStack.removeLast()));
    selection = {};
    editingTextId = null;
    changed();
  }

  void redo() {
    if (!canRedo) return;
    _push(_undoStack, _restore(_redoStack.removeLast()));
    selection = {};
    changed();
  }

  /// Notify listeners and save a moment later (debounced autosave).
  void changed({bool save = true}) {
    notifyListeners();
    if (save) _scheduleSave();
  }

  /// Saving waits until you pause, so it never lands mid-stroke.
  void _scheduleSave() {
    _edits++;
    _saveTimer?.cancel();
    if (_disposed) {
      _autosave();
    } else {
      _saveTimer = Timer(const Duration(milliseconds: 1200), _autosave);
    }
  }

  Timer? _prepareTimer;

  /// The first save after opening needs every stroke's saved form, which for
  /// a thick notebook is a noticeable freeze. This works them out ahead, a
  /// few milliseconds at a time, and never while the pen is down.
  void prepareSave() {
    final strokes = [for (final p in notebook.pages) ...p.strokes];
    var next = 0;
    if (strokes.isEmpty) return;
    _prepareTimer?.cancel();
    _prepareTimer = Timer.periodic(const Duration(milliseconds: 20), (timer) {
      if (liveStroke != null) return;
      final spent = Stopwatch()..start();
      while (next < strokes.length && spent.elapsedMilliseconds < 4) {
        strokes[next++].toJsonText();
      }
      if (next == strokes.length) timer.cancel();
    });
  }

  /// Counts edits, to know whether everything so far is on disk.
  int _edits = 0, _savedEdits = 0;

  /// Saves now, whether or not anything changed.
  Future<void> flush() async {
    _saveTimer?.cancel();
    final upTo = _edits;
    // Just looking at a notebook doesn't make it edited now.
    await store.save(notebook, touch: upTo != _savedEdits);
    _savedEdits = math.max(_savedEdits, upTo);
    _saveFailing = false;
  }

  /// Saves now if there is anything new. Never throws: a save that fails is
  /// reported through [onSaveFailed] and tried again.
  Future<void> saveIfChanged() async {
    if (_edits != _savedEdits) await _autosave();
  }

  /// Told once when saving starts to fail (the tablet is full, say).
  void Function(Object error)? onSaveFailed;
  bool _saveFailing = false;

  Future<void> _autosave() async {
    try {
      await flush();
    } catch (e) {
      if (_disposed) return;
      _saveTimer?.cancel();
      _saveTimer = Timer(const Duration(seconds: 10), _autosave);
      if (_saveFailing) return;
      _saveFailing = true;
      onSaveFailed?.call(e);
    }
  }

  // ---- changes from elsewhere ----------------------------------------------

  /// In the middle of a pen stroke, a drag or a swipe of the eraser.
  bool get _midGesture =>
      liveStroke != null || _erasing || _moving || _resizeBox != null || liveTape != null || lassoPath.isNotEmpty;

  /// Waits for the pen to lift. False if it doesn't within a few seconds
  /// ([orElse] then).
  Future<bool> settled({bool orElse = false}) async {
    for (var i = 0; i < 60 && _midGesture && !_disposed; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return !_midGesture || orElse;
  }

  /// Takes in [synced], what a sync made of [sent] (this notebook as it was
  /// when the sync began) and the changes made on another device. Anything
  /// done here in the meantime stays, and so does undo: earlier steps get the
  /// other device's changes too, so undoing never removes them.
  ///
  /// Returns true when nothing was done here in the meantime.
  bool applySynced(Map<String, dynamic> sent, Map<String, dynamic> synced) {
    final now = notebook.toJson();
    final untouched = sameDocument(now, sent);
    final out = untouched ? synced : applyEdits(sent, now, synced);
    notebook.sync = versionOf(synced);
    if (sameDocument(out, now)) return untouched;

    final j = {...out, 'pages': const <dynamic>[]};
    // Trashed on the website while it is open here: it is being used, so keep it.
    if (notebook.deletedAt == null) j.remove('deletedAt');
    final n = Notebook.fromJson(j);
    List<T> keep<T>(List<T> old, List<T> fresh, Map<String, dynamic> Function(T) json) => [
          for (final f in fresh) old.where((o) => same(json(o), json(f))).firstOrNull ?? f,
        ];
    notebook
      ..title = n.title
      ..folderId = n.folderId
      ..favorite = n.favorite
      ..design = n.design
      ..tags = n.tags
      ..deletedAt = n.deletedAt
      ..lockHash = n.lockHash
      ..examDate = n.examDate
      ..whiteboard = n.whiteboard
      ..activeKey = n.activeKey
      ..cards = n.cards
      ..updatedAt = n.updatedAt
      ..recordings = keep(notebook.recordings, n.recordings, (r) => r.toJson())
      ..answerKeys = keep(notebook.answerKeys, n.answerKeys, (k) => k.toJson());
    // The study timer writes into this map while it runs.
    notebook.studyLog
      ..clear()
      ..addAll(n.studyLog);

    final before = {for (final p in now['pages'] as List) (p as Map)['id'] as String: p as Map<String, dynamic>};
    final after = {for (final p in out['pages'] as List) (p as Map)['id'] as String: p as Map<String, dynamic>};
    if (after.isNotEmpty) {
      final here = page.id;
      final old = {for (final p in notebook.pages) p.id: p};
      notebook.pages = [
        for (final e in after.entries) same(before[e.key], e.value) ? old[e.key]! : NotePage.fromJson(e.value),
      ];
      final at = notebook.pages.indexWhere((p) => p.id == here);
      pageIndex = at >= 0 ? at : pageIndex.clamp(0, notebook.pages.length - 1);
      if (at < 0) editingTextId = null;
      for (final stack in [_undoStack, _redoStack]) {
        for (var i = 0; i < stack.length; i++) {
          stack[i] = _rebase(stack[i], before, after);
        }
      }
    }
    final ids = {
      for (final l in [page.strokes.map((s) => s.id), page.texts.map((t) => t.id)]) ...l,
      for (final l in [page.stickers.map((s) => s.id), page.images.map((i) => i.id)]) ...l,
    };
    selection = selection.where(ids.contains).toSet();
    if (!ids.contains(editingTextId)) editingTextId = null;
    notifyListeners();
    inkRev.value++;
    return untouched;
  }

  /// An undo step with the changes between [before] and [after] added.
  static Map<String, dynamic> _rebase(
      Map<String, dynamic> e, Map<String, Map<String, dynamic>> before, Map<String, Map<String, dynamic>> after) {
    if (e['pages'] case final List pages) {
      return {...e, 'pages': applyPagesEdits(before.values.toList(), pages, after.values.toList())};
    }
    final page = e['page'] as Map<String, dynamic>;
    final b = before[page['id']], a = after[page['id']];
    if (a == null || b == null || same(a, b)) return e;
    return {'page': applyPageEdits(b, page, a)};
  }

  @override
  void dispose() {
    _disposed = true;
    handwriting.removeListener(notifyListeners);
    if (liveIsNative) NativeInk.instance.drop();
    _saveTimer?.cancel();
    _uiTimer?.cancel();
    _prepareTimer?.cancel();
    _holdTimer?.cancel();
    _laserTimer?.cancel();
    liveTick.dispose();
    inkRev.dispose();
    viewRect.dispose();
    final left = _open[notebook.id]?..remove(this);
    if (left == null || left.isEmpty) {
      _open.remove(notebook.id);
      openNotebooks.remove(notebook.id);
      live.remove(notebook.id);
    } else {
      live[notebook.id] = left.last;
    }
    // Opening a notebook counts as using it, even when nothing was written.
    _edits == _savedEdits ? store.touch(notebook).ignore() : _autosave();
    super.dispose();
  }

  // ---- saved pens and colours --------------------------------------------------

  Future<void> loadPenPrefs() async {
    final p = await store.loadPrefs();
    if (_disposed) return;
    customColors = [for (final c in p['customColors'] as List? ?? []) c as int];
    customHighlighterColors = [for (final c in p['customHighlighterColors'] as List? ?? []) c as int];
    presets = [for (final j in p['penPresets'] as List? ?? []) PenPreset.fromJson(j as List)];
    shapeSnap = p['shapeSnap'] as bool? ?? true;
    hoverDot = p['hoverDot'] as bool? ?? false;
    fastInk = p['fastInk'] as bool? ?? true;
    smoothing = (p['smoothing'] as int? ?? 1).clamp(0, 2);
    pressureFeel = (p['pressureFeel'] as int? ?? 1).clamp(0, 2);
    pressureOn = p['pressure'] as bool? ?? true;
    // 'penOnly' replaced 'stylusOnly' when pen-only became the default.
    stylusOnly = p['penOnly'] as bool? ?? true;
    penEverSeen = p['penSeen'] as bool? ?? false;
    tapGestures = p['tapGestures'] as bool? ?? false;
    sideButtonErases = p['sideButton'] as bool? ?? true;
    eraserRadius = (p['eraserSize'] as num? ?? 14).toDouble();
    eraseWhole = p['eraseWhole'] as bool? ?? true;
    if (p['recentPen'] case final List l when l.isNotEmpty) recentPenColors = [for (final c in l) c as int];
    if (p['recentHl'] case final List l when l.isNotEmpty) recentHighlighterColors = [for (final c in l) c as int];
    if (p['penColor'] case final int v) penColor = v;
    if (p['penWidth'] case final num v) penWidth = v.toDouble();
    if (p['hlColor'] case final int v) highlighterColor = v;
    if (p['hlWidth'] case final num v) highlighterWidth = v.toDouble();
    penStyle = StrokeTool.values.asNameMap()[p['penStyle']] ?? StrokeTool.pen;
    if (!penStyle.isInk) penStyle = StrokeTool.pen;
    _penPrefsLoaded = true;
    notifyListeners();
  }

  bool _penPrefsLoaded = false;

  Future<void> _savePenPrefs() async {
    if (!_penPrefsLoaded) return; // don't overwrite saved choices with defaults
    await store.updatePrefs(_writePenPrefs);
  }

  void _writePenPrefs(Map<String, dynamic> p) {
    p['customColors'] = customColors;
    p['customHighlighterColors'] = customHighlighterColors;
    p['penPresets'] = [for (final x in presets) x.toJson()];
    p['shapeSnap'] = shapeSnap;
    p['hoverDot'] = hoverDot;
    p['fastInk'] = fastInk;
    p['smoothing'] = smoothing;
    p['pressureFeel'] = pressureFeel;
    p['pressure'] = pressureOn;
    p['penStyle'] = penStyle.name;
    p['penOnly'] = stylusOnly;
    p['penSeen'] = penEverSeen;
    p['tapGestures'] = tapGestures;
    p['sideButton'] = sideButtonErases;
    p['eraserSize'] = eraserRadius;
    p['eraseWhole'] = eraseWhole;
    p['recentPen'] = recentPenColors;
    p['recentHl'] = recentHighlighterColors;
    p['penColor'] = penColor;
    p['penWidth'] = penWidth;
    p['hlColor'] = highlighterColor;
    p['hlWidth'] = highlighterWidth;
  }

  /// Adds a colour from the picker and makes it current.
  void addCustomColor(int color) {
    final hl = tool == Tool.highlighter;
    final list = hl ? customHighlighterColors : customColors;
    final c = hl ? (color & 0x00FFFFFF) | 0x66000000 : color | 0xFF000000;
    list
      ..remove(c)
      ..insert(0, c);
    if (list.length > 6) list.removeLast();
    setColor(c);
    _savePenPrefs();
  }

  PenPreset get currentPen => tool == Tool.highlighter
      ? PenPreset(true, highlighterColor, highlighterWidth)
      : PenPreset(false, penColor, penWidth, penStyle);

  /// Ballpoint, fountain or pencil for new ink. With ink selected, it also
  /// changes the selected strokes.
  StrokeTool penStyle = StrokeTool.pen;

  /// Handwriting smoothing: 0 off, 1 light, 2 strong.
  int smoothing = 1;

  /// Pressing harder makes thicker lines (pref 'pressure').
  bool pressureOn = true;

  void setPressureOn(bool on) {
    pressureOn = on;
    notifyListeners();
    _savePenPrefs();
  }

  ViewMode viewMode = ViewMode.scroll;

  /// The visible part of the current page, in page units (for the minimap).
  final viewRect = ValueNotifier<Rect?>(null);

  /// Set by the minimap: the canvas centres this page point, then clears it.
  Offset? pendingCenter;

  void centerOn(Offset pagePoint) {
    pendingCenter = pagePoint;
    notifyListeners();
  }

  /// Whiteboards grow when you write near the right or bottom edge.
  void _growWhiteboard(Rect b) {
    if (!notebook.whiteboard) return;
    const margin = 400.0, step = 1200.0;
    var grew = false;
    if (b.right > page.width - margin) {
      page.width += step;
      grew = true;
    }
    if (b.bottom > page.height - margin) {
      page.height += step;
      grew = true;
    }
    if (grew) notifyListeners();
  }

  void setViewMode(ViewMode m) {
    viewMode = m;
    notifyListeners();
  }

  void setPenStyle(StrokeTool style) {
    if (!style.isInk) return;
    penStyle = style;
    if (selection.isNotEmpty) {
      checkpoint();
      for (final s in page.strokes) {
        if (selection.contains(s.id) && s.tool.isInk) s.tool = style;
      }
      changed();
    } else if (tool != Tool.pen) {
      tool = Tool.pen;
    }
    notifyListeners();
    _savePenPrefs();
  }

  /// Makes the selected ink thicker (factor > 1) or thinner.
  void scaleSelectionWidth(double factor) {
    if (selection.isEmpty) return;
    checkpoint();
    for (final s in page.strokes) {
      if (selection.contains(s.id)) s.width = (s.width * factor).clamp(0.6, 60.0);
    }
    changed();
  }

  /// Sets the selected ink to one thickness.
  void setSelectionWidth(double w) {
    if (selection.isEmpty) return;
    checkpoint();
    for (final s in page.strokes) {
      if (selection.contains(s.id) && s.tool.isInk) s.width = w;
    }
    changed();
  }

  void savePreset() {
    final p = currentPen;
    if (presets.contains(p)) return;
    presets.add(p);
    if (presets.length > 6) presets.removeAt(0);
    notifyListeners();
    _savePenPrefs();
  }

  void removePreset(PenPreset p) {
    presets.remove(p);
    notifyListeners();
    _savePenPrefs();
  }

  void usePreset(PenPreset p) {
    if (p.highlighter) {
      tool = Tool.highlighter;
      highlighterColor = p.color;
      highlighterWidth = p.width;
    } else {
      tool = Tool.pen;
      penColor = p.color;
      penWidth = p.width;
      penStyle = p.style;
    }
    selection = {};
    notifyListeners();
  }

  /// A dot under a pen hovering just above the glass, where it will land.
  /// Off unless turned on in the pen settings.
  bool hoverDot = false;

  /// Fast ink: Android draws the stroke in progress straight to the screen
  /// (see native_ink.dart). On unless turned off in the pen settings.
  bool fastInk = true;

  /// The stroke in progress is being drawn by fast ink, so the page's own
  /// overlay leaves it out.
  bool liveIsNative = false;

  void toggleFastInk() {
    fastInk = !fastInk;
    notifyListeners();
    _savePenPrefs();
  }

  void toggleHoverDot() {
    hoverDot = !hoverDot;
    notifyListeners();
    _savePenPrefs();
  }

  void toggleShapeSnap() {
    shapeSnap = !shapeSnap;
    notifyListeners();
    _savePenPrefs();
  }

  void toggleRuler() {
    rulerOn = !rulerOn;
    notifyListeners();
  }

  // ---- tools -------------------------------------------------------------

  void setTool(Tool t) {
    tool = t;
    if (t != Tool.lasso) selection = {};
    if (t != Tool.text && editingTextId != null) finishTextEdit();
    notifyListeners();
  }

  void setColor(int c) {
    if (tool == Tool.highlighter) {
      highlighterColor = c;
      _remember(recentHighlighterColors, c);
    } else {
      penColor = c;
      _remember(recentPenColors, c);
      if (tool != Tool.pen && tool != Tool.lasso) tool = Tool.pen;
    }
    if (selection.isNotEmpty) recolorSelection(c);
    notifyListeners();
    _savePenPrefs();
  }

  /// Keeps the three quick colours: a colour already there stays in place,
  /// a new one replaces the oldest.
  static void _remember(List<int> recent, int c) {
    if (recent.contains(c)) return;
    recent.insert(0, c);
    while (recent.length > 3) {
      recent.removeLast();
    }
  }

  void toggleTapGestures() {
    tapGestures = !tapGestures;
    notifyListeners();
    _savePenPrefs();
  }

  void toggleSideButtonErases() {
    sideButtonErases = !sideButtonErases;
    notifyListeners();
    _savePenPrefs();
  }

  void setEraserRadius(double r) {
    eraserRadius = r;
    notifyListeners();
    _savePenPrefs();
  }

  void setEraseWhole(bool whole) {
    eraseWhole = whole;
    notifyListeners();
    _savePenPrefs();
  }

  /// How pressure turns into line width: 0 soft, 1 normal, 2 firm.
  int pressureFeel = 1;

  void setPressureFeel(int v) {
    pressureFeel = v.clamp(0, 2);
    notifyListeners();
    _savePenPrefs();
  }

  void setSmoothing(int level) {
    smoothing = level.clamp(0, 2);
    notifyListeners();
    _savePenPrefs();
  }

  /// [save] is false while a size slider is dragged; the last value saves.
  void setWidth(double w, {bool save = true}) {
    if (selection.isNotEmpty) {
      if (save) setSelectionWidth(w);
      return;
    }
    if (tool == Tool.highlighter) {
      highlighterWidth = w;
    } else {
      penWidth = w;
    }
    notifyListeners();
    if (save) _savePenPrefs();
  }

  void savePenSettings() => _savePenPrefs();

  void toggleStylusOnly() {
    stylusOnly = !stylusOnly;
    notifyListeners();
    _savePenPrefs();
  }

  /// Called when a pen is used. Remembers that this device has one.
  void penDetected() {
    if (penEverSeen) return;
    penEverSeen = true;
    _savePenPrefs();
  }

  // ---- drawing -----------------------------------------------------------

  Timer? _holdTimer;
  bool _snapped = false;

  /// Straight-edge constraint for the stroke being drawn (from the ruler).
  (Offset, Offset)? strokeGuide;

  void beginStroke(Offset p, double pressure, {(Offset, Offset)? guide, double? timeMs}) {
    final hl = tool == Tool.highlighter;
    _pressure = pressureOn ? pressure : 0.5;
    strokeGuide = guide;
    _snapped = false;
    final start = guide == null ? p : _project(p, guide);
    final t = timeMs ?? _clockMs;
    _filter = guide == null && smoothing > 0 ? (OneEuro2D.forLevel(smoothing)..reset(start.dx, start.dy, t)) : null;
    _raw
      ..clear()
      ..add((start, t));
    predicted.clear();
    liveStroke = Stroke(
      points: [InkPoint(start.dx, start.dy, _pressure)],
      color: hl ? highlighterColor : penColor,
      width: hl ? highlighterWidth : penWidth,
      tool: hl ? StrokeTool.highlighter : penStyle,
      audioId: recordingId,
      audioMs: recordingMs,
    );
    _armHold();
    _tick(); // only the overlay draws the stroke in progress
  }

  static Offset _project(Offset p, (Offset, Offset) line) {
    final (a, b) = line;
    final ab = b - a;
    final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
    if (len2 == 0) return a;
    final t = ((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2;
    return a + ab * t;
  }

  /// Smoothed pressure of the stroke being drawn.
  double _pressure = 0.5;

  /// [minStep] is the smallest move worth a new point, in page units: the
  /// canvas passes a third of a screen pixel, so zoomed in you keep detail.
  ///
  /// [timeMs] is when the pen was there (the event's time stamp), which the
  /// live smoothing and the ink prediction use; it defaults to now.
  void extendStroke(Offset p, double pressure, {double minStep = 0.8, double? timeMs}) {
    final s = liveStroke;
    if (s == null || _snapped) return;
    final t = timeMs ?? _clockMs;
    final raw = strokeGuide == null ? p : _project(p, strokeGuide!);
    _raw.add((raw, t));
    if (_raw.length > 6) _raw.removeAt(0);
    final f = _filter;
    final q = f == null
        ? raw
        : (() {
            final (x, y) = f.filter(raw.dx, raw.dy, t);
            return Offset(x, y);
          })();
    _predict(minStep);
    final last = s.points.last;
    if ((Offset(last.x, last.y) - q).distance < minStep) {
      _tick();
      return; // skip jitter
    }
    // Pressure is eased so a single noisy reading can't blob or pinch the
    // line. The pen lands lightly, so the first points take the pressure
    // that follows instead of starting thin.
    final pr = pressureOn ? pressure : 0.5;
    _pressure = _pressure + (pr - _pressure) * 0.4;
    if (s.points.length < 4 && pressureOn) {
      for (var i = 0; i < s.points.length; i++) {
        final o = s.points[i];
        if (o.pressure < _pressure) s.points[i] = InkPoint(o.x, o.y, _pressure);
      }
    }
    s.points.add(InkPoint(q.dx, q.dy, _pressure));
    if (strokeGuide == null) _armHold();
    _tick();
  }

  final _clock = Stopwatch()..start();
  double get _clockMs => _clock.elapsedMicroseconds / 1000.0;

  /// Live smoothing for the stroke being drawn (null when smoothing is off
  /// or the ruler is guiding it).
  OneEuro2D? _filter;

  /// The last few raw pen positions with their times, newest last.
  final List<(Offset, double)> _raw = [];

  /// The last bit of line, from the smoothed ink to where the pen really
  /// is, so the ink never trails behind the tip. It is never a guess past
  /// the pen (a guess that overshot and pulled back felt like the line
  /// snapping). Redrawn with every pen sample and never saved.
  final List<InkPoint> predicted = [];

  void _predict(double minStep) {
    predicted.clear();
    final tool = liveStroke?.tool;
    // Only solid ink: on see-through ink the extra bit would show as a
    // darker overlap.
    if (strokeGuide != null || _filter == null || _raw.isEmpty) return;
    if (tool != StrokeTool.pen && tool != StrokeTool.fountain) return;
    final pn = _raw.last.$1;
    final l = liveStroke!.points.last;
    if ((Offset(l.x, l.y) - pn).distance < minStep) return;
    predicted.add(InkPoint(pn.dx, pn.dy, _pressure));
  }

  /// How long the pen must rest before a drawing becomes a clean shape, and
  /// how big it must be: small letters (an "o", an "l") never snap.
  static const snapHoldMs = 800;
  static const snapMinSize = 60.0;

  /// Holding the pen still for a moment at the end of a stroke turns it
  /// into a clean line, circle, rectangle, triangle or polygon.
  void _armHold() {
    _holdTimer?.cancel();
    if (!shapeSnap || tool != Tool.pen) return;
    _holdTimer = Timer(const Duration(milliseconds: snapHoldMs), () {
      final s = liveStroke;
      if (s == null || s.points.length < 6) return;
      final b = s.bounds;
      if (math.max(b.width, b.height) < snapMinSize) return;
      final shape = recognizeShape([for (final p in s.points) p.offset]);
      if (shape == null) return;
      final pr = s.points.map((p) => p.pressure).reduce((a, b) => a + b) / s.points.length;
      s.points = [for (final o in shape) InkPoint(o.dx, o.dy, pr)];
      _snapped = true;
      if (liveIsNative) {
        // The page shows the clean shape from here on.
        liveIsNative = false;
        NativeInk.instance.drop();
      }
      predicted.clear();
      onShapeSnapped?.call();
      notifyListeners();
    });
  }

  void cancelStroke() {
    _holdTimer?.cancel();
    if (liveIsNative) {
      liveIsNative = false;
      NativeInk.instance.drop();
    }
    liveStroke = null;
    predicted.clear();
    _tick();
  }

  void endStroke() {
    _holdTimer?.cancel();
    if (liveIsNative) {
      liveIsNative = false;
      // Once the page has drawn the stroke, the fast copy can go.
      SchedulerBinding.instance.addPostFrameCallback((_) => NativeInk.instance.done());
      SchedulerBinding.instance.scheduleFrame();
    }
    final guided = strokeGuide != null;
    strokeGuide = null;
    final s = liveStroke;
    liveStroke = null;
    predicted.clear();
    if (s == null) return;
    if (s.tool.isInk && _isTap(s) && toggleCheckboxAt(s.points.first.offset)) {
      notifyListeners();
      return; // a tap on a to-do box ticks it instead of leaving a dot
    }
    // Smoothing already happened as the points came in, so the stroke stays
    // exactly as drawn. It only finishes at the spot where the pen lifted.
    if (!_snapped && !guided && _filter != null && _raw.length > 1 && s.points.length > 1) {
      final end = _raw.last.$1;
      final l = s.points.last;
      if ((Offset(l.x, l.y) - end).distance > 0.3) s.points.add(InkPoint(end.dx, end.dy, l.pressure));
    }
    _filter = null;
    if (s.points.length == 1) {
      final p = s.points.first; // a tap makes a dot
      s.points.add(InkPoint(p.x + 0.1, p.y + 0.1, p.pressure));
    }
    checkpoint();
    page.strokes.add(s);
    _growWhiteboard(s.bounds);
    _tick();
    inkChanged();
  }

  static bool _isTap(Stroke s) {
    final b = s.bounds;
    return b.width < 8 && b.height < 8 && s.points.length < 8;
  }

  /// Ticks or unticks the to-do box under [p]. False if there is none.
  bool toggleCheckboxAt(Offset p) {
    final boxes = checkboxRects(page.paper, Size(page.width, page.height));
    for (final (i, r) in boxes.indexed) {
      if (!r.inflate(10).contains(p)) continue;
      checkpoint();
      page.checked.contains(i) ? page.checked.remove(i) : page.checked.add(i);
      changed();
      return true;
    }
    return false;
  }

  // ---- eraser (whole-stroke) ----------------------------------------------

  bool _erasing = false;

  void eraseAt(Offset p, {double? radius}) {
    final r = radius ?? eraserRadius;
    if (!eraseWhole && radius == null) return _rubOut(p, r);
    final hit = <Stroke>[];
    for (final s in page.strokes) {
      if (!s.bounds.inflate(r).contains(p)) continue;
      final pts = s.points;
      for (var i = 0; i < pts.length; i++) {
        final a = pts[i].offset;
        final b = i + 1 < pts.length ? pts[i + 1].offset : a;
        if (_distToSegment(p, a, b) <= r + s.width / 2) {
          hit.add(s);
          break;
        }
      }
    }
    final stickers = page.stickers.where((s) => s.bounds.contains(p)).toList();
    if (hit.isEmpty && stickers.isEmpty) return;
    if (!_erasing) {
      checkpoint(); // one undo step per eraser gesture
      _erasing = true;
    }
    page.strokes.removeWhere(hit.contains);
    page.stickers.removeWhere(stickers.contains);
    inkChanged();
  }

  void endErase() => _erasing = false;

  /// The partial eraser: removes only the ink under it, splitting a stroke
  /// into the pieces that are left.
  void _rubOut(Offset p, double r) {
    final changedStrokes = <Stroke, List<Stroke>>{};
    for (final s in page.strokes) {
      if (!s.bounds.inflate(r).contains(p)) continue;
      final reach = r + s.width / 2;
      final pts = s.points;
      if (!pts.any((q) => (q.offset - p).distance <= reach) && !_segmentsNear(pts, p, reach)) {
        continue;
      }
      // Densify long segments so a cut lands where the eraser is.
      final dense = <InkPoint>[];
      for (var i = 0; i < pts.length; i++) {
        dense.add(pts[i]);
        if (i + 1 < pts.length) {
          final a = pts[i], b = pts[i + 1];
          final steps = ((b.offset - a.offset).distance / math.max(2.0, r / 3)).floor();
          for (var k = 1; k < steps; k++) {
            final t = k / steps;
            dense.add(
                InkPoint(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, a.pressure + (b.pressure - a.pressure) * t));
          }
        }
      }
      final pieces = <Stroke>[];
      var run = <InkPoint>[];
      void flush() {
        if (run.length >= 2) {
          pieces.add(Stroke(
              points: run, color: s.color, width: s.width, tool: s.tool, audioId: s.audioId, audioMs: s.audioMs));
        }
        run = [];
      }

      for (final q in dense) {
        if ((q.offset - p).distance <= reach) {
          flush();
        } else {
          run.add(q);
        }
      }
      flush();
      changedStrokes[s] = pieces;
    }
    final stickers = page.stickers.where((s) => s.bounds.contains(p)).toList();
    if (changedStrokes.isEmpty && stickers.isEmpty) return;
    if (!_erasing) {
      checkpoint();
      _erasing = true;
    }
    final out = <Stroke>[];
    for (final s in page.strokes) {
      final pieces = changedStrokes[s];
      if (pieces == null) {
        out.add(s);
      } else {
        out.addAll(pieces);
      }
    }
    page.strokes
      ..clear()
      ..addAll(out);
    page.stickers.removeWhere(stickers.contains);
    changed();
  }

  static bool _segmentsNear(List<InkPoint> pts, Offset p, double reach) {
    for (var i = 0; i + 1 < pts.length; i++) {
      if (_distToSegment(p, pts[i].offset, pts[i + 1].offset) <= reach) return true;
    }
    return false;
  }

  static double _distToSegment(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
    if (len2 == 0) return (p - a).distance;
    var t = ((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2;
    t = t.clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }

  // ---- lasso -------------------------------------------------------------

  Iterable<ImageItem> get _freeImages => page.images.where((i) => !i.locked);

  Rect? get selectionBounds {
    if (selection.isEmpty) return null;
    Rect? r;
    void add(Rect b) => r = r == null ? b : r!.expandToInclude(b);
    for (final s in page.strokes) {
      if (selection.contains(s.id)) add(s.bounds);
    }
    for (final t in page.texts) {
      if (selection.contains(t.id)) add(t.bounds);
    }
    for (final s in page.stickers) {
      if (selection.contains(s.id)) add(s.bounds);
    }
    for (final i in _freeImages) {
      if (selection.contains(i.id)) add(i.bounds);
    }
    return r;
  }

  /// The resize handle sits on the bottom-right corner of the selection box.
  Offset? get resizeHandle {
    final b = selectionBounds;
    return b?.inflate(8).bottomRight;
  }

  void beginLasso(Offset p) {
    lassoPath = [p];
    selection = {};
    notifyListeners();
  }

  void extendLasso(Offset p) {
    lassoPath.add(p);
    _tick();
  }

  void endLasso() {
    if (lassoPath.length > 2) {
      final poly = Path()..addPolygon(lassoPath, true);
      final sel = <String>{};
      for (final s in page.strokes) {
        // Selected if most of its points fall inside the loop.
        final inside = s.points.where((pt) => poly.contains(pt.offset)).length;
        if (inside >= s.points.length * 0.6) sel.add(s.id);
      }
      for (final t in page.texts) {
        if (poly.contains(t.bounds.center)) sel.add(t.id);
      }
      for (final s in page.stickers) {
        if (poly.contains(s.bounds.center)) sel.add(s.id);
      }
      for (final i in _freeImages) {
        if (poly.contains(i.bounds.center)) sel.add(i.id);
      }
      selection = sel;
    }
    lassoPath = [];
    notifyListeners();
  }

  bool _moving = false;

  void moveSelection(Offset delta) {
    if (selection.isEmpty) return;
    if (!_moving) {
      checkpoint();
      _moving = true;
    }
    for (final s in page.strokes) {
      if (selection.contains(s.id)) s.translate(delta.dx, delta.dy);
    }
    for (final t in page.texts) {
      if (selection.contains(t.id)) {
        t.x += delta.dx;
        t.y += delta.dy;
      }
    }
    for (final s in page.stickers) {
      if (selection.contains(s.id)) {
        s.x += delta.dx;
        s.y += delta.dy;
      }
    }
    for (final i in _freeImages) {
      if (selection.contains(i.id)) {
        i.x += delta.dx;
        i.y += delta.dy;
      }
    }
    inkChanged(save: false);
  }

  // Resize: scale the selection about its top-left corner. Copies of the
  // selected items as they were are kept, so repeated small drags don't
  // accumulate rounding; everything else on the page is left alone.
  NotePage? _resizeFrom;
  Rect? _resizeBox;

  void beginResize() {
    _resizeBox = selectionBounds;
    if (_resizeBox == null) return;
    checkpoint();
    _resizeFrom = NotePage.fromJson({...page.toJson(withStrokes: false), ..._selectedJson()});
  }

  void resizeTo(Offset p) {
    final box = _resizeBox, from = _resizeFrom;
    if (box == null || from == null) return;
    final anchor = box.topLeft;
    final f = ((p - anchor).distance / (box.bottomRight - anchor).distance).clamp(0.15, 8.0);
    double sx(double x) => anchor.dx + (x - anchor.dx) * f;
    double sy(double y) => anchor.dy + (y - anchor.dy) * f;
    final strokes = {for (final s in from.strokes) s.id: s};
    for (final s in page.strokes) {
      final o = strokes[s.id];
      if (o == null) continue;
      s
        ..points = o.points
        ..width = o.width
        ..scaleAbout(anchor, f);
    }
    final texts = {for (final t in from.texts) t.id: t};
    for (final t in page.texts) {
      final o = texts[t.id];
      if (o == null) continue;
      t
        ..x = sx(o.x)
        ..y = sy(o.y)
        ..width = o.width * f
        ..fontSize = (o.fontSize * f).clamp(6, 200).toDouble();
    }
    final stickers = {for (final s in from.stickers) s.id: s};
    for (final s in page.stickers) {
      final o = stickers[s.id];
      if (o == null) continue;
      s
        ..x = sx(o.x)
        ..y = sy(o.y)
        ..size = o.size * f;
    }
    final images = {for (final i in from.images) i.id: i};
    for (final i in page.images) {
      final o = images[i.id];
      if (o == null) continue;
      i
        ..x = sx(o.x)
        ..y = sy(o.y)
        ..width = o.width * f
        ..height = o.height * f;
    }
    inkChanged(save: false);
  }

  void endResize() {
    _resizeFrom = null;
    _resizeBox = null;
    changed();
  }

  Map<String, List<Map<String, dynamic>>> _selectedJson() => {
        'strokes': [
          for (final s in page.strokes)
            if (selection.contains(s.id)) s.toJson()
        ],
        'texts': [
          for (final t in page.texts)
            if (selection.contains(t.id)) t.toJson()
        ],
        'stickers': [
          for (final s in page.stickers)
            if (selection.contains(s.id)) s.toJson()
        ],
        'images': [
          for (final i in _freeImages)
            if (selection.contains(i.id)) i.toJson()
        ],
      };

  void _removeSelected() {
    page.strokes.removeWhere((s) => selection.contains(s.id));
    page.texts.removeWhere((t) => selection.contains(t.id));
    page.stickers.removeWhere((s) => selection.contains(s.id));
    page.images.removeWhere((i) => !i.locked && selection.contains(i.id));
  }

  /// Adds copies of [items] to [target] (fresh ids, shifted by [offset]) and
  /// returns the new ids.
  Set<String> _addItems(NotePage target, Map<String, List<Map<String, dynamic>>> items, Offset offset) {
    final ids = <String>{};
    Map<String, dynamic> fresh(Map<String, dynamic> j) {
      final id = newId();
      ids.add(id);
      return {...j, 'id': id};
    }

    for (final j in items['strokes'] ?? const []) {
      target.strokes.add(Stroke.fromJson(fresh(j))..translate(offset.dx, offset.dy));
    }
    for (final j in items['texts'] ?? const []) {
      final t = TextBlock.fromJson(fresh(j));
      target.texts.add(t
        ..x += offset.dx
        ..y += offset.dy);
    }
    for (final j in items['stickers'] ?? const []) {
      final s = Sticker.fromJson(fresh(j));
      target.stickers.add(s
        ..x += offset.dx
        ..y += offset.dy);
    }
    for (final j in items['images'] ?? const []) {
      final i = ImageItem.fromJson(fresh(j));
      target.images.add(i
        ..x += offset.dx
        ..y += offset.dy);
    }
    return ids;
  }

  void copySelection() {
    if (selection.isEmpty) return;
    clipboard = _selectedJson();
    notifyListeners();
  }

  void cutSelection() {
    if (selection.isEmpty) return;
    clipboard = _selectedJson();
    checkpoint();
    _removeSelected();
    selection = {};
    changed();
  }

  /// Pastes the clipboard on the current page, nudged so it's visible as a copy.
  void paste() {
    final clip = clipboard;
    if (clip == null) return;
    // Pictures copied from another notebook: bring their files along.
    if (_clipFrom != null && _clipFrom != notebook.id) {
      for (final j in clip['images'] ?? const <Map<String, dynamic>>[]) {
        final name = j['file'] as String;
        final src = store.assetFile(_clipFrom!, name);
        final dst = store.assetFile(notebook.id, name);
        try {
          if (src.existsSync() && !dst.existsSync()) {
            dst.parent.createSync(recursive: true);
            src.copySync(dst.path);
          }
        } catch (_) {}
      }
    }
    checkpoint();
    tool = Tool.lasso;
    selection = _addItems(page, clip, const Offset(30, 30));
    changed();
  }

  /// Snips the lassoed area of the page (PDF text, diagrams, ink, all of it)
  /// into a picture on the clipboard, ready to paste into any notebook.
  Future<bool> snipSelection(Future<Uint8List?> Function(NotePage page, Rect area) renderArea) async {
    final b = selectionBounds;
    if (b == null || b.width < 4 || b.height < 4) return false;
    final area = b.inflate(4).intersect(Offset.zero & Size(page.width, page.height));
    final png = await renderArea(page, area);
    if (png == null) return false;
    final file = await store.addAsset(notebook.id, png, 'png');
    clipboard = {
      'images': [
        ImageItem(file: file, x: area.left, y: area.top, width: area.width, height: area.height, locked: false).toJson()
      ],
    };
    selection = {};
    notifyListeners();
    return true;
  }

  void duplicateSelection() {
    if (selection.isEmpty) return;
    checkpoint();
    selection = _addItems(page, _selectedJson(), const Offset(30, 30));
    changed();
  }

  /// Moves the selected items to page [target] (same position), and goes there.
  void moveSelectionToPage(int target) {
    if (selection.isEmpty || target == pageIndex || target < 0 || target >= notebook.pages.length) return;
    checkpointPages();
    final items = _selectedJson();
    _removeSelected();
    final ids = _addItems(notebook.pages[target], items, Offset.zero);
    goToPage(target);
    tool = Tool.lasso;
    selection = ids;
    changed();
  }

  /// Links the selected area to [pageId] (in [notebookId], or this notebook).
  void linkSelection({required String pageId, String? notebookId, required String label}) {
    final b = selectionBounds;
    if (b == null) return;
    checkpoint();
    page.links.add(PageLink(rect: b.inflate(6), pageId: pageId, notebookId: notebookId, label: label));
    selection = {};
    changed();
  }

  PageLink? linkAt(Offset p) {
    for (final l in page.links.reversed) {
      if (l.rect.inflate(4).contains(p) || linkChipRect(l).contains(p)) return l;
    }
    return null;
  }

  /// The little "go to" chip drawn at a link's top-right corner.
  static Rect linkChipRect(PageLink l) => Rect.fromCircle(center: Offset(l.rect.right + 2, l.rect.top), radius: 24);

  /// Opens writing room at [y] on this page: everything below moves down,
  /// and a worksheet picture crossing the line is split in two.
  void insertSpaceAt(double y, {double height = 320}) {
    checkpoint();
    insertSpace(page, y.clamp(0, page.height), height);
    changed();
  }

  void deleteLink(String id) {
    checkpoint();
    page.links.removeWhere((l) => l.id == id);
    changed();
  }

  void endMove() {
    if (_moving) changed();
    _moving = false;
  }

  void deleteSelection() {
    if (selection.isEmpty) return;
    checkpoint();
    _removeSelected();
    selection = {};
    changed();
  }

  void recolorSelection(int color) {
    checkpoint();
    for (final s in page.strokes) {
      if (selection.contains(s.id) && s.tool.isInk) s.color = color;
    }
    for (final t in page.texts) {
      if (selection.contains(t.id)) t.color = color;
    }
    changed();
  }

  void clearSelection() {
    selection = {};
    notifyListeners();
  }

  // ---- text boxes --------------------------------------------------------

  TextBlock? textAt(Offset p) {
    for (final t in page.texts.reversed) {
      if (t.bounds.inflate(6).contains(p)) return t;
    }
    return null;
  }

  void tapText(Offset p) {
    final existing = textAt(p);
    if (existing != null) {
      editingTextId = existing.id;
    } else {
      checkpoint();
      final t = TextBlock(
          x: p.dx,
          y: p.dy - 14,
          width: (page.width - p.dx - 40).clamp(160, 700).toDouble(),
          color: penColor,
          hand: handwriting.forTyped);
      page.texts.add(t);
      editingTextId = t.id;
      changed();
    }
    notifyListeners();
  }

  String? _textBefore;

  TextBlock? get editingText => page.texts.where((t) => t.id == editingTextId).firstOrNull;

  /// Text boxes the format buttons act on: the open one, else selected ones.
  List<TextBlock> get _formatTargets {
    final e = editingText;
    if (e != null) return [e];
    return page.texts.where((t) => selection.contains(t.id)).toList();
  }

  bool get canFormatText => _formatTargets.isNotEmpty;

  /// Whether the text boxes the format buttons act on are in handwriting.
  bool get textInHand => _formatTargets.firstOrNull?.hand ?? false;

  /// Size, bold, handwriting, bullet points and rotation for text boxes.
  void formatText(
      {double? sizeBy,
      bool toggleBold = false,
      bool toggleBullets = false,
      bool toggleHand = false,
      double? rotateBy}) {
    final targets = _formatTargets;
    if (targets.isEmpty) return;
    if (editingTextId == null) checkpoint();
    final hand = toggleHand ? !textInHand : null;
    for (final t in targets) {
      if (hand != null) t.hand = hand;
      if (sizeBy != null) t.fontSize = (t.fontSize + sizeBy).clamp(8.0, 96.0);
      if (toggleBold) t.bold = !t.bold;
      if (rotateBy != null) {
        t.rotation = (t.rotation + rotateBy) % 360;
        if (t.rotation.abs() < 0.5) t.rotation = 0;
      }
      if (toggleBullets) {
        final on = t.bullets;
        // One line at a time, so every word keeps its place in a recording.
        final lines = t.text.split('\n');
        for (final (i, l) in lines.indexed) {
          lines[i] = on
              ? (l.startsWith(TextBlock.bullet) ? l.substring(TextBlock.bullet.length) : l)
              : (l.isEmpty ? l : '${TextBlock.bullet}$l');
          t.retext(lines.join('\n'));
        }
        if (!on && t.text.isEmpty) t.text = TextBlock.bullet;
      }
    }
    changed();
  }

  /// Reads the selected handwriting (and any selected typed text) as text.
  Future<String> readSelection(Future<String> Function(List<Stroke>) recognize) async {
    final ink = page.strokes.where((s) => selection.contains(s.id) && s.tool.isInk).toList();
    final out = <String>[
      for (final t in page.texts)
        if (selection.contains(t.id)) t.text.replaceAll(TextBlock.bullet, '')
    ];
    for (final line in groupLines(ink)) {
      final t = (await recognize(line)).trim();
      if (t.isNotEmpty) out.add(t);
    }
    return out.join('\n');
  }

  /// Makes page [id] the current one again after waiting for something, in
  /// case you moved on meanwhile. False when the page is gone.
  bool _backTo(String id) {
    final i = indexOfPage(id);
    if (i < 0) return false;
    activatePage(i);
    return true;
  }

  /// Reads the selected handwriting and replaces it with a typed text box,
  /// one line of text per line of writing. Returns the text, or null if
  /// nothing could be read.
  Future<String?> convertSelectionToText(Future<String> Function(List<Stroke>) recognize) async {
    final from = page.id;
    final ink = page.strokes.where((s) => selection.contains(s.id) && s.tool.isInk).toList();
    if (ink.isEmpty) return null;
    final lines = <(String, Stroke?)>[];
    var box = ink.first.bounds;
    for (final s in ink) {
      box = box.expandToInclude(s.bounds);
    }
    for (final line in groupLines(ink)) {
      final t = (await recognize(line)).trim();
      if (t.isNotEmpty) lines.add((t, _firstRecorded(line)));
    }
    if (lines.isEmpty || !_backTo(from)) return null;
    final lineH = box.height / lines.length;
    final size = (lineH / 1.6).clamp(12.0, 64.0);
    checkpoint();
    final ids = ink.map((s) => s.id).toSet();
    page.strokes.removeWhere((s) => ids.contains(s.id));
    final t = TextBlock(
        x: box.left,
        y: box.top,
        width: math.max(box.width + 40, 120),
        text: lines.map((l) => l.$1).join('\n'),
        fontSize: size,
        color: ink.first.color);
    var at = 0;
    for (final (text, s) in lines) {
      if (s != null) t.audio.add(AudioSpan(at, at + text.length, s.audioId!, s.audioMs!));
      at += text.length + 1;
    }
    page.texts.add(t);
    selection = {t.id};
    changed();
    return t.text;
  }

  /// The earliest ink in [line] written during a recording: typed text made
  /// from handwriting still plays from there.
  static Stroke? _firstRecorded(List<Stroke> line) {
    Stroke? first;
    for (final s in line) {
      if (s.audioId != null && s.audioMs != null && s.audioMs! < (first?.audioMs ?? 1 << 62)) first = s;
    }
    return first;
  }

  /// Turns all the handwriting on this page into typed text, one text box
  /// per written line, each where the line was. Returns how many lines.
  Future<int> convertPageToText(Future<String> Function(List<Stroke>) recognize) async {
    final from = page.id;
    final ink = page.strokes.where((s) => s.tool.isInk).toList();
    if (ink.isEmpty) return 0;
    final made = <(List<Stroke>, String)>[];
    for (final line in groupLines(ink)) {
      final t = (await recognize(line)).trim();
      if (t.isNotEmpty) made.add((line, t));
    }
    if (made.isEmpty || !_backTo(from)) return 0;
    checkpoint();
    final ids = <String>{};
    for (final (line, text) in made) {
      var box = line.first.bounds;
      for (final s in line) {
        box = box.expandToInclude(s.bounds);
        ids.add(s.id);
      }
      final size = (box.height / 1.5).clamp(12.0, 64.0);
      final t = TextBlock(
          x: box.left,
          y: box.top,
          width: math.max(box.width + 40, 120),
          text: text,
          fontSize: size,
          color: line.first.color);
      if (_firstRecorded(line) case final s?) t.audio.add(AudioSpan(0, text.length, s.audioId!, s.audioMs!));
      page.texts.add(t);
    }
    page.strokes.removeWhere((s) => ids.contains(s.id));
    selection = {};
    changed();
    return made.length;
  }

  /// Adds a page after this one holding [lines] as typed text (a transcript).
  void addTextPage(String title, String text) {
    checkpointPages();
    final p = notebook.design.newPage()..title = title;
    p.texts.add(TextBlock(x: 70, y: 90, width: p.width - 140, text: text, fontSize: 17));
    notebook.pages.insert(pageIndex + 1, p);
    changed();
    goToPage(pageIndex + 1);
  }

  List<AudioSpan>? _audioBefore;

  void startTextEdit(TextBlock t) {
    _textBefore = t.text;
    _audioBefore = t.audio;
  }

  void updateText(String id, String text) {
    final t = page.texts.where((t) => t.id == id).firstOrNull;
    if (t == null) return;
    t.retext(text, audioId: recordingId, ms: recordingMs);
    // The text box shows what you type itself: nothing else needs redrawing
    // on every key, so the rest of the screen updates when you pause.
    rev++;
    _notifySoon();
    _scheduleSave();
  }

  /// Closes the editor. Empty boxes are removed; a changed box gets one undo step.
  void finishTextEdit() {
    final id = editingTextId;
    editingTextId = null;
    final t = page.texts.where((t) => t.id == id).firstOrNull;
    if (t != null) {
      if (t.text.trim().isEmpty) {
        page.texts.remove(t);
      } else if (_textBefore != null && _textBefore != t.text) {
        final now = page.toJson();
        t
          ..text = _textBefore!
          ..audio = _audioBefore ?? [];
        checkpoint();
        _replacePage(now);
      }
    }
    _textBefore = null;
    _audioBefore = null;
    changed();
  }

  // ---- pages -------------------------------------------------------------

  /// Makes page [i] the one tools act on (the canvas calls this on touch).
  void activatePage(int i) {
    if (i == pageIndex || i < 0 || i >= notebook.pages.length) return;
    if (editingTextId != null) finishTextEdit();
    pageIndex = i;
    selection = {};
  }

  void goToPage(int i) {
    if (i < 0 || i >= notebook.pages.length) return;
    activatePage(i);
    onJumpToPage?.call(i);
    notifyListeners();
  }

  void addPage({PaperStyle? paper}) {
    checkpointPages();
    final p = notebook.design.newPage();
    if (paper != null) p.paper = paper;
    notebook.pages.insert(pageIndex + 1, p);
    changed();
    goToPage(pageIndex + 1);
  }

  void insertPages(List<NotePage> pages) {
    if (pages.isEmpty) return;
    checkpointPages();
    notebook.pages.insertAll(pageIndex + 1, pages);
    changed();
    goToPage(pageIndex + 1);
  }

  void deletePage() {
    checkpointPages();
    if (notebook.pages.length == 1) {
      notebook.pages[0] = notebook.design.newPage();
    } else {
      notebook.pages.removeAt(pageIndex);
      pageIndex = pageIndex.clamp(0, notebook.pages.length - 1);
    }
    selection = {};
    changed();
  }

  void movePage(int from, int to) {
    final n = notebook.pages.length;
    if (from == to || from < 0 || to < 0 || from >= n || to >= n) return;
    checkpointPages();
    final p = notebook.pages.removeAt(from);
    notebook.pages.insert(to, p);
    pageIndex = to;
    changed();
  }

  void setPaper(PaperStyle p, {bool allPages = false}) {
    allPages ? checkpointPages() : checkpoint();
    for (final pg in allPages ? notebook.pages : [page]) {
      if (pg.images.isEmpty || allPages == false) pg.paper = p;
    }
    changed();
  }

  void setPaperColor(int color) {
    checkpoint();
    page.paperColor = color;
    changed();
  }

  /// Adds blank space at the bottom of the current page.
  void extendPage([double by = 600]) {
    checkpoint();
    page.height += by;
    changed();
  }

  // ---- revision tape -------------------------------------------------------

  Tape? tapeAt(Offset p) {
    for (final t in page.tapes.reversed) {
      if (t.rect.contains(p)) return t;
    }
    return null;
  }

  void dragTape(Offset a, Offset b) {
    liveTape = Rect.fromPoints(a, b);
    _tick();
  }

  /// Finishes a tape drag. Very thin drags become a tape the height of a line.
  void endTape() {
    var r = liveTape;
    liveTape = null;
    if (r == null) return;
    if (r.width < 24) {
      notifyListeners();
      return;
    }
    if (r.height < 30) r = Rect.fromCenter(center: r.center, width: r.width, height: 40);
    checkpoint();
    page.tapes.add(Tape(rect: r, color: tapeColor, pattern: tapePattern));
    changed();
  }

  int tapeColor = 0xFFFFC94D;

  /// Null: revision tape. Otherwise the decorative washi pattern.
  String? tapePattern;

  void setTapePattern(String? p) {
    tapePattern = p;
    notifyListeners();
  }

  void setTapeColor(int c) {
    tapeColor = c;
    notifyListeners();
  }

  void toggleTape(String id) {
    if (page.tapes.any((t) => t.id == id && t.decorative)) return;
    revealedTapes.contains(id) ? revealedTapes.remove(id) : revealedTapes.add(id);
    notifyListeners();
  }

  void deleteTape(String id) {
    checkpoint();
    page.tapes.removeWhere((t) => t.id == id);
    revealedTapes.remove(id);
    changed();
  }

  /// Reveals every tape on the page, or covers them all again.
  void setAllTapes(bool reveal) {
    for (final t in page.tapes) {
      reveal ? revealedTapes.add(t.id) : revealedTapes.remove(t.id);
    }
    notifyListeners();
  }

  // ---- stickers and pictures ------------------------------------------------

  /// Places a sticker centred at [at] on the current page.
  void addSticker(Sticker s, Offset at) {
    checkpoint();
    final b = s.bounds;
    s
      ..x = at.dx - b.width / 2
      ..y = at.dy - b.height / 2;
    page.stickers.add(s);
    tool = Tool.lasso;
    selection = {s.id};
    changed();
  }

  /// Places a picture on the current page (movable, resizable with the lasso).
  void addFreeImage(String file, double srcW, double srcH, Offset at) {
    checkpoint();
    final w = math.min(page.width * 0.6, srcW);
    final h = w * srcH / srcW;
    final img = ImageItem(file: file, x: at.dx - w / 2, y: at.dy - h / 2, width: w, height: h, locked: false);
    page.images.add(img);
    tool = Tool.lasso;
    selection = {img.id};
    changed();
  }

  // ---- laser pointer ----------------------------------------------------------

  void laserTo(Offset p) {
    laser.add((p, DateTime.now()));
    _laserTimer ??= Timer.periodic(const Duration(milliseconds: 40), (_) {
      final cutoff = DateTime.now().subtract(const Duration(milliseconds: 900));
      laser.removeWhere((e) => e.$2.isBefore(cutoff));
      if (laser.isEmpty) {
        _laserTimer?.cancel();
        _laserTimer = null;
      }
      _tick();
    });
    _tick();
  }

  // ---- page sidebar actions -----------------------------------------------------

  void toggleBookmark(int i) {
    checkpointPages();
    notebook.pages[i].bookmarked = !notebook.pages[i].bookmarked;
    changed();
  }

  void setPageTitle(int i, String? title) {
    checkpointPages();
    final t = title?.trim();
    notebook.pages[i].title = (t == null || t.isEmpty) ? null : t;
    changed();
  }

  void duplicatePageAt(int i) {
    checkpointPages();
    notebook.pages.insert(i + 1, notebook.pages[i].duplicate());
    changed();
    goToPage(i + 1);
  }

  void deletePageAt(int i) {
    activatePage(i);
    pageIndex = i;
    deletePage();
  }

  /// Where to find a page by id in this notebook (-1 if gone).
  int indexOfPage(String id) => notebook.pages.indexWhere((p) => p.id == id);

  // ---- audio ----------------------------------------------------------------

  void startRecordingStamp(String id) {
    recordingId = id;
    recordingStartedAt = DateTime.now();
    notifyListeners();
  }

  void stopRecordingStamp() {
    recordingId = null;
    recordingStartedAt = null;
    notifyListeners();
  }

  /// Adds a finished recording. It counts as an edit at once, so it is saved
  /// even when the notebook closes right now.
  void addRecording(Recording r) {
    notebook.recordings.add(r);
    _edits++;
  }

  /// How far into the running recording we are; null when not recording.
  int? get recordingMs =>
      recordingStartedAt == null ? null : DateTime.now().difference(recordingStartedAt!).inMilliseconds;

  /// Called as a recording plays. The page is only redrawn when the moment
  /// reaches other ink, so playback costs nothing while you write.
  void setReplay(String? id, int ms) {
    var redraw = id != replayId;
    if (id != null && !redraw && ms != replayMs) {
      final lo = math.min(ms, replayMs), hi = math.max(ms, replayMs);
      redraw = notebook.pages
          .any((p) => p.strokes.any((s) => s.audioId == id && (s.audioMs ?? 0) > lo && (s.audioMs ?? 0) <= hi));
    }
    replayMs = ms;
    replayId = id;
    if (redraw) inkChanged(save: false);
  }

  void setPlayingWord((String, Rect)? word) {
    if (word == playingWord) return;
    playingWord = word;
    inkChanged(save: false);
  }

  bool _hasRecording(String? id) => id != null && notebook.recordings.any((r) => r.id == id);

  /// The handwritten word at [p] on the active page, if it was written while
  /// recording: the ink nearest the tap plus the letters around it that were
  /// written in one go. Highlighting only counts where there is no writing.
  AudioMoment? inkMomentAt(Offset p) {
    Stroke? nearest(bool ink) {
      Stroke? best;
      var bestD = 40.0;
      for (final s in page.strokes) {
        if (s.tool.isInk != ink || !s.bounds.inflate(bestD).contains(p) || !_hasRecording(s.audioId)) continue;
        for (final pt in s.points) {
          final d = (pt.offset - p).distance;
          if (d < bestD) {
            bestD = d;
            best = s;
          }
        }
      }
      return best;
    }

    final s = nearest(true) ?? nearest(false);
    return s == null ? null : inkMoment(page, s);
  }

  /// The word [s] is part of, and when it was started.
  static AudioMoment inkMoment(NotePage page, Stroke s) {
    const pause = 4000; // a longer stop than this starts something new
    var box = s.bounds;
    var first = s.audioMs ?? 0, last = first;
    if (s.tool.isInk) {
      final near = [
        for (final o in page.strokes)
          if (o != s && o.tool.isInk && o.audioId == s.audioId && ((o.audioMs ?? 0) - first).abs() < 15000) o
      ];
      var grew = true;
      while (grew) {
        grew = false;
        // Letters sit closer together than words; about a third of the height
        // of the writing tells them apart.
        final gap = (box.height * 0.33).clamp(5.0, 22.0);
        final reach = Rect.fromLTRB(box.left - gap, box.top - gap / 2, box.right + gap, box.bottom + gap / 2);
        near.removeWhere((o) {
          final ms = o.audioMs ?? 0;
          if (ms < first - pause || ms > last + pause || !reach.overlaps(o.bounds)) return false;
          box = box.expandToInclude(o.bounds);
          first = math.min(first, ms);
          last = math.max(last, ms);
          return grew = true;
        });
      }
    }
    return AudioMoment(audioId: s.audioId!, ms: first, pageId: page.id, box: box);
  }

  /// What was being written [ms] into recording [id]: the last word started
  /// by then, unless that was a while ago.
  AudioMoment? writtenAt(String id, int ms) {
    Stroke? best;
    NotePage? on;
    for (final p in notebook.pages) {
      for (final s in p.strokes) {
        final at = s.audioMs ?? 0;
        if (s.audioId != id || !s.tool.isInk || at > ms || at < ms - 5000) continue;
        if (best == null || at >= best.audioMs!) {
          best = s;
          on = p;
        }
      }
    }
    return best == null ? null : inkMoment(on!, best);
  }

  /// The typed text at character [offset] of [t], if it was typed while
  /// recording. [box] is where it is on the page.
  AudioMoment? textMomentAt(TextBlock t, int offset, Rect Function(AudioSpan) box) {
    final a = t.audioAt(offset);
    if (a == null || !_hasRecording(a.audioId)) return null;
    return AudioMoment(audioId: a.audioId, ms: a.ms, pageId: page.id, box: box(a));
  }

  // ---- zoom writing window -------------------------------------------------------

  void toggleZoomWindow() {
    zoomBox = zoomBox == null ? Rect.fromLTWH(60, 140, page.width * 0.38, page.width * 0.38 * 0.25) : null;
    notifyListeners();
  }

  void moveZoomBox(Offset delta) {
    final b = zoomBox;
    if (b == null) return;
    final x = (b.left + delta.dx).clamp(0.0, page.width - b.width);
    final y = (b.top + delta.dy).clamp(0.0, page.height - b.height);
    zoomBox = Rect.fromLTWH(x, y, b.width, b.height);
    notifyListeners();
  }

  /// Moves the box on like a typewriter: right, then to the next line.
  void advanceZoomBox() {
    final b = zoomBox;
    if (b == null) return;
    if (b.right + b.width * 0.6 <= page.width - 30) {
      moveZoomBox(Offset(b.width * 0.6, 0));
    } else {
      zoomBox = Rect.fromLTWH(60, (b.top + b.height).clamp(0, page.height - b.height), b.width, b.height);
      notifyListeners();
    }
  }

  void scaleZoomBox(double f) {
    final b = zoomBox;
    if (b == null) return;
    final w = (b.width * f).clamp(120.0, page.width * 0.8);
    zoomBox = Rect.fromLTWH(b.left, b.top, w, w * 0.25);
    moveZoomBox(Offset.zero);
  }
}
