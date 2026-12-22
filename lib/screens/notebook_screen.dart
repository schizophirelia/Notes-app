import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../ai/claude.dart';
import '../ai/notebook_ai.dart';
import '../audio/audio_controller.dart';
import '../audio/audio_service.dart';
import '../audio/transcript_files.dart' show clockOf;
import '../canvas/notebook_controller.dart';
import '../canvas/page_canvas.dart';
import '../data/local_store.dart';
import '../export/page_renderer.dart';
import '../hand/handwriting.dart';
import '../import/importer.dart';
import '../models/models.dart';
import '../search/handwriting.dart';
import '../study/flashcards.dart';
import '../study/study_timer.dart';
import '../theme.dart';
import '../widgets/app_icons.dart';
import '../widgets/asset_image.dart' show onWebsite;
import '../widgets/designs.dart';
import '../widgets/tool_glyph.dart';
import 'ai_sheets.dart';
import 'audio_bar.dart';
import 'calc_sheet.dart';
import 'design_sheet.dart';
import 'hand_screen.dart';
import 'notebook_dialogs.dart';
import 'page_sidebar.dart';
import 'split_screen.dart';
import 'study_screen.dart';
import 'history_sheet.dart';
import 'sync_sheet.dart' show AutoSync;
import 'tool_panels.dart';
import '../errors.dart';

/// Makes the audio service; tests swap in a fake.
AudioService Function() audioServiceFactory = DeviceAudioService.new;

/// Makes the handwriting reader; null where ML Kit isn't available.
InkRecognizer? Function() inkRecognizerFactory =
    () => !kIsWeb && (Platform.isAndroid || Platform.isIOS) ? MlKitInkRecognizer() : null;

class NotebookScreen extends StatefulWidget {
  const NotebookScreen({
    super.key,
    required this.notebook,
    required this.store,
    this.initialPageId,
    this.onClose,
    this.compact = false,
  });
  final Notebook notebook;
  final LocalStore store;

  /// Open at this page (from a link).
  final String? initialPageId;

  /// In split screen: closes this side.
  final VoidCallback? onClose;

  /// Narrow layout (split screen): fewer buttons in the app bar.
  final bool compact;

  @override
  State<NotebookScreen> createState() => _NotebookScreenState();
}

class _NotebookScreenState extends State<NotebookScreen> with WidgetsBindingObserver {
  late final NotebookController c = NotebookController(widget.notebook, widget.store);
  late final StudyTimer _timer = StudyTimer(widget.notebook, onLogged: () => c.changed())
    ..onPhaseEnd = (breakStarts) {
      if (mounted) _toast(breakStarts ? 'Focus block done. Take a 5 minute break.' : 'Break over. Back to it!');
    };
  bool _timerOpen = false;

  // ---- Claude ----------------------------------------------------------------
  bool _askOpen = false, _aiBusy = false;
  late final NotebookAi _ai = NotebookAi(c, Claude(widget.store), _renderArea);

  Future<Uint8List?> _renderArea(NotePage p, Rect a, {double scale = 2.5}) async {
    final r = PageRenderer(_assets);
    try {
      return await r.renderArea(p, a, scale: scale);
    } finally {
      r.dispose();
    }
  }

  /// Runs one Claude job: asks for a key first if there is none, shows that
  /// Claude is working, and turns any problem into a short message.
  Future<void> _runAi(String working, Future<void> Function() job) async {
    if (_aiBusy) return;
    if (!await Claude.hasKey()) {
      if (mounted) await showClaudeSettings(context, widget.store);
      if (!await Claude.hasKey()) return;
    }
    if (!mounted) return;
    setState(() => _aiBusy = true);
    _toast(working);
    try {
      await job();
    } on AiError catch (e) {
      if (mounted) _toast(e.message);
    } catch (e) {
      if (mounted) _toast(couldnt('get an answer from Claude', e));
    } finally {
      if (mounted) setState(() => _aiBusy = false);
    }
  }

  void _aiSelection(String what) {
    switch (what) {
      case 'explain' || 'check' || 'solve':
        final mode = AskMode.values.byName(what);
        _runAi('Claude is looking at your selection…', () async {
          final (text, cost) = await _ai.ask(mode);
          if (!mounted) return;
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          await showAnswerSheet(context,
              title: mode.label, text: text, cost: cost, onAddToPage: () => _ai.addNote(text));
        });
      case 'math':
        _runAi('Typing up your maths…', () async {
          final cost = await _ai.selectionToMath();
          if (mounted) _toast('Typed it up (${formatCost(cost)}). Undo brings your ink back.');
        });
      case 'neat':
        _runAi('Neatening your handwriting…', () async {
          final cost = await _ai.neatenSelection();
          if (mounted) _toast('Rewritten neatly (${formatCost(cost)}). Undo brings your own writing back.');
        });
    }
  }

  void _aiQuick(String what) {
    switch (what) {
      case 'summary':
        _runAi('Claude is reading the page…', () async {
          final (text, cost) = await _ai.summarize();
          if (!mounted) return;
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          await showAnswerSheet(context,
              title: 'Summary', text: text, cost: cost, onAddToPage: () => _ai.addNote(text));
        });
      case 'cards':
        _runAi('Making flashcards from this page…', () async {
          final (n, cost) = await _ai.makeFlashcards();
          if (mounted) {
            _toast('Added $n flashcards after this page (${formatCost(cost)}). Study them with the cards button.');
          }
        });
      case 'quiz':
        _runAi('Writing a quiz on this page…', () async {
          final (qs, _) = await _ai.quiz();
          if (!mounted) return;
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          await Navigator.of(context)
              .push(MaterialPageRoute(builder: (_) => QuizScreen(title: c.notebook.title, questions: qs)));
        });
      case 'practice':
        _runAi('Writing practice questions…', () async {
          final (n, cost) = await _ai.practiceQuestions();
          if (mounted) {
            _toast('Added $n practice questions on a new page (${formatCost(cost)}). Tap the tape to check.');
          }
        });
      case 'space':
        _aiCommand('give me more space to write here');
    }
  }

  void _aiCommand(String request) => _runAi('Claude is on it…', () async {
        final (reply, cost) = await _ai.command(request);
        if (mounted) _toast('${reply.isEmpty ? 'Done.' : reply} (${formatCost(cost)})');
      });
  late final String _assets = widget.store.assetsDir(c.notebook.id).path;
  AudioController? _audioCtl; // made on first use, so the microphone plugin only starts if you record
  AudioController get _audio => _audioCtl ??= AudioController(c, audioServiceFactory(), _assets);
  bool get _recording => _audioCtl?.isRecording ?? false;

  /// The page in view. Only the page bar and the sidebar follow it, so
  /// scrolling from page to page doesn't rebuild the whole screen.
  final _visiblePage = ValueNotifier<int>(0);

