// Renders preview screenshots of the main screens with real fonts.
// Run: flutter test --update-goldens preview/screens_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/desk/desk_screen.dart';
import 'package:study_app/screens/design_sheet.dart';
import 'package:study_app/screens/library_screen.dart';
import 'package:study_app/screens/notebook_screen.dart';
import 'package:study_app/screens/stats_screen.dart';
import 'package:study_app/study/exams.dart';
import 'package:study_app/screens/split_screen.dart';
import 'package:study_app/screens/study_screen.dart';
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/audio/audio_service.dart';
import 'package:flutter/gestures.dart';
import 'dart:async';
import 'package:study_app/theme.dart';
import 'package:study_app/ai/claude.dart';
import 'package:study_app/ai/notebook_ai.dart';
import 'package:study_app/screens/ai_sheets.dart';
import 'package:study_app/screens/lock.dart';
import 'package:study_app/canvas/painters.dart' show checkboxRects;
import 'package:study_app/search/handwriting.dart' show groupLines;
import 'package:study_app/study/study_timer.dart';
import 'package:study_app/widgets/app_icons.dart';
import 'package:study_app/widgets/designs.dart';
import 'package:study_app/widgets/tool_glyph.dart';
import 'package:study_app/sync/drive_api.dart';
import 'package:study_app/sync/drive_sync.dart';
import 'package:study_app/sync/drive_inbox.dart';
import 'package:study_app/screens/inbox_sheet.dart';

import 'package:study_app/hand/hand_doc.dart';
import 'package:study_app/hand/handwriting.dart';
import 'package:study_app/screens/hand_screen.dart';

import '../test/fake_drive.dart';
import '../test/hand_fixture.dart';

const fontDir = '/home/user/flutter/bin/cache/artifacts/material_fonts';

Future<void> loadFonts() async {
  Future<ByteData> f(String n) async => ByteData.sublistView(File('$fontDir/$n').readAsBytesSync());
  final roboto = FontLoader('Roboto')
    ..addFont(f('Roboto-Regular.ttf'))
    ..addFont(f('Roboto-Medium.ttf'))
    ..addFont(f('Roboto-Bold.ttf'));
  await roboto.load();
  await (FontLoader('MaterialIcons')..addFont(f('MaterialIcons-Regular.otf'))).load();
  final jakarta = FontLoader('Jakarta');
  for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
    jakarta.addFont(
        Future.value(ByteData.sublistView(File('assets/fonts/jakarta/PlusJakartaSans-$w.ttf').readAsBytesSync())));
  }
  await jakarta.load();
  for (final (family, file) in [
    ('SymbolsRounded', 'Symbols-Rounded.ttf'),
    ('SymbolsRoundedBold', 'Symbols-Rounded-Bold.ttf'),
    ('SymbolsRoundedFill', 'Symbols-Rounded-Fill.ttf'),
  ]) {
    final bytes = File('assets/fonts/symbols/$file').readAsBytesSync();
    await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(bytes)))).load();
  }
}

List<Stroke> strokes(List<dynamic> list) => [
      for (final s in list)
        Stroke(
          points: [for (final p in s['points'] as List) InkPoint.fromJson(p as List)],
          color: s['color'] as int,
          width: (s['width'] as num).toDouble(),
          tool: StrokeTool.values.byName(s['tool'] as String),
        )
    ];