  void _pageSeen(int i) {
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      // Found while laying out (a rotation, the split moved): tell it after.
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _visiblePage.value = i;
      });
    } else {
      _visiblePage.value = i;
    }
  }

  /// The study cards, worked out again only when the notebook changed.
  List<StudyCard> _deck = const [];
  int _deckRev = -1;
  List<StudyCard> get _cards {
    if (_deckRev != c.rev) {
      _deckRev = c.rev;
      _deck = buildDeck(c.notebook);
    }
    return _deck;
  }

  bool _sidebar = false;
  bool _audioOpen = false;

  void _showAudio(bool open) {
    if (!open) {
      // Nothing plays, and the pen always writes, once the controls are gone.
      _audioCtl?.pause();
      c.tapToPlay = false;
    }
    setState(() {
      _audioOpen = open;
      _heard = null;
    });
  }

  /// A recorded word that was tapped, and where: offers to play it.
  (AudioMoment, Offset)? _heard;
  Timer? _heardTimer;

  /// With the audio bar open a tapped word plays at once. Otherwise a small
  /// button comes up first, so a stray tap never makes noise in class.
  void _onAudioTap(AudioMoment m, Offset at) {
    if (_audioOpen) {
      _audio.playMoment(m);
      return;
    }
    _heardTimer?.cancel();
    setState(() => _heard = (m, at));
    _heardTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _heard = null);
    });
  }

  void _playHeard(AudioMoment m) {
    _heardTimer?.cancel();
    _showAudio(true);
    _audio.playMoment(m);
  }

  InkRecognizer? _recognizer;
  Timer? _indexTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    c.onSaveFailed = (e) {
      if (mounted) _toast('${couldnt('save your notes', e)} Notes keeps trying while this stays open.');
    };
    c
      ..loadPenPrefs()
      ..prepareSave();
    c.addListener(_scheduleIndex);
    final start = widget.initialPageId == null ? -1 : c.indexOfPage(widget.initialPageId!);
    if (start > 0) {
      c.pageIndex = start;
      _visiblePage.value = start;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) c.goToPage(start);
      });
    }
    c.onShapeSnapped = () => HapticFeedback.selectionClick();
    _loadFocus();
    _startActiveLog();
  }

  /// Leaving the app saves at once: Android may stop it any time after that.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) c.saveIfChanged();
  }

  /// Reads handwriting for search a few seconds after you stop writing.
  void _scheduleIndex() {
    _indexTimer?.cancel();
    _indexTimer = Timer(const Duration(seconds: 4), _indexNow);
  }

  Future<void> _indexNow() async {
    try {
      _recognizer ??= inkRecognizerFactory();
      final r = _recognizer;
      if (r == null || !mounted) return;
      if (await indexHandwriting(c.notebook, r) && mounted) await c.flush();
    } catch (_) {
      // No model yet (offline) or recognizer unavailable: try again later.
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  /// A small "Undo"/"Redo" pill after a two- or three-finger tap.
  String? _flashText;
  Timer? _flashTimer;
  void _flash(String text) {
    _flashTimer?.cancel();
    setState(() => _flashText = text);
    _flashTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _flashText = null);
    });
  }

  InkRecognizer? get _reader => _recognizer ??= inkRecognizerFactory();

  Future<void> _toText() async {
    final r = _reader;
    if (r == null) return _toast('Reading handwriting needs the Android or iPad app.');
    _toast('Reading your handwriting…');
    try {
      final t = await c.convertSelectionToText(r.recognize);
      if (mounted) {
        _toast(t == null ? 'Couldn\'t read any handwriting there.' : 'Converted to text. Undo brings the ink back.');
      }
    } catch (_) {
      if (mounted) _toast('Couldn\'t read it. The first time needs internet to download the reader.');
    }
  }

  /// Every line of handwriting on the page becomes typed text where it was.
  Future<void> _pageToText() async {
    final r = _reader;
    if (r == null) return _toast('Reading handwriting needs the Android or iPad app.');
    if (!c.page.strokes.any((s) => s.tool.isInk)) return _toast('There\'s no handwriting on this page.');
    _toast('Reading the whole page…');
    try {
      final n = await c.convertPageToText(r.recognize);
      if (mounted) {
        _toast(n == 0
            ? 'Couldn\'t read any handwriting on this page.'
            : 'Turned $n line${n == 1 ? '' : 's'} into text. Undo brings the ink back.');
      }
    } catch (_) {
      if (mounted) _toast('Couldn\'t read it. The first time needs internet to download the reader.');
    }
  }

  // ---- Study time --------------------------------------------------------------
  // Minutes you actually work in a notebook count towards your streak and
  // stats even without the timer: each minute with writing in it is logged.
  Timer? _activeTimer;
  int _lastRev = -1;

  void _startActiveLog() {
    _lastRev = c.rev;
    var minutes = 0;
    _activeTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      // Backups: during long sessions, copy to Drive every 10 minutes.
      if (++minutes % 10 == 0) c.saveIfChanged().then((_) => AutoSync.kick(widget.store));
      if (c.rev == _lastRev || _timer.running) return;
      final k = dayKey(DateTime.now());
      c.notebook.studyLog[k] = (c.notebook.studyLog[k] ?? 0) + 1;
      c.changed();
      _lastRev = c.rev;
    });
  }

  // ---- Focus mode: only the pen bar and the page -----------------------------
  bool _focus = false;

  Future<void> _loadFocus() async {
    final p = await widget.store.loadPrefs();
    if (!mounted || p['focusMode'] != true || widget.compact) return;
    setState(() => _focus = true);
    _applySystemBars();
  }

  void _toggleFocus() {
    setState(() => _focus = !_focus);
    _applySystemBars();
    widget.store.updatePrefs((p) => p['focusMode'] = _focus);
  }

  /// Focus also hides Android's status and navigation bars (swipe from the
  /// edge to peek at them).
  void _applySystemBars() {
    if (kIsWeb) return;
    SystemChrome.setEnabledSystemUIMode(_focus ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
  }

  Future<void> _snip() async {
    final ok = await c.snipSelection(_renderArea);
    if (mounted) {
      _toast(ok ? 'Snipped. Go to any page or notebook, pick the lasso and tap Paste.' : 'Select an area first.');
    }
  }

  Future<void> _lookUp() async {
    final r = _reader;
    var text = '';
    try {
      text = r == null ? '' : await c.readSelection(r.recognize);
    } catch (_) {}
    if (text.isEmpty) {
      text = c.page.texts.where((t) => c.selection.contains(t.id)).map((t) => t.text).join('\n');
    }
    if (!mounted) return;
    await showLookUpSheet(context, text);
  }

  Future<void> _openLink(PageLink l) async {
    if (l.notebookId == null || l.notebookId == c.notebook.id) {
      final i = c.indexOfPage(l.pageId);
      if (i >= 0) {
        c.goToPage(i);
      } else {
        _toast('That page was deleted.');
      }
      return;
    }
    await c.saveIfChanged();
    final nb = await _load(l.notebookId!);
    if (!mounted || nb == null) return;
    await Navigator.of(context).push(NotebookRoute<void>(
      builder: (_) => NotebookScreen(notebook: nb, store: widget.store, initialPageId: l.pageId),
    ));
    // A link back may have led to this same notebook and changed it.
    if (mounted) c.changed(save: false);
  }

  /// Another notebook to show. One that is already open further back is
  /// shared, not loaded a second time: two copies would overwrite each other.
  Future<Notebook?> _load(String id) async {
    if (NotebookController.live[id] case final open?) return open.notebook;
    try {
      final nb = await widget.store.loadNotebook(id);
      if (nb == null) _toast('That notebook was deleted.');
      return nb;
    } catch (e) {
      _toast(couldnt('open that notebook', e));
      return null;
    }
  }

  /// Somewhere sensible on the current page to drop a sticker or picture.
  Offset get _dropPoint => Offset(c.page.width / 2, math.min(c.page.height / 2, 500));

  Future<void> _study() async {
    final deck = _cards;
    final due = deck.where((k) => isDue(c.notebook, k)).length;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => StudyScreen(c: c, assetsDir: _assets, all: due == 0 && deck.isNotEmpty),
    ));
    if (!mounted) return;
    c.revealedTapes.clear();
    c.changed(save: false);
  }

  Future<void> _splitScreen() async {
    final metas =
        (await widget.store.listNotebooks()).where((m) => m.id != c.notebook.id && m.deletedAt == null).toList();
    if (!mounted) return;
    if (metas.isEmpty) return _toast('Make another notebook first.');
    final id = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Open side by side'),
        children: [
          for (final m in metas) SimpleDialogOption(onPressed: () => Navigator.pop(ctx, m.id), child: Text(m.title))
        ],
      ),
    );
    if (id == null) return;
    await c.saveIfChanged();
    final other = await _load(id);
    if (other == null || !mounted) return;
    await Navigator.of(context).pushReplacement(NotebookRoute<void>(
      builder: (_) => SplitScreen(store: widget.store, left: c.notebook, right: other),
    ));
  }

  Future<void> _more(String v) async {
    switch (v) {
      case 'export':
        await showExportDialog(context, c);
      case 'zoom':
        c.toggleZoomWindow();
      case 'ruler':
        c.toggleRuler();
      case 'shapes':
        c.toggleShapeSnap();
      case 'split':
        await _splitScreen();
      case 'audio':
        _showAudio(!_audioOpen);
      case 'timer':
        setState(() => _timerOpen = true);
      case 'study':
        await _study();
      case 'design':
        await _editDesign();
      case 'pageText':
        await _pageToText();
      case 'answers':
        await showDialog<void>(
          context: context,
          builder: (_) => Dialog(
            backgroundColor: Colors.transparent,
            elevation: 0,
            child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 420), child: AnswerKeysPanel(c: c)),
          ),
        );
      case 'history':
        await c.flush();
        if (!mounted) return;
        final copy = await showVersionHistory(context, widget.store, c.notebook);
        if (copy != null && mounted) {
          _toast('Restored "${copy.title}" next to this notebook. This one is unchanged.');
        }
      case 'focus':
        _toggleFocus();
      case 'view:scroll':
        c.setViewMode(ViewMode.scroll);
      case 'view:twoUp':
        c.setViewMode(ViewMode.twoUp);
      case 'view:book':
        c.setViewMode(ViewMode.book);
      case 'grid':
        final i = await Navigator.of(context)
            .push<int>(MaterialPageRoute(builder: (_) => PageGridScreen(c: c, assetsDir: _assets)));
        if (i != null && mounted) c.goToPage(i);
    }
  }

  Future<void> _insert(String what) async {
    final importer = Importer(widget.store);
    final id = c.notebook.id;
    try {
      switch (what) {
        case 'pdf':
          final picked = await Importer.pickPdfFile();
          if (picked == null || !mounted) return;
          final progress = ValueNotifier<String>('Opening…');
          showDialog<void>(
            context: context,
            barrierDismissible: false,
            builder: (_) => AlertDialog(
              title: Text('Adding "${picked.title}"'),
              content: Row(children: [
                const CircularProgressIndicator(),
                const SizedBox(width: 20),
                ValueListenableBuilder<String>(valueListenable: progress, builder: (_, v, __) => Text(v)),
              ]),
            ),
          );
          try {
            final pages =
                await importer.renderPdf(id, picked.path, onProgress: (d, t) => progress.value = 'Page $d of $t');
            c.insertPages(pages);
          } finally {
            if (mounted) Navigator.of(context).pop();
          }
        case 'space':
          final seen = c.viewRect.value;
          c.insertSpaceAt(seen == null ? c.page.height / 2 : seen.center.dy);
          _toast('Added room to write. Everything below moved down.');
        case 'scan':
          final pages = await importer.scanDocument(id);
          if (pages.isNotEmpty) c.insertPages(pages);
        case 'camera':
        case 'gallery':
          final page = await importer.pickPhoto(id, camera: what == 'camera');
          if (page != null) c.insertPages([page]);
        case 'layout':
          final p = await showLayoutPicker(context,
              title: 'New page', current: c.notebook.design.paper, paperColor: c.notebook.design.paperColor);
          if (p != null) c.addPage(paper: p);
        case 'template':
          final page = await pickTemplatePage(context, widget.store, id, pickPdf: Importer.pickPdfFile);
          if (page != null) c.insertPages([page]);
        case 'sticker':
          final s = await pickSticker(context);
          if (s != null) c.addSticker(s, _dropPoint);
        case 'picture':
          final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 2000, imageQuality: 88);
          if (x == null) return;
          final bytes = await x.readAsBytes();
          final size = await Importer.imageSize(bytes);
          final name = await widget.store.addAsset(id, bytes, x.path.toLowerCase().endsWith('.png') ? 'png' : 'jpg');
          c.addFreeImage(name, size.width, size.height, _dropPoint);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(couldnt('add that', e))));
      }
    }
  }

  Future<void> _editDesign() async {
    final nb = c.notebook;
    final img = nb.design.coverImage;
    final r = await DesignSheet.show(context,
        title: nb.title,
        design: nb.design,
        isNew: false,
        coverImageFile: img == null ? null : widget.store.assetFile(nb.id, img));
    if (r == null) return;
    nb
      ..title = r.title
      ..design = r.design;
    c.changed();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _indexTimer?.cancel();
    c.removeListener(_scheduleIndex);
    _audioCtl?.dispose();
    _recognizer?.dispose();
    _timer.dispose();
    _flashTimer?.cancel();
    _heardTimer?.cancel();
    _activeTimer?.cancel();
    if (_focus && !kIsWeb) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    c.dispose();
    _visiblePage.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final deck = _cards;
        final due = deck.where((k) => isDue(c.notebook, k)).length;
        final compact = widget.compact;
        return PopScope(
          onPopInvokedWithResult: (_, __) => c.saveIfChanged(),
          child: Scaffold(
            backgroundColor: context.pal.desk,
            appBar: _focus
                ? null
                : AppBar(
                    backgroundColor: context.pal.desk,
                    automaticallyImplyLeading: widget.onClose == null,
                    leading: widget.onClose == null
                        ? null
                        : IconButton(tooltip: 'Close this side', onPressed: widget.onClose, icon: Icon(AppIcons.close)),
                    titleSpacing: 0,
                    title: Row(children: [
                      IconButton(
                        tooltip: 'Pages',
                        isSelected: _sidebar,
                        onPressed: () => setState(() => _sidebar = !_sidebar),
                        icon: Icon(AppIcons.sidebar),
                        selectedIcon: Icon(AppIcons.filled(AppIcons.sidebar)),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(c.notebook.title,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: context.pal.text)),
                          Text(
                            '${c.notebook.pages.length} page${c.notebook.pages.length == 1 ? '' : 's'} · ${c.page.title ?? c.page.paper.label}',
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: context.pal.muted),
                          ),
                        ]),
                      ),
                    ]),
                    actions: [
                      IconButton(tooltip: 'Undo', onPressed: c.canUndo ? c.undo : null, icon: Icon(AppIcons.undo)),
                      IconButton(tooltip: 'Redo', onPressed: c.canRedo ? c.redo : null, icon: Icon(AppIcons.redo)),
                      const SizedBox(width: 4),
                      _PenOnlyToggle(c: c, compact: compact),
                      const SizedBox(width: 4),
                      ListenableBuilder(
                        listenable: _timer,
                        builder: (context, _) => _timer.running || _timerOpen
                            ? TextButton.icon(
                                onPressed: () => setState(() => _timerOpen = !_timerOpen),
                                icon: Icon(_timer.onBreak ? AppIcons.hourglass : AppIcons.timer, size: 20),
                                label: Text(_timer.label,
                                    style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
                              )
                            : const SizedBox.shrink(),
                      ),
                      if (_recording || _audioOpen)
                        IconButton(
                          tooltip: _recording ? 'Recording…' : 'Audio',
                          isSelected: true,
                          onPressed: () => _showAudio(!_audioOpen),
                          icon: Icon(_recording ? AppIcons.micOn : AppIcons.mic,
                              color: _recording ? context.pal.danger : null),
                        ),
                      if (deck.isNotEmpty && !compact)
                        IconButton(
                          tooltip: 'Study: $due due of ${deck.length}',
                          onPressed: _study,
                          icon: Badge(isLabelVisible: due > 0, label: Text('$due'), child: Icon(AppIcons.study)),
                        ),
                      if (!onWebsite)
                        IconButton(
                            tooltip: 'Ask Claude',
                            isSelected: _askOpen,
                            onPressed: () => setState(() => _askOpen = !_askOpen),
                            icon: Icon(AppIcons.claudeLine),
                            selectedIcon: Icon(AppIcons.claude, color: const Color(NotebookAi.claudeInk))),
                      _InsertMenu(onSelected: _insert),
                      _PageMenu(
                          c: c, onMore: _more, compact: compact, audioOpen: _audioOpen, due: due, cards: deck.length),
                      const SizedBox(width: 6),
                    ],
                  ),
            body: Row(children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                width: _sidebar ? 200 : 0,
                child: ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.topLeft,
                    minWidth: 200,
                    maxWidth: 200,
                    child: _sidebar
                        ? DecoratedBox(
                            decoration: BoxDecoration(border: Border(right: BorderSide(color: context.pal.border))),
                            child: ValueListenableBuilder<int>(
                              valueListenable: _visiblePage,
                              builder: (context, seen, _) => PageSidebar(
                                c: c,
                                assetsDir: _assets,
                                visiblePage: seen,
                                onClose: () => setState(() => _sidebar = false),
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
              ),
              Expanded(
                child: Stack(children: [
                  Positioned.fill(
                    child: DocumentCanvas(
                      c: c,
                      assetsDir: _assets,
                      topInset: 76,
                      bottomInset: c.zoomBox != null ? 380 : (_focus ? 24 : 96),
                      onVisiblePage: _pageSeen,
                      onOpenLink: _openLink,
                      onAudioTap: _onAudioTap,
                      onTapGesture: _flash,
                    ),
                  ),
                  Positioned.fill(
                      child: _FloatingTools(
                          c: c,
                          store: widget.store,
                          focus: _focus,
                          onFocus: widget.compact ? null : _toggleFocus,
                          actions: SelectionActions(
                            link: () => showLinkDialog(context, c),
                            toText: _toText,
                            snip: _snip,
                            lookUp: _lookUp,
                            ai: _aiSelection,
                            calculate: () => runCalculator(context, c),
                          ))),
                  if (_askOpen)
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: 84,
                      child: Center(
                        child: AskClaudeBar(
                          busy: _aiBusy,
                          onAsk: _aiCommand,
                          onQuick: _aiQuick,
                          onClose: () => setState(() => _askOpen = false),
                        ),
                      ),
                    ),
                  if (c.notebook.whiteboard)
                    Positioned(right: 16, bottom: 90, child: _Minimap(c: c, assetsDir: _assets)),
                  Positioned(
                    top: 0,
                    bottom: 0,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      child: Center(
                        child: AnimatedOpacity(
                          opacity: _flashText == null ? 0 : 1,
                          duration: const Duration(milliseconds: 160),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                            decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.72), borderRadius: BorderRadius.circular(22)),
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              Icon(_flashText == 'Redo' ? AppIcons.redo : AppIcons.undo, color: Colors.white, size: 18),
                              const SizedBox(width: 8),
                              Text(_flashText ?? '',
                                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                            ]),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (_timerOpen)
                    Positioned(
                      top: 72,
                      right: 16,
                      child: _TimerCard(t: _timer, onClose: () => setState(() => _timerOpen = false)),
                    ),
                  if (_heard case (final m, final at))
                    Positioned(
                      left: at.dx,
                      top: math.max(76, at.dy - 26),
                      child: FractionalTranslation(
                        translation: const Offset(-0.5, -1),
                        child: FilledButton.icon(
                          onPressed: () => _playHeard(m),
                          icon: Icon(AppIcons.headphones, size: 18),
                          label: Text('Play ${clockOf(m.ms)}'),
                        ),
                      ),
                    ),
                  if (_audioOpen || _recording)
                    Positioned(
                      top: 72,
                      left: 12,
                      right: 12,
                      child: Center(child: AudioBar(a: _audio, onClose: () => _showAudio(false))),
                    ),
                  if (c.zoomBox != null)
                    Positioned(left: 0, right: 0, bottom: 0, child: _ZoomPanel(c: c, assetsDir: _assets))
                  else if (!_focus)
                    Positioned(
                        bottom: 14,
                        left: 12,
                        right: 12,
                        child: Center(
                          child: ValueListenableBuilder<int>(
                            valueListenable: _visiblePage,
                            builder: (context, seen, _) => _PageBar(c: c, visible: seen),
                          ),
                        )),
                ]),
              ),
            ]),
          ),
        );
      },
    );
  }
}

/// The pen-only switch in the top bar. It says in words whether fingers
/// write, so it is never a mystery why a finger only scrolls.
class _PenOnlyToggle extends StatelessWidget {
  const _PenOnlyToggle({required this.c, this.compact = false});
  final NotebookController c;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final on = c.stylusOnly;
    final fg = on ? scheme.onPrimaryContainer : context.pal.body;
    return Tooltip(
      message: on ? 'Pen only: fingers scroll and zoom' : 'Fingers draw too',
      child: Material(
        color: on ? scheme.primaryContainer : Colors.transparent,
        shape: StadiumBorder(side: BorderSide(color: on ? Colors.transparent : context.pal.border)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: c.toggleStylusOnly,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: compact ? 9 : 12, vertical: 7),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(on ? AppIcons.stylusOnly : AppIcons.touchDraws, size: 18, color: fg),
              if (!compact) ...[
                const SizedBox(width: 6),
                Text(on ? 'Pen only' : 'Touch draws',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: fg)),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}

/// The zoom writing window docked at the bottom, with controls.
class _ZoomPanel extends StatelessWidget {
  const _ZoomPanel({required this.c, required this.assetsDir});
  final NotebookController c;
  final String assetsDir;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.pal.panel,
        border: Border(top: BorderSide(color: context.pal.border)),
        boxShadow: [
          BoxShadow(color: context.pal.shadow.withValues(alpha: 0.12), blurRadius: 16, offset: const Offset(0, -4))
        ],
      ),
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 8, 0),
            child: Row(children: [
              Icon(AppIcons.zoomWindow, size: 18, color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 8),
              const Text('Zoom writing', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(width: 8),
              Flexible(
                child: Text('Write in the strip; past the line it moves on.',
                    overflow: TextOverflow.ellipsis, style: TextStyle(color: context.pal.muted)),
              ),
              const Spacer(),
              IconButton(
                  tooltip: 'Move left',
                  onPressed: () => c.moveZoomBox(Offset(-c.zoomBox!.width * 0.5, 0)),
                  icon: Icon(AppIcons.back)),
              IconButton(
                  tooltip: 'Move up',
                  onPressed: () => c.moveZoomBox(Offset(0, -c.zoomBox!.height)),
                  icon: Icon(AppIcons.pageUp)),
              IconButton(
                  tooltip: 'Move down',
                  onPressed: () => c.moveZoomBox(Offset(0, c.zoomBox!.height)),
                  icon: Icon(AppIcons.pageDown)),
              IconButton(tooltip: 'Move right', onPressed: c.advanceZoomBox, icon: Icon(AppIcons.next)),
              IconButton(
                  tooltip: 'Smaller box (more zoom)',
                  onPressed: () => c.scaleZoomBox(0.8),
                  icon: Icon(AppIcons.zoomWindow)),
              IconButton(
                  tooltip: 'Bigger box (less zoom)',
                  onPressed: () => c.scaleZoomBox(1.25),
                  icon: Icon(AppIcons.fitWidth)),
              IconButton(tooltip: 'Close zoom writing', onPressed: c.toggleZoomWindow, icon: Icon(AppIcons.close)),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Container(
              decoration: BoxDecoration(
                  border: Border.all(color: Theme.of(context).colorScheme.primary, width: 2),
                  borderRadius: BorderRadius.circular(6)),
              clipBehavior: Clip.antiAlias,
              child: ZoomWindow(c: c, assetsDir: assetsDir),
            ),
          ),
        ]),
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    required this.kind,
    this.ink,
    required this.tip,
    required this.selected,
    required this.onTap,
    this.onLongPress,
    this.small = false,
    this.badge,
    this.hasPanel = false,
  });
  final GlyphKind kind;
  final Color? ink;
  final bool small;

  /// Pen width shown as a dot on saved pens.
  final double? badge;
  final String tip;
  final bool selected;

  /// A little caret under the selected tool: tap again for its settings.
  final bool hasPanel;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tip,
      triggerMode: TooltipTriggerMode.manual,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(14),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          width: small ? 38 : 44,
          height: 44,
          margin: const EdgeInsets.symmetric(horizontal: 1),
          decoration: BoxDecoration(
            color: selected ? scheme.primaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
          ),
          alignment: Alignment.center,
          child: Stack(alignment: Alignment.center, clipBehavior: Clip.none, children: [
            AnimatedSlide(
              duration: const Duration(milliseconds: 160),
              offset: Offset(0, selected ? -0.08 : 0),
              child: ToolGlyph(kind,
                  ink: ink, size: small ? 22 : 26, line: selected ? scheme.onPrimaryContainer : context.pal.body),
            ),
            if (badge != null)
              Positioned(
                right: 3,
                bottom: 3,
                child: Container(
                  width: (badge! / (kind == GlyphKind.highlighter ? 4 : 1.2)).clamp(3, 8).toDouble(),
                  height: (badge! / (kind == GlyphKind.highlighter ? 4 : 1.2)).clamp(3, 8).toDouble(),
                  decoration:
                      BoxDecoration(color: ink, shape: BoxShape.circle, border: Border.all(color: Colors.white)),
                ),
              ),
            if (selected && hasPanel)
              Positioned(
                bottom: -1,
                child: Icon(AppIcons.caretDown, size: 10, color: scheme.onPrimaryContainer.withValues(alpha: 0.7)),
              ),
          ]),
        ),
      ),
    );
  }
}