Future<void> settle(WidgetTester tester) async {
  FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTouch;
  for (var i = 0; i < 20 || (i < 80 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Waits for Image.file widgets to decode for real.
Future<void> decodeImages(WidgetTester tester) async {
  await tester.runAsync(() async {
    for (final el in find.byType(Image).evaluate()) {
      final w = el.widget as Image;
      await precacheImage(w.image, el).timeout(const Duration(seconds: 5), onTimeout: () {});
    }
  });
  await tester.pump();
}

void main() {
  final fixtures = jsonDecode(File('preview/fixtures/strokes.json').readAsStringSync()) as Map<String, dynamic>;
  late LocalStore store;
  late Notebook bio, worksheet, planner, cards;

  setUpAll(() async {
    await loadFonts();
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTouch;
    store = LocalStore.at(Directory.systemTemp.createTempSync('preview'));
    final sem = Folder(name: 'Semester 1', color: 0xFF64B5F6);
    final sci = Folder(name: 'Science', parentId: sem.id, color: 0xFF81C784);
    final lang = Folder(name: 'Languages', color: 0xFFFFB74D);
    await store.saveFolders([sem, sci, lang]);

    bio = Notebook(
      title: 'Biology',
      favorite: true,
      design: NotebookDesign(coverColor: 0xFF43A047, coverPattern: 'stripe', paper: PaperStyle.lined),
    );
    bio.pages.first.strokes.addAll(strokes(fixtures['bio'] as List));
    bio.pages.first.texts.add(TextBlock(
        x: 110,
        y: 790,
        width: 760,
        fontSize: 22,
        color: 0xFF37474F,
        text: 'Typed note: osmosis = water moving across a membrane from high to low concentration.'));
    bio.pages.add(bio.design.newPage());

    worksheet = Notebook(
      title: 'Calculus practice sheet 3',
      design: NotebookDesign(coverPattern: 'image', paper: PaperStyle.blank, coverColor: 0xFF37474F),
    );
    final bytes = File('preview/fixtures/worksheet.jpg').readAsBytesSync();
    final asset = await store.addAsset(worksheet.id, bytes, 'jpg');
    const h = 1000 * 2546 / 1800;
    worksheet.pages = [
      NotePage(width: 1000, height: h, paper: PaperStyle.blank, images: [
        ImageItem(file: asset, x: 0, y: 0, width: 1000, height: h),
      ]),
      NotePage(width: 1000, height: h, paper: PaperStyle.blank, images: [
        ImageItem(file: asset, x: 0, y: 0, width: 1000, height: h),
      ]),
    ];
    worksheet.design.coverImage = asset;
    worksheet.pages.first.strokes.addAll(strokes(fixtures['answers'] as List));

    planner = Notebook(
      title: 'Planner',
      design: NotebookDesign(
          coverColor: 0xFFF9A825, coverPattern: 'dots', paper: PaperStyle.weekly, paperColor: 0xFFFBF6E9),
    );
    planner.pages.first.strokes.addAll(strokes(fixtures['week'] as List));
    planner.pages.add(planner.design.newPage()..paper = PaperStyle.todo);

    // New features on the biology notes: outline titles, bookmarks, revision
    // tape, stickers, a link, recognised handwriting and a lecture recording.
    final p1 = bio.pages.first;
    p1
      ..title = 'Cell structure'
      ..bookmarked = true
      ..tapes.addAll([
        Tape(rect: const Rect.fromLTWH(590, 520, 160, 46)),
        Tape(rect: const Rect.fromLTWH(810, 520, 190, 46), color: 0xFF8FD3FF),
        Tape(rect: const Rect.fromLTWH(140, 440, 200, 46), color: 0xFFFF9EBB),
      ])
      ..stickers.add(Sticker(kind: 'label', value: 'Exam!', x: 560, y: 650, size: 34, color: 0xFFE53950))
      ..links.add(PageLink(rect: const Rect.fromLTWH(104, 650, 448, 84), pageId: bio.pages[1].id, label: 'Page 2'))
      ..inkLines = [
        const InkLine('Mitochondria make energy (ATP)', Rect.fromLTWH(108, 250, 380, 30)),
        const InkLine('The nucleus holds the DNA and', Rect.fromLTWH(108, 170, 380, 30)),
      ]
      ..inkKey = p1.currentInkKey;
    bio.pages[1].title = 'Cell division';
    bio.pages.add(bio.design.newPage()..title = 'Practice questions');
    bio.recordings
        .add(Recording(file: 'rec_demo.m4a', name: 'Lecture 4: cells', durationMs: 2834000, transcript: const [
      TranscriptLine(0, 'Mitochondria are the powerhouse of the cell: they turn glucose and oxygen into ATP.'),
    ]));
    for (final (i, st) in p1.strokes.indexed) {
      st
        ..audioId = bio.recordings.first.id
        ..audioMs = i * 3000;
    }

    cards = Notebook(
      title: 'Biology flashcards',
      design: NotebookDesign(coverColor: 0xFF1E88E5, paper: PaperStyle.flashcards),
    );
    cards.pages.first.strokes.addAll(strokes(fixtures['cards'] as List));
    await store.save(cards);

    final others = [
      Notebook(
          title: 'Chemistry',
          design: NotebookDesign(coverColor: 0xFF1E88E5, coverPattern: 'dots', paper: PaperStyle.grid)),
      Notebook(title: 'History essays', design: NotebookDesign(coverColor: 0xFF5D4037, coverPattern: 'linen')),
      Notebook(
          title: 'Music theory',
          design: NotebookDesign(coverColor: 0xFF8E24AA, coverPattern: 'grid', paper: PaperStyle.music)),
      Notebook(title: 'Lecture notes', design: NotebookDesign(coverColor: 0xFFEF6C00, paper: PaperStyle.cornell)),
      Notebook(
          title: 'Physics', folderId: sci.id, design: NotebookDesign(coverColor: 0xFF00897B, coverPattern: 'stripe')),
      Notebook(title: 'Spanish', folderId: lang.id, design: NotebookDesign(coverColor: 0xFFD81B60)),
    ];
    for (final n in [...others, planner, worksheet, bio]) {
      await store.save(n);
    }
  });

  // Copies the sample library into a fake Drive and saves it, so the website
  // can be checked in a real browser against the same notebooks.
  test('drive fixture for the website', () async {
    final drive = FakeDrive();
    await DriveSync(store, DriveApi(drive.token, client: drive.client)).run();
    final out = Directory('preview/out/drive')..createSync(recursive: true);
    final index = <String, dynamic>{};
    for (final e in drive.files.entries) {
      final f = Map<String, dynamic>.from(e.value);
      final content = f.remove('content') as List<int>?;
      if (content != null) File('${out.path}/${e.key}.bin').writeAsBytesSync(content);
      index[e.key] = f;
    }
    File('${out.path}/index.json').writeAsStringSync(jsonEncode(index));
    expect(index.values.where((f) => (f['appProperties'] as Map?)?['kind'] == 'notebook').length, greaterThan(5));
  });

  Future<void> phone(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
  }

  var dark = false;
  ThemeData theme() => dark ? AppTheme.dark() : AppTheme.light();

  testWidgets('library', (tester) async {
    await phone(tester, const Size(1600, 1000));
    await tester
        .pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: theme(), home: LibraryScreen(store: store)));
    await settle(tester);
    await decodeImages(tester);
    await settle(tester);
    await expectLater(find.byType(LibraryScreen), matchesGoldenFile('out/1_library.png'));
  });

  testWidgets('design picker', (tester) async {
    await phone(tester, const Size(1600, 1000));
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme(),
      home: DesignSheet(
        initialTitle: 'Chemistry',
        initial: NotebookDesign(
            coverColor: 0xFF1E88E5, coverPattern: 'dots', paper: PaperStyle.dots, paperColor: 0xFFFBF6E9),
      ),
    ));
    await settle(tester);
    await expectLater(find.byType(DesignSheet), matchesGoldenFile('out/2_design_picker.png'));
  });

  testWidgets('handwritten notes', (tester) async {
    await phone(tester, const Size(1200, 1600));
    final nb = (await tester.runAsync(() => store.loadNotebook(bio.id)))!;
    await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false, theme: theme(), home: NotebookScreen(notebook: nb, store: store)));
    await settle(tester);
    await expectLater(find.byType(NotebookScreen), matchesGoldenFile('out/3_notes.png'));
  });

  testWidgets('pdf worksheet with writing', (tester) async {
    await phone(tester, const Size(1200, 1600));
    final nb = (await tester.runAsync(() => store.loadNotebook(worksheet.id)))!;
    await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false, theme: theme(), home: NotebookScreen(notebook: nb, store: store)));
    await settle(tester);
    await decodeImages(tester);
    await settle(tester);
    await expectLater(find.byType(NotebookScreen), matchesGoldenFile('out/4_pdf_worksheet.png'));
  });

  testWidgets('weekly planner page', (tester) async {
    await phone(tester, const Size(1200, 1600));
    final nb = (await tester.runAsync(() => store.loadNotebook(planner.id)))!;
    await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false, theme: theme(), home: NotebookScreen(notebook: nb, store: store)));
    await settle(tester);
    await expectLater(find.byType(NotebookScreen), matchesGoldenFile('out/5_weekly_planner.png'));
  });

  testWidgets('all layouts', (tester) async {
    await phone(tester, const Size(1600, 1500));
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme(),
      home: Scaffold(
        backgroundColor: Colors.white,
        body: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Page layouts', style: theme().textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 16),
            LayoutGrid(selected: PaperStyle.study, tileWidth: 150, onSelect: (_) {}),
          ]),
        ),
      ),
    ));
    await settle(tester);
    await expectLater(find.byType(Scaffold), matchesGoldenFile('out/6_layouts.png'));
  });

  testWidgets('collapsed tool ball', (tester) async {
    await phone(tester, const Size(1200, 1600));
    final nb = (await tester.runAsync(() => store.loadNotebook(bio.id)))!;
    await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false, theme: theme(), home: NotebookScreen(notebook: nb, store: store)));
    await settle(tester);
    await tester.tap(find.byTooltip('Collapse toolbar'));
    await settle(tester);
    await tester.drag(find.byTooltip('Expand toolbar'), const Offset(-60, 520));
    await settle(tester);
    await expectLater(find.byType(NotebookScreen), matchesGoldenFile('out/7_tool_ball.png'));
  });

  testWidgets('icon sheet', (tester) async {
    await phone(tester, const Size(1200, 1000));
    const ink = Color(0xFF3A4152);
    Widget tool(GlyphKind k, String label, {Color? c, bool sel = false}) => Column(children: [
          Container(
            width: 132,
            height: 132,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: sel ? const Color(0xFFDEE0FF) : Colors.white,
              borderRadius: BorderRadius.circular(36),
              border: Border.all(color: const Color(0xFFE4E6EB)),
            ),
            child: ToolGlyph(k, ink: c, size: 84),
          ),
          const SizedBox(height: 10),
          Text(label, style: const TextStyle(fontSize: 16, color: ink)),
        ]);
    Widget icon(IconData i, String label) => SizedBox(
          width: 128,
          child: Column(children: [
            Icon(i, size: 40, color: ink),
            const SizedBox(height: 8),
            Text(label, textAlign: TextAlign.center, style: const TextStyle(fontSize: 13, color: Color(0xFF6B7180))),
          ]),
        );
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme(),
      home: Scaffold(
        backgroundColor: const Color(0xFFF6F5F2),
        body: Padding(
          padding: const EdgeInsets.all(40),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Pen tools', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            const Text('Drawn icons: the pen nib and highlighter show the colour you are using',
                style: TextStyle(fontSize: 15, color: Color(0xFF6B7180))),
            const SizedBox(height: 20),
            Wrap(spacing: 22, runSpacing: 16, children: [
              tool(GlyphKind.pen, 'Pen (black)', c: const Color(0xFF111111), sel: true),
              tool(GlyphKind.pen, 'Pen (blue)', c: const Color(0xFF1E4FD8)),
              tool(GlyphKind.highlighter, 'Highlighter', c: const Color(0x66FFEB3B)),
              tool(GlyphKind.highlighter, 'Highlighter', c: const Color(0x66F48FB1)),
              tool(GlyphKind.eraser, 'Eraser'),
              tool(GlyphKind.lasso, 'Lasso'),
              tool(GlyphKind.text, 'Text'),
            ]),
            const SizedBox(height: 36),
            const Text('App icons', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
            const SizedBox(height: 20),
            Wrap(spacing: 8, runSpacing: 24, children: [
              icon(AppIcons.logo, 'Notebook'),
              icon(AppIcons.allNotebooks, 'All notebooks'),
              icon(AppIcons.favorites, 'Favorites'),
              icon(AppIcons.recent, 'Recent'),
              icon(AppIcons.folder, 'Folder'),
              icon(AppIcons.newFolder, 'New folder'),
              icon(AppIcons.pdf, 'Import PDF'),
              icon(AppIcons.search, 'Search'),
              icon(AppIcons.undo, 'Undo'),
              icon(AppIcons.redo, 'Redo'),
              icon(AppIcons.fingersDraw, 'Fingers draw'),
              icon(AppIcons.stylusOnly, 'Stylus only'),
              icon(AppIcons.insert, 'Add pages'),
              icon(AppIcons.layout, 'Layout'),
              icon(AppIcons.design, 'Cover & paper'),
              icon(AppIcons.camera, 'Camera'),
              icon(AppIcons.photo, 'Picture'),
              icon(AppIcons.moreSpace, 'More space'),
            ]),
          ]),
        ),
      ),
    ));
    await settle(tester);
    await expectLater(find.byType(Scaffold), matchesGoldenFile('out/8_icons.png'));
  });

  Offset onPage(WidgetTester tester, Offset p, {double viewW = 1200, double left = 0}) {
    final scale = viewW / (1000 + 48);
    final dx = (viewW - 1000 * scale) / 2;
    return Offset(left + dx + p.dx * scale, 56 + 84 + p.dy * scale);
  }

  Future<void> openNotebook(WidgetTester tester, Notebook nb, {Size size = const Size(1200, 1600)}) async {
    await phone(tester, size);
    audioServiceFactory = _PreviewAudio.new;
    inkRecognizerFactory = () => null;
    await tester.runAsync(() async {
      await store.updatePrefs((p) => p
        ..['toolsCollapsed'] = false
        ..remove('toolbarPos'));
    });
    final loaded = (await tester.runAsync(() => store.loadNotebook(nb.id)))!;
    await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false, theme: theme(), home: NotebookScreen(notebook: loaded, store: store)));
    await settle(tester);
  }

  testWidgets('sidebar, tape, stickers, links', (tester) async {
    await openNotebook(tester, bio, size: const Size(1400, 1600));
    await tester.tap(find.byTooltip('Pages'));
    await settle(tester);
    await tester.tap(find.byTooltip('Revision tape'));
    await settle(tester);
    // Peel back one tape to show the answer under it.
    await tester.tapAt(onPage(tester, const Offset(660, 543), viewW: 1200, left: 200), kind: PointerDeviceKind.stylus);
    await settle(tester);
    await expectLater(find.byType(NotebookScreen), matchesGoldenFile('out/9_sidebar_tape.png'));
  });

  testWidgets('lasso actions and resize', (tester) async {
    await openNotebook(tester, bio);
    await tester.tap(find.byTooltip('Lasso select'));
    await tester.pump();
    final pts = [
      const Offset(580, 180),
      const Offset(960, 180),
      const Offset(960, 500),
      const Offset(580, 500),
      const Offset(580, 180)
    ];
    final g = await tester.startGesture(onPage(tester, pts.first), kind: PointerDeviceKind.stylus);
    for (var i = 1; i < pts.length; i++) {
      for (var k = 1; k <= 6; k++) {
        await g.moveTo(Offset.lerp(onPage(tester, pts[i - 1]), onPage(tester, pts[i]), k / 6)!);
      }
    }
    await g.up();
    await settle(tester);
    await expectLater(find.byType(NotebookScreen), matchesGoldenFile('out/10_lasso.png'));
  });

  testWidgets('colour picker', (tester) async {
    await openNotebook(tester, bio);
    await tester.tap(find.byTooltip('Pen'));
    await settle(tester);
    await tester.tap(find.byTooltip('Any colour…'));
    await settle(tester);
    await expectLater(find.byType(Overlay).first, matchesGoldenFile('out/11_color_picker.png'));
  });

  testWidgets('flashcard study', (tester) async {
    await phone(tester, const Size(1200, 1300));
    final loaded = (await tester.runAsync(() => store.loadNotebook(cards.id)))!;
    final c = NotebookController(loaded, store);
    await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme(),
        home: StudyScreen(c: c, assetsDir: store.assetsDir(cards.id).path)));
    await settle(tester);
    await tester.tap(find.text('Show answer'));
    await settle(tester);
    await expectLater(find.byType(StudyScreen), matchesGoldenFile('out/12_study.png'));
  });

  testWidgets('audio, ruler and zoom writing', (tester) async {
    await openNotebook(tester, bio);
    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    await tester.tap(find.text('Record audio'));
    await settle(tester);
    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    await tester.tap(find.text('Writing'));
    await settle(tester);
    await tester.tap(find.text('Ruler'));
    await settle(tester);
    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    await tester.tap(find.text('Writing'));
    await settle(tester);
    await tester.tap(find.text('Zoom writing window'));
    await settle(tester);
    await expectLater(find.byType(NotebookScreen), matchesGoldenFile('out/13_audio_ruler_zoom.png'));
  });

  testWidgets('tapping a word plays it', (tester) async {
    await openNotebook(tester, bio);
    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    await tester.tap(find.text('Record audio'));
    await settle(tester);
    final c = (tester.state(find.byType(NotebookScreen)) as dynamic).c as NotebookController;
    await tester.tap(find.byTooltip('Play'));
    await settle(tester);
    final word = c.inkMomentAt(bio.pages.first.strokes[2].points.first.offset)!;
    c.setPlayingWord((word.pageId, word.box));
    await settle(tester);
    await expectLater(find.byType(NotebookScreen), matchesGoldenFile('out/34_tap_word_audio.png'));
  });

  testWidgets('split screen', (tester) async {
    await phone(tester, const Size(1600, 1100));
    audioServiceFactory = _PreviewAudio.new;
    final a = (await tester.runAsync(() => store.loadNotebook(worksheet.id)))!;
    final b = (await tester.runAsync(() => store.loadNotebook(bio.id)))!;
    await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false, theme: theme(), home: SplitScreen(store: store, left: a, right: b)));
    await settle(tester);
    await decodeImages(tester);
    await settle(tester);
    await expectLater(find.byType(SplitScreen), matchesGoldenFile('out/14_split_screen.png'));
  });

  testWidgets('library search finds handwriting', (tester) async {
    await phone(tester, const Size(1600, 1000));
    await tester
        .pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: theme(), home: LibraryScreen(store: store)));
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'mitochondria');
    await settle(tester);
    await decodeImages(tester);
    await expectLater(find.byType(LibraryScreen), matchesGoldenFile('out/15_search.png'));
  });

  testWidgets('dark library', (tester) async {
    dark = true;
    addTearDown(() => dark = false);
    await phone(tester, const Size(1600, 1000));
    await tester
        .pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: theme(), home: LibraryScreen(store: store)));
    await settle(tester);
    await decodeImages(tester);
    await settle(tester);
    await expectLater(find.byType(LibraryScreen), matchesGoldenFile('out/16_library_dark.png'));
  });

  testWidgets('desk', (tester) async {
    await phone(tester, const Size(1600, 1000));
    await tester.runAsync(() => store.updatePrefs((p) => p['deskHintSeen'] = true));
    for (final night in [false, true]) {
      dark = night;
      addTearDown(() => dark = false);
      await tester.pumpWidget(MaterialApp(
          key: ValueKey(night),
          debugShowCheckedModeBanner: false,
          theme: theme(),
          home: DeskScreen(store: store, onOpen: (_) async {}, examBadge: examCountdown)));
      await settle(tester);
      final c = tester.state<DeskScreenState>(find.byType(DeskScreen)).c;
      c.showAll();
      await settle(tester);
      await expectLater(find.byType(DeskScreen), matchesGoldenFile('out/35_desk${night ? '_dark' : ''}.png'));
      if (night) continue;
      final sheet = c.layout.items.firstWhere((i) => i.id == worksheet.id);
      c.flyTo(sheet.rect.inflate(10), most: 5);
      await settle(tester);
      await settle(tester);
      await expectLater(find.byType(DeskScreen), matchesGoldenFile('out/36_desk_close.png'));
    }
  });

  testWidgets('dark notebook', (tester) async {
    dark = true;
    addTearDown(() => dark = false);
    await openNotebook(tester, bio, size: const Size(1400, 1600));
    await tester.tap(find.byTooltip('Pages'));
    await settle(tester);
    await tester.tap(find.byTooltip('Revision tape'));
    await settle(tester);
    await expectLater(find.byType(NotebookScreen), matchesGoldenFile('out/17_notebook_dark.png'));
  });

  testWidgets('dark study', (tester) async {
    dark = true;
    addTearDown(() => dark = false);
    await phone(tester, const Size(1200, 1300));
    final loaded = (await tester.runAsync(() => store.loadNotebook(cards.id)))!;
    final c = NotebookController(loaded, store);
    await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme(),
        home: StudyScreen(c: c, assetsDir: store.assetsDir(cards.id).path)));
    await settle(tester);
    await tester.tap(find.text('Show answer'));
    await settle(tester);
    await expectLater(find.byType(StudyScreen), matchesGoldenFile('out/18_study_dark.png'));
  });
  // ---- round 2: Lenovo tablet shots of the new features ----------------------

  Future<void> lenovo(WidgetTester tester) async {
    // Lenovo Tab P11 Pro / P12 class panel: 2560 x 1600, 16:10, at 2x.
    tester.view.physicalSize = const Size(2560, 1600);
    tester.view.devicePixelRatio = 2;
  }

  Future<Notebook> saved(Notebook nb) async {
    await store.save(nb);
    return nb;
  }

  Future<void> openOnLenovo(WidgetTester tester, Notebook nb) async {
    await openNotebook(tester, nb);
    await lenovo(tester);
    await settle(tester);
  }

  List<Stroke> byBand(List<Stroke> list) {
    for (final st in list) {
      if (st.tool == StrokeTool.highlighter) continue;
      final y = st.bounds.center.dy;
      st.tool = y < 252 ? StrokeTool.fountain : (y < 340 ? StrokeTool.pencil : StrokeTool.pen);
      if (st.tool == StrokeTool.fountain) st.color = 0xFF1E3A8A;
    }
    return list;
  }

  testWidgets('pen types and text formatting on a Lenovo tab', (tester) async {
    final nb = Notebook(
        title: 'Pens', design: NotebookDesign(coverColor: 0xFF3949AB, paper: PaperStyle.lined, paperColor: 0xFFFBF6E9));
    final p = nb.pages.first;
    p.strokes.addAll(byBand(strokes(fixtures['bio'] as List)));
    p.texts.addAll([
      TextBlock(x: 110, y: 800, width: 500, fontSize: 30, bold: true, color: 0xFF1E3A8A, text: 'Key terms'),
      TextBlock(
          x: 110,
          y: 850,
          width: 560,
          fontSize: 26,
          color: 0xFF37474F,
          text: '• Osmosis\n• Diffusion\n• Active transport'),
      TextBlock(
          x: 660, y: 860, width: 260, fontSize: 30, color: 0xFFD84315, rotation: -12, bold: true, text: 'Test Friday!'),
    ]);
    await tester.runAsync(() => saved(nb));
    await openNotebook(tester, nb);
    // Portrait, the way most people write on a Tab P11 / P12.
    tester.view.physicalSize = const Size(1600, 2560);
    tester.view.devicePixelRatio = 2;
    await settle(tester);
    await expectLater(find.byType(NotebookScreen), matchesGoldenFile('out/19_lenovo_pens_text.png'));
  });

  testWidgets('library with tags, lock, exam countdown and trash', (tester) async {
    await tester.runAsync(() async {
      for (final m in await store.listNotebooks()) {
        final nb = (await store.loadNotebook(m.id))!;
        switch (nb.title) {
          case 'Biology':
            nb
              ..tags = ['exam', 'science']
              ..examDate = DateTime.now().add(const Duration(days: 12));
          case 'Chemistry':
            nb.tags = ['science'];
          case 'History essays':
            nb.lockHash = hashPin(nb.id, '1234');
          case 'Music theory':
            nb.deletedAt = DateTime.now();
          case 'Calculus practice sheet 3':
            nb
              ..tags = ['exam']
              ..examDate = DateTime.now().add(const Duration(days: 3));
        }
        await store.save(nb);
      }
    });
    await lenovo(tester);
    await tester
        .pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: theme(), home: LibraryScreen(store: store)));
    await settle(tester);
    await tester.dragFrom(const Offset(760, 560), const Offset(0, -330));
    await settle(tester);
    await decodeImages(tester);
    await settle(tester);
    await expectLater(find.byType(LibraryScreen), matchesGoldenFile('out/20_library_tags_lock_exam.png'));
  });

  testWidgets('charcoal paper and study timer', (tester) async {
    final nb = Notebook(
        title: 'Night notes',
        design: NotebookDesign(coverColor: 0xFF263238, paper: PaperStyle.grid, paperColor: 0xFF23262D));
    nb.pages.first.strokes.addAll(strokes(fixtures['bio'] as List));
    nb.studyLog[dayKey(DateTime.now())] = 75;
    await tester.runAsync(() => saved(nb));
    await openOnLenovo(tester, nb);
    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    await tester.tap(find.text('Study timer'));
    await settle(tester);
    await expectLater(find.byType(NotebookScreen), matchesGoldenFile('out/21_dark_paper_timer.png'));
  });

  testWidgets('whiteboard with minimap', (tester) async {
    final nb = Notebook(
      title: 'Whiteboard',
      whiteboard: true,
      design: NotebookDesign(paper: PaperStyle.dots, coverColor: 0xFF26A69A),
      pages: [NotePage(width: 2400, height: 1800, paper: PaperStyle.dots)],
    );
    final bio = strokes(fixtures['bio'] as List);
    final week = strokes(fixtures['week'] as List);
    nb.pages.first.strokes
      ..addAll(bio)
      ..addAll([for (final st in week) st..translate(1300, 700)]);
    await tester.runAsync(() => saved(nb));
    await openOnLenovo(tester, nb);
    await expectLater(find.byType(NotebookScreen), matchesGoldenFile('out/22_whiteboard_minimap.png'));
  });

  testWidgets('to-do boxes and washi tape', (tester) async {
    final nb = Notebook(
        title: 'This week',
        design: NotebookDesign(coverColor: 0xFFF9A825, paper: PaperStyle.todo, paperColor: 0xFFFFFFFF));
    final p = nb.pages.first;
    p.checked.addAll({0, 3, 4});
    p.tapes.addAll([
      Tape(rect: const Rect.fromLTWH(40, 10, 220, 38), color: 0xFFFF9EBB, pattern: 'hearts'),
      Tape(rect: const Rect.fromLTWH(740, 10, 220, 38), color: 0xFF8FD3FF, pattern: 'stripes'),
      Tape(rect: const Rect.fromLTWH(600, 600, 220, 38), color: 0xFFB9E4A8, pattern: 'dots'),
    ]);
    // Put each handwritten to-do next to its own box.
    final chunks = <List<Stroke>>[];
    for (final line in groupLines(strokes(fixtures['week'] as List))) {
      final l = line.where((s) => s.bounds.center.dx < 500).toList();
      final r = line.where((s) => s.bounds.center.dx >= 500).toList();
      if (l.isNotEmpty) chunks.add(l);
      if (r.isNotEmpty) chunks.add(r);
    }
    final boxes = checkboxRects(PaperStyle.todo, Size(p.width, p.height));
    for (final (i, ch) in chunks.indexed) {
      if (i >= boxes.length) break;
      final b = ch.map((s) => s.bounds).reduce((a, b) => a.expandToInclude(b));
      final dx = boxes[i].right + 20 - b.left, dy = boxes[i].center.dy - b.center.dy;
      for (final s in ch) {
        s.translate(dx, dy);
      }
      p.strokes.addAll(ch);
    }
    await tester.runAsync(() => saved(nb));
    await openOnLenovo(tester, nb);
    await expectLater(find.byType(NotebookScreen), matchesGoldenFile('out/23_todo_washi.png'));
  });

  testWidgets('all pages at a glance', (tester) async {
    await lenovo(tester);
    final loaded = (await tester.runAsync(() => store.loadNotebook(bio.id)))!;
    final c = NotebookController(loaded, store);
    await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme(),
        home: PageGridScreen(c: c, assetsDir: store.assetsDir(bio.id).path)));
    await settle(tester);
    await expectLater(find.byType(PageGridScreen), matchesGoldenFile('out/24_page_grid.png'));
  });

  // ---- Claude --------------------------------------------------------------------

  testWidgets('ask claude bar', (tester) async {
    keyStore = MemoryKeyStore('sk-ant-preview');
    final nb = (await tester.runAsync(() async {
      final all = await store.listNotebooks();
      return store.loadNotebook(all.firstWhere((m) => m.title == 'Pens').id);
    }))!;
    await openOnLenovo(tester, nb);
    await tester.tap(find.byTooltip('Ask Claude'));
    await settle(tester);
    await tester.enterText(find.byType(TextField).last, 'give me more space under the key terms');
    await settle(tester);
    await expectLater(find.byType(NotebookScreen), matchesGoldenFile('out/25_ask_claude.png'));
  });

  testWidgets('claude answer: solve with steps', (tester) async {
    await openOnLenovo(tester, worksheet);
    await decodeImages(tester);
    final ctx = tester.element(find.byType(Scaffold).first);
    unawaited(showAnswerSheet(ctx,
        title: 'Solve with steps',
        cost: 0.011,
        onAddToPage: () {},
        text: '1. Differentiate each term: d/dx(3x²) = 6x, d/dx(2x) = 2, d/dx(−7) = 0.\n'
            '2. Add them: f′(x) = 6x + 2.\n'
            '3. Your answer 6x + 2 is right. Nice!\n\n'
            'Final answer: f′(x) = 6x + 2'));
    await settle(tester);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('out/26_claude_answer.png'));
  });

  testWidgets('claude quiz', (tester) async {
    await lenovo(tester);
    await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme(),
        home: QuizScreen(title: 'Biology', questions: [
          QuizQuestion(
              'Which part of the cell makes energy (ATP)?',
              ['Nucleus', 'Mitochondria', 'Cell wall', 'Vacuole'],
              1,
              'Mitochondria release energy from glucose through respiration.'),
        ])));
    await settle(tester);
    await tester.tap(find.text('Mitochondria'));
    await settle(tester);
    await expectLater(find.byType(QuizScreen), matchesGoldenFile('out/27_claude_quiz.png'));
  });

  testWidgets('claude settings', (tester) async {
    keyStore = MemoryKeyStore('sk-ant-preview');
    await tester.runAsync(() => AiBudget(store).add(0.42));
    await lenovo(tester);
    await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme(),
        home: Builder(
            builder: (ctx) => Scaffold(
                body: Center(
                    child:
                        FilledButton(onPressed: () => showClaudeSettings(ctx, store), child: const Text('open')))))));
    await settle(tester);
    await tester.tap(find.text('open'));
    await settle(tester);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('out/28_claude_settings.png'));
  });

  testWidgets('flashcards made by claude', (tester) async {
    final nb =
        Notebook(title: 'Biology cards', design: NotebookDesign(coverColor: 0xFF1E88E5, paper: PaperStyle.lined));
    final c = NotebookController(nb, store);
    NotebookAi(c, Claude(store), (p, a, {scale = 1}) async => null).addFlashcards(const [
      ('What does the nucleus do?', 'Holds the DNA and controls the cell'),
      ('Where is ATP made?', 'In the mitochondria, by respiration'),
      ('Name 3 things only plant cells have', 'Cell wall, chloroplasts, a big vacuole'),
      ('What does "selectively permeable" mean?', 'The membrane lets some substances through but not others'),
      ('What is osmosis?', 'Water moving across a membrane from high to low water concentration'),
      ('What is diffusion?', 'Particles spreading from high to low concentration'),
      ('What do chloroplasts do?', 'Photosynthesis: make glucose using light'),
      ('What is active transport?', 'Moving substances against a gradient, using energy'),
    ]);
    nb.pages.removeAt(0);
    await tester.runAsync(() => saved(nb));
    await openNotebook(tester, nb);
    tester.view.physicalSize = const Size(1600, 2560);
    tester.view.devicePixelRatio = 2;
    await settle(tester);
    await expectLater(find.byType(NotebookScreen), matchesGoldenFile('out/29_claude_flashcards.png'));
  });

  testWidgets('PDFs from Claude inside the app', (tester) async {
    final drive = FakeDrive();
    final folder = drive.addFolder(kInboxFolderName, id: kInboxFolderId);
    final now = DateTime.now();
    drive.addPdf(folder, 'Calculus practice sheet 4.pdf', List.filled(480000, 1),
        modified: now.subtract(const Duration(minutes: 3)));
    drive.addPdf(folder, 'Biology past paper 2023.pdf', List.filled(2300000, 1),
        modified: now.subtract(const Duration(hours: 5)));
    drive.addPdf(folder, 'Spanish verbs worksheet.pdf', List.filled(150000, 1),
        modified: now.subtract(const Duration(days: 2)));
    inboxApi = () => DriveApi(drive.token, client: drive.client);
    inboxConfigured = () => true;
    await tester.runAsync(() => DriveInbox.setConnected(store, true));
    await phone(tester, const Size(1600, 1000));
    await tester
        .pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: theme(), home: LibraryScreen(store: store)));
    await settle(tester);
    await tester.tap(find.text('PDFs from Claude'));
    await settle(tester);
    await decodeImages(tester);
    await settle(tester);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('out/30_pdfs_from_claude.png'));
    Navigator.of(tester.element(find.text('Add all 3'))).pop();
    await settle(tester);
    await expectLater(find.byType(LibraryScreen), matchesGoldenFile('out/31_library_new_pdfs.png'));
    await tester.runAsync(() => DriveInbox.setConnected(store, false));
  });

  testWidgets('notebook top bar and more menu', (tester) async {
    await openOnLenovo(tester, bio);
    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    await tester.tap(find.text('Page 1'));
    await settle(tester);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('out/32_more_menu.png'));
  });

  testWidgets('pen pop-up', (tester) async {
    await openOnLenovo(tester, bio);
    await tester.tap(find.byTooltip('Pen'));
    await settle(tester);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('out/33_pen_settings.png'));
  });

  testWidgets('highlighter and eraser pop-ups', (tester) async {
    await openOnLenovo(tester, bio);
    await tester.longPress(find.byTooltip('Highlighter'));
    await settle(tester);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('out/34_highlighter_panel.png'));
    await tester.tapAt(const Offset(20, 700));
    await settle(tester);
    await tester.longPress(find.byTooltip('Eraser'));
    await settle(tester);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('out/35_eraser_panel.png'));
  });

  testWidgets('focus mode', (tester) async {
    await openOnLenovo(tester, worksheet);
    await tester.tap(find.byTooltip('Focus: hide the top and bottom bars'));
    await settle(tester);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('out/36_focus_mode.png'));
  });

  testWidgets('study stats and exams', (tester) async {
    await phone(tester, const Size(1600, 1100));
    final now = DateTime.now();
    await tester.runAsync(() async {
      final nb = (await store.loadNotebook(bio.id))!;
      for (var i = 0; i < 9; i++) {
        final d = now.subtract(Duration(days: i));
        nb.studyLog['${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}'] =
            [35, 50, 20, 65, 0, 40, 25, 55, 30][i];
      }
      await store.save(nb);
      await Exam.save(store, [
        Exam(subject: 'Anatomy', date: DateTime(now.year, now.month, now.day + 2), time: 9 * 60, place: 'Hall B'),
        Exam(subject: 'Biochemistry', date: DateTime(now.year, now.month, now.day + 19)),
      ]);
    });
    await tester
        .pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: theme(), home: StatsScreen(store: store)));
    await settle(tester);
    final err = tester.takeException();
    if (err != null) fail('stats: $err');
    await expectLater(find.byType(StatsScreen), matchesGoldenFile('out/37_stats.png'));
    await tester
        .pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: theme(), home: LibraryScreen(store: store)));
    await settle(tester);
    await decodeImages(tester);
    await settle(tester);
    await expectLater(find.byType(LibraryScreen), matchesGoldenFile('out/38_library_streak.png'));
  });

  testWidgets('hand', (tester) async {
    await phone(tester, const Size(1600, 1000));
    addTearDown(() => handwriting.use(HandDoc()));
    final half = writtenHand();
    for (final ch in 'wxyz'.split('')) {
      half.glyphs.remove(ch);
    }
    await tester.runAsync(() => handwriting.use(half));
    await tester
        .pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: theme(), home: HandScreen(store: store)));
    await settle(tester);
    await expectLater(find.byType(HandScreen), matchesGoldenFile('out/39_my_handwriting.png'));
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => handwriting.use(writtenHand()));
    final nb = Notebook(title: 'Physics');
    nb.pages.first.texts.addAll([
      TextBlock(x: 90, y: 96, width: 820, fontSize: 34, bold: true, hand: true, text: 'Springs on a slope'),
      TextBlock(
          x: 90,
          y: 170,
          width: 820,
          fontSize: 24,
          hand: true,
          text: 'A block of mass 2 kg slides down a 30° slope and stops against a spring.\n'
              '• energy at the top = energy in the spring'),
      TextBlock(
          x: 90,
          y: 330,
          width: 700,
          fontSize: 24,
          color: NotebookAi.claudeInk,
          hand: true,
          text: '1. mgh = ½kx²\n2. x = √(2mgh / k) ≈ 0.31 m\n3. Check: the units work out to metres.'),
      TextBlock(x: 90, y: 500, width: 700, fontSize: 24, text: 'The same size in the normal font.'),
    ]);
    await tester.runAsync(() => store.save(nb));
    await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false, theme: theme(), home: NotebookScreen(notebook: nb, store: store)));
    await settle(tester);
    final c = (tester.state(find.byType(NotebookScreen)) as dynamic).c as NotebookController;
    c
      ..setTool(Tool.text)
      ..tapText(const Offset(120, 520));
    await settle(tester);
    await expectLater(find.byType(NotebookScreen), matchesGoldenFile('out/40_text_in_handwriting.png'));
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
  });
}

class _PreviewAudio implements AudioService {
  final _pos = StreamController<int>.broadcast();
  final _playing = StreamController<bool>.broadcast();

  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<void> startRecording(String path) async {}
  @override
  Future<void> stopRecording() async {}
  @override
  Future<void> play(String path, {int fromMs = 0}) async {
    _playing.add(true);
    _pos.add(fromMs);
  }

  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<void> seek(int ms) async {}
  @override
  Stream<int> get positionMs => _pos.stream;
  @override
  Stream<bool> get playing => _playing.stream;
  @override
  Future<void> dispose() async {}
}