/// What the lasso's "More" menu can do, wired up by the notebook screen.
class SelectionActions {
  const SelectionActions(
      {required this.link,
      required this.toText,
      required this.snip,
      required this.lookUp,
      required this.ai,
      required this.calculate});
  final VoidCallback link, toText, snip, lookUp;

  /// The on-tablet calculator on the circled maths.
  final VoidCallback calculate;

  /// Claude on the selection: explain, check, solve, math, neat.
  final ValueChanged<String> ai;
}

PopupMenuItem<String> _menu(String v, IconData icon, String label) =>
    PopupMenuItem(value: v, child: Row(children: [Icon(icon, size: 20), const SizedBox(width: 12), Text(label)]));

class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.c,
    this.onCollapse,
    this.onDrag,
    this.onDragEnd,
    this.actions,
    this.focus = false,
    this.onFocus,
  });
  final NotebookController c;
  final VoidCallback? onCollapse;
  final GestureDragUpdateCallback? onDrag;
  final GestureDragEndCallback? onDragEnd;
  final SelectionActions? actions;

  /// Focus mode hides the top and bottom bars; the toolbar then carries undo,
  /// redo and the way back out.
  final bool focus;
  final VoidCallback? onFocus;
  VoidCallback? get onLink => actions?.link;

  Future<void> _moveTo(BuildContext context) async {
    final i = await pickPage(context, c.notebook, title: 'Move selection to…', exclude: c.pageIndex);
    if (i != null) c.moveSelectionToPage(i);
  }

  /// The settings pop-up for a tool, if it has one.
  WidgetBuilder? _panelFor(Tool t) => switch (t) {
        Tool.pen => (_) => PenPanel(c: c),
        Tool.highlighter => (_) => HighlighterPanel(c: c),
        Tool.eraser => (_) => EraserPanel(c: c),
        Tool.tape => (_) => TapePanel(c: c),
        _ => null,
      };

  @override
  Widget build(BuildContext context) {
    final hl = c.tool == Tool.highlighter;
    final hasSel = c.selection.isNotEmpty;
    final quick = hl ? c.recentHighlighterColors : c.recentPenColors;
    final current = hl ? c.highlighterColor : c.penColor;
    final showQuick = c.tool == Tool.pen || hl || c.tool == Tool.text;

    Widget sep() => const _Sep();
    Widget action(IconData icon, String tip, VoidCallback? onTap) =>
        IconButton(tooltip: tip, onPressed: onTap, visualDensity: VisualDensity.compact, icon: Icon(icon, size: 20));

    Widget tool(Tool t, GlyphKind kind, String tip, {Color? ink}) {
      final panel = _panelFor(t);
      return Builder(
        builder: (ctx) => _ToolButton(
          kind: kind,
          ink: ink,
          tip: tip,
          selected: c.tool == t,
          hasPanel: panel != null,
          onTap: () {
            if (c.tool == t && panel != null) {
              showToolPanel(ctx, panel);
            } else {
              c.setTool(t);
            }
          },
          onLongPress: panel == null
              ? null
              : () {
                  c.setTool(t);
                  showToolPanel(ctx, panel);
                },
        ),
      );
    }

    final items = <Widget>[
      if (onDrag != null)
        Tooltip(
          message: 'Drag to move',
          child: GestureDetector(
            onPanUpdate: onDrag,
            onPanEnd: onDragEnd,
            child: MouseRegion(
              cursor: SystemMouseCursors.grab,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                child: Icon(AppIcons.dragGrip, color: context.pal.faint),
              ),
            ),
          ),
        ),
      tool(Tool.pen, glyphForPen(c.penStyle), 'Pen', ink: Color(c.penColor)),
      tool(Tool.highlighter, GlyphKind.highlighter, 'Highlighter', ink: Color(c.highlighterColor)),
      tool(Tool.eraser, GlyphKind.eraser, 'Eraser'),
      tool(Tool.lasso, GlyphKind.lasso, 'Lasso select'),
      tool(Tool.text, GlyphKind.text, 'Type text'),
      tool(Tool.tape, GlyphKind.tape, 'Revision tape', ink: Color(c.tapeColor)),
      tool(Tool.laser, GlyphKind.laser, 'Laser pointer'),
      if (c.presets.isNotEmpty) ...[
        sep(),
        for (final p in c.presets)
          _ToolButton(
            kind: p.highlighter ? GlyphKind.highlighter : glyphForPen(p.style),
            ink: Color(p.color),
            tip: 'Saved pen (hold to remove)',
            selected: c.currentPen == p && (c.tool == Tool.pen || c.tool == Tool.highlighter),
            onTap: () => c.usePreset(p),
            onLongPress: () => c.removePreset(p),
            small: true,
            badge: p.width,
          ),
      ],
      if (showQuick && !hasSel) ...[
        sep(),
        for (final col in quick)
          Tooltip(
            message: 'Quick colour',
            triggerMode: TooltipTriggerMode.manual,
            child: GestureDetector(
              onTap: () => c.setColor(col),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                margin: const EdgeInsets.symmetric(horizontal: 3),
                width: 32,
                height: 32,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                      color: col == current ? Theme.of(context).colorScheme.primary : Colors.transparent, width: 2.5),
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Color(col | 0xFF000000).withValues(alpha: hl ? 0.6 : 1),
                    shape: BoxShape.circle,
                    border: Border.all(color: context.pal.border),
                  ),
                ),
              ),
            ),
          ),
        if (c.tool != Tool.text)
          Builder(
            builder: (ctx) => action(
                AppIcons.colour,
                hl ? 'More highlighter colours and sizes' : 'More colours and sizes',
                () => showToolPanel(ctx, _panelFor(c.tool)!)),
          ),
      ],
      if (c.tool == Tool.lasso && !hasSel && c.clipboard != null) ...[
        sep(),
        TextButton.icon(onPressed: c.paste, icon: Icon(AppIcons.paste, size: 18), label: const Text('Paste')),
      ],
      if (c.canFormatText) ...[
        sep(),
        action(AppIcons.minus, 'Smaller text', () => c.formatText(sizeBy: -2)),
        Text('${(c.editingText ?? c.page.texts.firstWhere((t) => c.selection.contains(t.id))).fontSize.round()}',
            style: const TextStyle(fontWeight: FontWeight.w700, fontFeatures: [FontFeature.tabularFigures()])),
        action(AppIcons.add, 'Bigger text', () => c.formatText(sizeBy: 2)),
        IconButton(
            tooltip: 'Bold',
            isSelected: (c.editingText?.bold ?? false),
            visualDensity: VisualDensity.compact,
            onPressed: () => c.formatText(toggleBold: true),
            icon: Icon(AppIcons.bold, size: 20)),
        if (handwriting.ready || !onWebsite)
          IconButton(
              tooltip: 'My handwriting',
              isSelected: handwriting.ready && c.textInHand,
              visualDensity: VisualDensity.compact,
              onPressed: () async {
                if (!handwriting.ready) {
                  await openHandScreen(context, c.store);
                  if (!handwriting.ready || !c.canFormatText || c.textInHand) return;
                }
                c.formatText(toggleHand: true);
              },
              icon: Icon(AppIcons.logo,
                  size: 20, color: handwriting.ready && c.textInHand ? Theme.of(context).colorScheme.primary : null)),
        IconButton(
            tooltip: 'Bullet points',
            isSelected: (c.editingText?.bullets ?? false),
            visualDensity: VisualDensity.compact,
            onPressed: () => c.formatText(toggleBullets: true),
            icon: Icon(AppIcons.bullets, size: 20)),
        action(AppIcons.rotate, 'Rotate 15°', () => c.formatText(rotateBy: 15)),
      ],
      sep(),
      if (c.hasAnswers) _AnswersButton(c: c),
      if (focus) ...[
        action(AppIcons.undo, 'Undo', c.canUndo ? c.undo : null),
        action(AppIcons.redo, 'Redo', c.canRedo ? c.redo : null),
      ],
      if (onFocus != null)
        IconButton(
          tooltip: focus ? 'Show the top and bottom bars' : 'Focus: hide the top and bottom bars',
          isSelected: focus,
          visualDensity: VisualDensity.compact,
          onPressed: onFocus,
          icon: Icon(focus ? AppIcons.unfocus : AppIcons.focus, size: 20),
        ),
      if (onCollapse != null)
        IconButton(
          tooltip: 'Collapse toolbar',
          visualDensity: VisualDensity.compact,
          onPressed: onCollapse,
          icon: Icon(AppIcons.collapse, size: 20),
        ),
      if (hasSel) ...[
        const _RowBreak(),
        sep(),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Text('${c.selection.length} selected', style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
        action(AppIcons.copy, 'Copy', c.copySelection),
        action(AppIcons.cut, 'Cut', c.cutSelection),
        action(AppIcons.duplicate, 'Duplicate', c.duplicateSelection),
        action(AppIcons.delete, 'Delete selection', c.deleteSelection),
        if (actions != null && !onWebsite)
          TextButton.icon(
            onPressed: actions!.toText,
            icon: Icon(AppIcons.typed, size: 18),
            label: const Text('To text'),
          ),
        if (actions != null && !onWebsite)
          TextButton.icon(
            key: const ValueKey('calculate'),
            onPressed: actions!.calculate,
            icon: Icon(AppIcons.calculator, size: 18),
            label: const Text('Calculate'),
          ),
        Builder(
          builder: (ctx) => action(
              AppIcons.colour, 'Colour, pen type and thickness', () => showToolPanel(ctx, (_) => SelectionPanel(c: c))),
        ),
        PopupMenuButton<String>(
          tooltip: 'More for selection',
          icon: Icon(AppIcons.more, size: 20),
          onSelected: (v) => switch (v) {
            'move' => _moveTo(context),
            'link' => onLink?.call(),
            'snip' => actions?.snip(),
            'look' => actions?.lookUp(),
            final String a when a.startsWith('ai:') => actions?.ai(a.substring(3)),
            _ => null,
          },
          itemBuilder: (_) => [
            if (!onWebsite) ...[
              _menu('ai:explain', AppIcons.explain, 'Claude: explain this'),
              _menu('ai:check', AppIcons.checkWork, 'Claude: check my work'),
              _menu('ai:solve', AppIcons.solve, 'Claude: solve with steps'),
              _menu('ai:math', AppIcons.solve, 'Claude: handwriting to typed maths'),
              _menu('ai:neat', AppIcons.neaten, 'Claude: rewrite in neat script'),
              const PopupMenuDivider(),
              _menu('look', AppIcons.translate, 'Translate or look up'),
            ],
            _menu('snip', AppIcons.snip, 'Snip as picture'),
            _menu('move', AppIcons.moveTo, 'Move to page…'),
            if (onLink != null) _menu('link', AppIcons.link, 'Link to a page…'),
          ],
        ),
        action(AppIcons.close, 'Clear selection', c.clearSelection),
      ],
    ];
    return LayoutBuilder(builder: (context, box) {
      Widget row(List<Widget> ws) => SingleChildScrollView(
          scrollDirection: Axis.horizontal, child: Row(mainAxisSize: MainAxisSize.min, children: ws));
      final cut = items.indexWhere((w) => w is _RowBreak);
      // The selection actions go on a second row so nothing hides off the
      // edge. Only very wide screens fit everything on one row.
      if (box.maxWidth >= 1500 || cut < 0) {
        return FloatingBar(
            child: row([
          for (final w in items)
            if (w is! _RowBreak) w
        ]));
      }
      var second = items.sublist(cut + 1);
      if (second.isNotEmpty && second.first is _Sep) second = second.sublist(1);
      return FloatingBar(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          row(items.sublist(0, cut)),
          if (second.isNotEmpty) row(second),
        ]),
      );
    });
  }
}

class _Sep extends StatelessWidget {
  const _Sep();
  @override
  Widget build(BuildContext context) =>
      Container(width: 1, height: 26, margin: const EdgeInsets.symmetric(horizontal: 8), color: context.pal.border);
}

class _RowBreak extends StatelessWidget {
  const _RowBreak();
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// The pen toolbar, floating over the page. It can be dragged anywhere and
/// collapsed into a small ball holding just the pen and eraser; both the
/// state and the position are remembered.
class _FloatingTools extends StatefulWidget {
  const _FloatingTools({required this.c, required this.store, this.actions, this.focus = false, this.onFocus});
  final NotebookController c;
  final LocalStore store;
  final SelectionActions? actions;
  final bool focus;
  final VoidCallback? onFocus;

  @override
  State<_FloatingTools> createState() => _FloatingToolsState();
}

class _FloatingToolsState extends State<_FloatingTools> {
  bool _collapsed = false;
  Offset? _barPos, _ballPos; // top-left, in this widget's coordinates; null = default spot
  final _barKey = GlobalKey(), _ballKey = GlobalKey();
  final Map<GlobalKey, Size> _measured = {};
  Size _area = Size.zero;

  @override
  void initState() {
    super.initState();
    widget.store.loadPrefs().then((p) {
      if (!mounted) return;
      Offset? read(String k) {
        final v = p[k];
        return v is List && v.length == 2 ? Offset((v[0] as num).toDouble(), (v[1] as num).toDouble()) : null;
      }

      setState(() {
        _collapsed = p['toolsCollapsed'] as bool? ?? false;
        _barPos = read('toolbarPos');
        _ballPos = read('toolballPos');
      });
    });
  }

  Future<void> _save() async {
    await widget.store.updatePrefs((p) {
      p['toolsCollapsed'] = _collapsed;
      if (_barPos != null) p['toolbarPos'] = [_barPos!.dx, _barPos!.dy];
      if (_ballPos != null) p['toolballPos'] = [_ballPos!.dx, _ballPos!.dy];
    });
  }

  Size _sizeOf(GlobalKey k, Size fallback) => (k.currentContext?.findRenderObject() as RenderBox?)?.size ?? fallback;

  Offset _clampPos(Offset p, Size child) => Offset(
        p.dx.clamp(8.0, math.max(8.0, _area.width - child.width - 8)),
        p.dy.clamp(8.0, math.max(8.0, _area.height - child.height - 8)),
      );

  Offset _defaultBar(Size s) => Offset((_area.width - s.width) / 2, 10);
  Offset _defaultBall(Size s) => Offset(_area.width - s.width - 16, _area.height * 0.32);

  void _dragBar(DragUpdateDetails d) {
    final s = _sizeOf(_barKey, const Size(600, 48));
    setState(() => _barPos = _clampPos((_barPos ?? _defaultBar(s)) + d.delta, s));
  }

  void _dragBall(DragUpdateDetails d) {
    final s = _sizeOf(_ballKey, const Size(60, 160));
    setState(() => _ballPos = _clampPos((_ballPos ?? _defaultBall(s)) + d.delta, s));
  }

  void _toggle() {
    setState(() => _collapsed = !_collapsed);
    _save();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    return LayoutBuilder(builder: (context, box) {
      _area = box.biggest;
      final Widget child;
      final Offset pos;
      if (_collapsed) {
        final s = _sizeOf(_ballKey, const Size(60, 160));
        pos = _clampPos(_ballPos ?? _defaultBall(s), s);
        child = _ToolBall(
          key: _ballKey,
          c: c,
          focus: widget.focus,
          onFocus: widget.onFocus,
          onExpand: _toggle,
          onDrag: _dragBall,
          onDragEnd: (_) => _save(),
        );
      } else {
        final s = _sizeOf(_barKey, const Size(600, 48));
        pos = _clampPos(_barPos ?? _defaultBar(s), s);
        child = ConstrainedBox(
          key: _barKey,
          constraints: BoxConstraints(maxWidth: math.max(200, _area.width - 16)),
          child: _Toolbar(
            c: c,
            onCollapse: _toggle,
            onDrag: _dragBar,
            onDragEnd: (_) => _save(),
            actions: widget.actions,
            focus: widget.focus,
            onFocus: widget.onFocus,
          ),
        );
      }
      // Positions use last frame's measured size; re-run once the real size is known.
      final key = _collapsed ? _ballKey : _barKey;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final size = _sizeOf(key, Size.zero);
        if (size != _measured[key]) setState(() => _measured[key] = size);
      });
      return Stack(children: [
        Positioned(
          left: pos.dx,
          top: pos.dy,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            transitionBuilder: (w, a) => ScaleTransition(scale: a, child: FadeTransition(opacity: a, child: w)),
            child: KeyedSubtree(key: ValueKey(_collapsed), child: child),
          ),
        ),
      ]);
    });
  }
}

/// Collapsed toolbar: a small floating capsule with pen and eraser.
class _ToolBall extends StatelessWidget {
  const _ToolBall({
    super.key,
    required this.c,
    required this.onExpand,
    required this.onDrag,
    required this.onDragEnd,
    this.focus = false,
    this.onFocus,
  });
  final NotebookController c;
  final bool focus;
  final VoidCallback? onFocus;
  final VoidCallback onExpand;
  final GestureDragUpdateCallback onDrag;
  final GestureDragEndCallback onDragEnd;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget btn(Tool t, GlyphKind kind, String tip, {Color? ink, WidgetBuilder? panel}) {
      final sel = c.tool == t;
      return Tooltip(
        message: tip,
        triggerMode: TooltipTriggerMode.manual,
        child: Builder(
          builder: (ctx) => InkWell(
            customBorder: const CircleBorder(),
            onTap: () => sel && panel != null ? showToolPanel(ctx, panel) : c.setTool(t),
            onLongPress: panel == null
                ? null
                : () {
                    c.setTool(t);
                    showToolPanel(ctx, panel);
                  },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              width: 46,
              height: 46,
              decoration:
                  BoxDecoration(color: sel ? scheme.primaryContainer : Colors.transparent, shape: BoxShape.circle),
              alignment: Alignment.center,
              child: ToolGlyph(kind, ink: ink, size: 27, line: sel ? scheme.onPrimaryContainer : context.pal.body),
            ),
          ),
        ),
      );
    }

    return GestureDetector(
      onPanUpdate: onDrag,
      onPanEnd: onDragEnd,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: context.pal.panel,
          borderRadius: BorderRadius.circular(30),
          border: Border.all(color: context.pal.border),
          boxShadow: const [
            BoxShadow(color: Color(0x261F2430), blurRadius: 20, offset: Offset(0, 8)),
            BoxShadow(color: Color(0x0D1F2430), blurRadius: 3, offset: Offset(0, 1)),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            btn(Tool.pen, glyphForPen(c.penStyle), 'Pen', ink: Color(c.penColor), panel: (_) => PenPanel(c: c)),
            const SizedBox(height: 4),
            btn(Tool.highlighter, GlyphKind.highlighter, 'Highlighter',
                ink: Color(c.highlighterColor), panel: (_) => HighlighterPanel(c: c)),
            const SizedBox(height: 4),
            btn(Tool.eraser, GlyphKind.eraser, 'Eraser', panel: (_) => EraserPanel(c: c)),
            if (focus) ...[
              const SizedBox(height: 4),
              Tooltip(
                message: 'Undo',
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: c.canUndo ? c.undo : null,
                  child: SizedBox(
                      width: 46,
                      height: 40,
                      child: Icon(AppIcons.undo, size: 20, color: c.canUndo ? context.pal.body : context.pal.faint)),
                ),
              ),
              Tooltip(
                message: 'Show the top and bottom bars',
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: onFocus,
                  child:
                      SizedBox(width: 46, height: 40, child: Icon(AppIcons.unfocus, size: 20, color: context.pal.body)),
                ),
              ),
            ],
            const SizedBox(height: 2),
            Tooltip(
              message: 'Expand toolbar',
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: onExpand,
                child: SizedBox(
                  width: 46,
                  height: 30,
                  child: Icon(AppIcons.expand, size: 17, color: context.pal.faint),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

class _PageBar extends StatelessWidget {
  const _PageBar({required this.c, required this.visible});
  final NotebookController c;
  final int visible;

  @override
  Widget build(BuildContext context) {
    final n = c.notebook.pages.length;
    final v = visible.clamp(0, n - 1);
    return FloatingBar(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(tooltip: 'Fit width', onPressed: () => c.onFitWidth?.call(), icon: Icon(AppIcons.fitWidth)),
        IconButton(
          tooltip: 'Previous page',
          onPressed: v > 0 ? () => c.goToPage(v - 1) : null,
          icon: Icon(AppIcons.pageUp),
        ),
        Text('Page ${v + 1} of $n',
            style: const TextStyle(fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()])),
        IconButton(
          tooltip: 'Next page',
          onPressed: v < n - 1 ? () => c.goToPage(v + 1) : null,
          icon: Icon(AppIcons.pageDown),
        ),
        if (n > 2)
          SizedBox(
            width: 200,
            child: Slider(
              value: v.toDouble(),
              max: (n - 1).toDouble(),
              divisions: n - 1,
              label: 'Page ${v + 1}',
              onChanged: (x) => c.goToPage(x.round()),
            ),
          ),
        Container(width: 1, height: 26, margin: const EdgeInsets.symmetric(horizontal: 6), color: context.pal.border),
        TextButton.icon(
            onPressed: () => c.extendPage(), icon: Icon(AppIcons.moreSpace), label: const Text('More space')),
        FilledButton.tonalIcon(
          onPressed: c.addPage,
          icon: Icon(AppIcons.add),
          label: const Text('New page'),
        ),
        const SizedBox(width: 4),
      ]),
    );
  }
}

class _InsertMenu extends StatelessWidget {
  const _InsertMenu({required this.onSelected});
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: 'Add pages, stickers and pictures',
      icon: Icon(AppIcons.insert),
      onSelected: onSelected,
      itemBuilder: (_) => [
        PopupMenuItem(
            value: 'layout',
            child: ListTile(leading: Icon(AppIcons.layout), title: const Text('New page with layout…'))),
        const PopupMenuDivider(),
        PopupMenuItem(value: 'pdf', child: ListTile(leading: Icon(AppIcons.pdf), title: const Text('PDF pages'))),
        if (!onWebsite)
          PopupMenuItem(
              value: 'camera',
              child: ListTile(leading: Icon(AppIcons.camera), title: const Text('Photo of a worksheet'))),
        if (!onWebsite)
          PopupMenuItem(
              value: 'scan',
              child:
                  ListTile(leading: Icon(AppIcons.scan), title: const Text('Scan document (crops and straightens)'))),
        PopupMenuItem(
            value: 'gallery', child: ListTile(leading: Icon(AppIcons.photo), title: const Text('Page from a picture'))),
        if (!onWebsite)
          PopupMenuItem(
              value: 'template',
              child: ListTile(leading: Icon(AppIcons.template), title: const Text('Page from my templates…'))),
        PopupMenuItem(
            value: 'space',
            child: ListTile(
                leading: Icon(AppIcons.minus), title: const Text('Room to write here (pushes the rest down)'))),
        const PopupMenuDivider(),
        PopupMenuItem(
            value: 'sticker',
            child: ListTile(leading: Icon(AppIcons.sticker), title: const Text('Sticker on this page'))),
        PopupMenuItem(
            value: 'picture',
            child: ListTile(leading: Icon(AppIcons.photo), title: const Text('Picture on this page'))),
      ],
    );
  }
}

class _PageMenu extends StatelessWidget {
  const _PageMenu(
      {required this.c,
      required this.onMore,
      this.compact = false,
      this.audioOpen = false,
      this.due = 0,
      this.cards = 0});
  final NotebookController c;
  final ValueChanged<String> onMore;
  final bool compact, audioOpen;
  final int due, cards;

  static const paperColors = [
    (0xFFFFFFFF, 'White'),
    (0xFFFBF6E9, 'Cream'),
    (0xFFF1F4F8, 'Cool gray'),
    (0xFFEFF6EC, 'Soft green'),
    (0xFF23262D, 'Charcoal'),
    (0xFF1C2A3A, 'Navy'),
  ];

  Future<void> _page(BuildContext context, String v) async {
    final i = c.pageIndex;
    switch (v) {
      case 'title':
        final t = await askText(context, title: 'Page title', initial: c.page.title, hint: 'Shown in the outline');
        if (t != null) c.setPageTitle(i, t);
      case 'bookmark':
        c.toggleBookmark(i);
      case 'layout':
        final p = await showLayoutPicker(context,
            title: 'Layout for page ${i + 1}', current: c.page.paper, paperColor: c.page.paperColor);
        if (p != null) c.setPaper(p);
      case 'up':
        c.movePage(i, i - 1);
        c.goToPage(i - 1);
      case 'down':
        c.movePage(i, i + 1);
        c.goToPage(i + 1);
      case 'delete':
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Delete page ${i + 1}?'),
            content: const Text('You can undo this.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
            ],
          ),
        );
        if (ok == true) c.deletePage();
    }
  }

  @override
  Widget build(BuildContext context) {
    final i = c.pageIndex, n = c.notebook.pages.length;
    return MenuAnchor(
      style: _menuStyle,
      menuChildren: [
        _item('Study flashcards', AppIcons.study, () => onMore('study'),
            trailing: due > 0 ? Badge(label: Text('$due due')) : (cards > 0 ? Text('$cards') : null)),
        _item('Study timer', AppIcons.timer, () => onMore('timer')),
        if (!onWebsite || c.notebook.recordings.isNotEmpty)
          _item(audioOpen ? 'Hide audio' : (onWebsite ? 'Recordings' : 'Record audio'), AppIcons.mic,
              () => onMore('audio')),
        if (!onWebsite) _item('Turn this page\'s handwriting into text', AppIcons.typed, () => onMore('pageText')),
        _item('Answer keys…', AppIcons.answerKey, () => onMore('answers'),
            trailing: c.notebook.answerKeys.isEmpty ? null : Text('${c.notebook.answerKeys.length}')),
        if (!compact) _item('Focus: hide the top and bottom bars', AppIcons.focus, () => onMore('focus')),
        _item('Export or share PDF…', AppIcons.share, () => onMore('export')),
        if (!onWebsite) _item('Version history…', AppIcons.history, () => onMore('history')),
        _item('Cover and paper…', AppIcons.design, () => onMore('design')),
        if (!compact) _item('Open another notebook side by side…', AppIcons.split, () => onMore('split')),
        const Divider(height: 12),
        SubmenuButton(
          style: _subStyle,
          leadingIcon: Icon(AppIcons.ballpoint, size: 20),
          menuChildren: [
            _item('Zoom writing window', AppIcons.zoomWindow, () => onMore('zoom'), checked: c.zoomBox != null),
            _item('Ruler', AppIcons.ruler, () => onMore('ruler'), checked: c.rulerOn),
            _item('Snap shapes (hold the pen)', AppIcons.shapes, () => onMore('shapes'), checked: c.shapeSnap),
          ],
          child: const Text('Writing'),
        ),
        SubmenuButton(
          style: _subStyle,
          leadingIcon: Icon(AppIcons.bookMode, size: 20),
          menuChildren: [
            for (final (m, label, icon) in [
              (ViewMode.scroll, 'Scroll', AppIcons.pageRows),
              (ViewMode.twoUp, 'Two pages side by side', AppIcons.twoPages),
              (ViewMode.book, 'Book (swipe to turn pages)', AppIcons.bookMode),
            ])
              _item(label, icon, () => onMore('view:${m.name}'), checked: c.viewMode == m),
            const Divider(height: 12),
            _item('All pages at a glance…', AppIcons.pageGrid, () => onMore('grid')),
          ],
          child: const Text('View'),
        ),
        SubmenuButton(
          style: _subStyle,
          leadingIcon: Icon(AppIcons.portrait, size: 20),
          menuChildren: [
            _item(c.page.bookmarked ? 'Remove bookmark' : 'Bookmark this page',
                c.page.bookmarked ? AppIcons.bookmarked : AppIcons.bookmark, () => _page(context, 'bookmark')),
            _item(c.page.title == null ? 'Add page title (outline)…' : 'Rename page title…', AppIcons.rename,
                () => _page(context, 'title')),
            _item('Change layout…', AppIcons.layout, () => _page(context, 'layout')),
            SubmenuButton(
              style: _subStyle,
              leadingIcon: Icon(AppIcons.palette2, size: 20),
              menuChildren: [
                for (final (col, name) in paperColors)
                  MenuItemButton(
                    style: _subStyle,
                    leadingIcon: Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                          color: Color(col), shape: BoxShape.circle, border: Border.all(color: context.pal.border)),
                    ),
                    trailingIcon: c.page.paperColor == col ? Icon(AppIcons.check, size: 18) : null,
                    onPressed: () => c.setPaperColor(col),
                    child: Text('$name paper'),
                  ),
              ],
              child: const Text('Paper colour'),
            ),
            const Divider(height: 12),
            _item('Move page up', AppIcons.pageUp, i > 0 ? () => _page(context, 'up') : null),
            _item('Move page down', AppIcons.pageDown, i < n - 1 ? () => _page(context, 'down') : null),
            _item('Delete page', AppIcons.delete, () => _page(context, 'delete')),
          ],
          child: Text('Page ${i + 1}'),
        ),
      ],
      builder: (context, ctl, _) => IconButton(
        tooltip: 'More',
        onPressed: () => ctl.isOpen ? ctl.close() : ctl.open(),
        icon: Badge(isLabelVisible: due > 0 && compact, smallSize: 8, child: Icon(AppIcons.more)),
      ),
    );
  }
}

const _menuStyle = MenuStyle(padding: WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: 8)));
final _subStyle = MenuItemButton.styleFrom(
  minimumSize: const Size(220, 46),
  padding: const EdgeInsets.symmetric(horizontal: 16),
);

Widget _item(String label, IconData icon, VoidCallback? onTap, {bool? checked, Widget? trailing}) => MenuItemButton(
      style: _subStyle,
      leadingIcon: Icon(icon, size: 20),
      trailingIcon: checked == true ? Icon(AppIcons.check, size: 18) : trailing,
      onPressed: onTap,
      child: Text(label),
    );

/// Pomodoro timer card with today's and total study time for this notebook.
class _TimerCard extends StatelessWidget {
  const _TimerCard({required this.t, required this.onClose});
  final StudyTimer t;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: t,
      builder: (context, _) {
        final total = (t.onBreak ? t.breakMinutes : t.focusMinutes) * 60;
        return SizedBox(
          width: 260,
          child: FloatingBar(
            padding: const EdgeInsets.fromLTRB(18, 12, 8, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Text(t.onBreak ? 'BREAK' : 'FOCUS',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.4,
                        color: t.onBreak ? context.pal.success : scheme.primary)),
                const Spacer(),
                IconButton(tooltip: 'Close timer', onPressed: onClose, icon: Icon(AppIcons.close, size: 18)),
              ]),
              Row(children: [
                SizedBox(
                  width: 74,
                  height: 74,
                  child: Stack(alignment: Alignment.center, children: [
                    SizedBox.expand(
                      child: CircularProgressIndicator(
                        value: 1 - t.remaining / total,
                        strokeWidth: 6,
                        backgroundColor: context.pal.border,
                        color: t.onBreak ? context.pal.success : scheme.primary,
                      ),
                    ),
                    Text(t.label,
                        style: const TextStyle(
                            fontSize: 17, fontWeight: FontWeight.w800, fontFeatures: [FontFeature.tabularFigures()])),
                  ]),
                ),
                const SizedBox(width: 16),
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Today ${StudyTimer.hours(t.todayMinutes)}',
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 2),
                  Text('In total ${StudyTimer.hours(t.totalMinutes)}', style: TextStyle(color: context.pal.muted)),
                  const SizedBox(height: 2),
                  Text('${t.sessionsDone} blocks done', style: TextStyle(color: context.pal.muted, fontSize: 12.5)),
                ]),
              ]),
              const SizedBox(height: 12),
              Row(children: [
                FilledButton.icon(
                  onPressed: t.running ? t.pause : t.start,
                  icon: Icon(t.running ? AppIcons.pause : AppIcons.play, size: 18),
                  label: Text(t.running ? 'Pause' : 'Start'),
                ),
                const SizedBox(width: 8),
                TextButton(onPressed: t.reset, child: const Text('Reset')),
                const Spacer(),
                PopupMenuButton<int>(
                  tooltip: 'Focus length',
                  initialValue: t.focusMinutes,
                  onSelected: t.setFocus,
                  itemBuilder: (_) => [
                    for (final m in const [15, 25, 45, 50]) PopupMenuItem(value: m, child: Text('$m min'))
                  ],
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text('${t.focusMinutes}m',
                        style: TextStyle(color: context.pal.muted, fontWeight: FontWeight.w700)),
                  ),
                ),
              ]),
            ]),
          ),
        );
      },
    );
  }
}

/// Every page of the notebook as a grid of thumbnails. Tap one to go there.
class PageGridScreen extends StatelessWidget {
  const PageGridScreen({super.key, required this.c, required this.assetsDir});
  final NotebookController c;
  final String assetsDir;

  @override
  Widget build(BuildContext context) {
    final pages = c.notebook.pages;
    return Scaffold(
      backgroundColor: context.pal.desk,
      appBar: AppBar(backgroundColor: context.pal.desk, title: Text('${c.notebook.title} · ${pages.length} pages')),
      body: LayoutBuilder(builder: (context, box) {
        final cols = (box.maxWidth / 220).floor().clamp(2, 8);
        final w = (box.maxWidth - 32 - (cols - 1) * 20) / cols;
        return GridView.builder(
          padding: const EdgeInsets.all(16),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols, crossAxisSpacing: 20, mainAxisSpacing: 20, childAspectRatio: w / (w * 1.414 + 34)),
          itemCount: pages.length,
          itemBuilder: (context, i) => FadeIn(
            delay: Duration(milliseconds: 20 * i.clamp(0, 16)),
            child: Pressable(
              child: GestureDetector(
                onTap: () => Navigator.pop(context, i),
                child: Column(children: [
                  Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                          color: i == c.pageIndex ? Theme.of(context).colorScheme.primary : context.pal.border,
                          width: i == c.pageIndex ? 3 : 1),
                      boxShadow: context.pal.shadowFor(4),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: PagePreview(page: pages[i], c: c, assetsDir: assetsDir, width: w - 6),
                  ),
                  const SizedBox(height: 8),
                  Text(pages[i].title ?? 'Page ${i + 1}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ]),
              ),
            ),
          ),
        );
      }),
    );
  }
}

/// Whiteboard minimap: the whole board small, with the visible area marked.
/// Tap or drag on it to move around.
class _Minimap extends StatelessWidget {
  const _Minimap({required this.c, required this.assetsDir});
  final NotebookController c;
  final String assetsDir;

  @override
  Widget build(BuildContext context) {
    final page = c.page;
    const w = 200.0;
    final k = w / page.width;
    void go(Offset local) => c.centerOn(local / k);
    return FloatingBar(
      padding: const EdgeInsets.all(6),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: GestureDetector(
          onTapDown: (d) => go(d.localPosition),
          onPanUpdate: (d) => go(d.localPosition),
          child: Stack(children: [
            PagePreview(page: page, c: c, assetsDir: assetsDir, width: w),
            Positioned.fill(
              child: ValueListenableBuilder<Rect?>(
                valueListenable: c.viewRect,
                builder: (context, r, _) => CustomPaint(
                    painter: _ViewRectPainter(
                        r == null ? null : Rect.fromLTRB(r.left * k, r.top * k, r.right * k, r.bottom * k),
                        Theme.of(context).colorScheme.primary)),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

class _ViewRectPainter extends CustomPainter {
  _ViewRectPainter(this.r, this.color);
  final Rect? r;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final v = r;
    if (v == null) return;
    final rr = RRect.fromRectAndRadius(v.intersect(Offset.zero & size), const Radius.circular(4));
    canvas.drawRRect(rr, Paint()..color = color.withValues(alpha: 0.12));
    canvas.drawRRect(
        rr,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(_ViewRectPainter old) => old.r != r;
}

/// Shows or hides the answer key; hold it (or tap the little arrow) for
/// all the keys on this worksheet.
class _AnswersButton extends StatelessWidget {
  const _AnswersButton({required this.c});
  final NotebookController c;

  @override
  Widget build(BuildContext context) {
    final on = c.showAnswers;
    final n = c.notebook.answerKeys.length;
    final key = c.notebook.currentKey;
    final principles = key?.isPrinciples ?? false;
    final color = keyColor(key);
    final what = principles ? 'principles' : 'answers';
    return Builder(
      builder: (ctx) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Material(
          color: on ? color.withValues(alpha: 0.14) : Colors.transparent,
          shape: StadiumBorder(side: BorderSide(color: on ? color.withValues(alpha: 0.5) : context.pal.border)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Tooltip(
              message: on ? 'Hide the $what' : 'Show the $what',
              child: InkWell(
                customBorder: const StadiumBorder(),
                onTap: c.toggleAnswers,
                onLongPress: () => showToolPanel(ctx, (_) => AnswerKeysPanel(c: c)),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 7, 4, 7),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(principles ? AppIcons.explain : (on ? AppIcons.answerKey : AppIcons.apiKey),
                        size: 18, color: color),
                    const SizedBox(width: 5),
                    Text(principles ? (on ? 'Principles on' : 'Principles') : (on ? 'Answers on' : 'Answers'),
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: color)),
                    if (n > 1) ...[
                      const SizedBox(width: 5),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration:
                            BoxDecoration(color: color.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(8)),
                        child: Text('$n', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: color)),
                      ),
                    ],
                  ]),
                ),
              ),
            ),
            Tooltip(
              message: 'Answer keys & principles',
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => showToolPanel(ctx, (_) => AnswerKeysPanel(c: c)),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(2, 7, 8, 7),
                  child: Icon(AppIcons.caretDown, size: 14, color: color),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
