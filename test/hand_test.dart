import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/ai/claude.dart';
import 'package:study_app/ai/notebook_ai.dart';
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/data/backup.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/export/page_renderer.dart';
import 'package:study_app/hand/hand_doc.dart';
import 'package:study_app/hand/hand_ttf.dart';
import 'package:study_app/hand/handwriting.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/hand_screen.dart';
import 'package:study_app/screens/notebook_screen.dart';
import 'package:study_app/sync/drive_api.dart';
import 'package:study_app/sync/drive_sync.dart';
import 'package:study_app/theme.dart';
import 'package:study_app/web/drafts.dart';
import 'package:study_app/web/web_notes.dart';

import 'fake_drive.dart';
import 'hand_fixture.dart';

LocalStore tempStore() => LocalStore.at(Directory.systemTemp.createTempSync('hand'));

double widthOf(String text, TextStyle style) {
  final tp = TextPainter(text: TextSpan(text: text, style: style), textDirection: TextDirection.ltr)..layout();
  final w = tp.width;
  tp.dispose();
  return w;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => handwriting.use(HandDoc()));

  group('the letters', () {
    test('come back the same after saving', () {
      final doc = writtenHand()..typed = false;
      final back = HandDoc.fromJson(jsonDecode(jsonEncode(doc.toJson())) as Map<String, dynamic>);
      expect(jsonEncode(back.toJson()), jsonEncode(doc.toJson()));
      expect(back.typed, isFalse);
      expect(back.claude, isTrue);
    });

    test('stand in for characters that were not written, only when they can', () {
      final doc = writtenHand(only: 'abcdefghijklmnopqrstuvwxyz0123456789./-+=\'"');
      for (final ch in 'x²½é−’“…×±≠₂ç ñ•'.split('')) {
        expect(doc.shape(ch), isNotNull, reason: ch);
      }
      expect(doc.shape('∫'), isNull);
      expect(doc.shape('A'), isNull);
      expect(doc.shape('²')!.box!.bottom, lessThan(-0.2));
      expect(doc.shape('²')!.advance, lessThan(doc.shape('2')!.advance));
      final none = HandDoc();
      expect(none.shape('½'), isNull);
      expect(none.shape('é'), isNull);
    });

    test('written too small are brought to the size of typed text', () {
      final big = writtenHand(), small = HandDoc();
      big.glyphs.forEach((ch, g) => small.glyphs[ch] = [
            for (final s in g) [for (final p in s) InkPoint(p.x * 0.7, p.y * 0.7, p.pressure)]
          ]);
      expect(small.shape('x')!.box!.height, closeTo(big.shape('x')!.box!.height, 0.03));
    });

    test('a dot, a bad reading and an empty line do no harm', () {
      final doc = HandDoc()
        ..addStroke('.', const [InkPoint(0.5, 0, 0.5)])
        ..addStroke('a', const [])
        ..addStroke('b', const [InkPoint(0.5, -0.5, 0.5), InkPoint(0.5, -0.5, 0.5)]);
      expect(doc.glyphs.keys, ['.', 'b']);
      expect(buildHandTtf(doc.all(), family: 'T'), isNotEmpty);
    });
  });

  group('the font', () {
    test('has every letter at its own width, in regular and bold', () async {
      final doc = writtenHand();
      await handwriting.use(doc);
      final style = handwriting.style(const TextStyle(fontSize: 100));
      for (final ch in 'aWm3?×²é½'.split('')) {
        expect(widthOf(ch * 4, style), closeTo(doc.shape(ch)!.advance * 400, 3), reason: ch);
        expect(widthOf(ch * 4, style.copyWith(fontWeight: FontWeight.w700)), closeTo(doc.shape(ch)!.advance * 400, 3));
      }
    });

    test('is made quickly enough not to be noticed', () {
      final doc = writtenHand();
      final t = Stopwatch()..start();
      final bytes = buildHandTtf(doc.all(), family: 'T');
      // ignore: avoid_print
      print('font: ${bytes.length ~/ 1024} KB in ${t.elapsedMilliseconds} ms');
      expect(bytes.length, lessThan(1 << 20));
      File('${Directory.systemTemp.path}/hand_test.ttf').writeAsBytesSync(bytes);
      File('${Directory.systemTemp.path}/hand_test_bold.ttf')
          .writeAsBytesSync(buildHandTtf(doc.all(), family: 'T', bold: true));
    });

    test('loads even when only one character was written', () async {
      final loader = FontLoader('one')
        ..addFont(Future.value(ByteData.sublistView(buildHandTtf(writtenHand(only: 'g').all(), family: 'one'))));
      await loader.load();
    });
  });

  test('a page picture shows the handwriting', () async {
    NotePage page() => NotePage(paper: PaperStyle.blank)
      ..texts.add(TextBlock(x: 50, y: 50, text: 'hello world', fontSize: 60, hand: true));
    Future<Uint8List> shot() async => PageRenderer.rgba(await PageRenderer('/none').render(page(), scale: 0.5));
    final plain = await shot();
    await handwriting.use(writtenHand());
    expect(await shot(), isNot(plain));
  });

  test('new text and Claude\'s text follow the two switches', () async {
    final c = NotebookController(Notebook(title: 'n'), tempStore());
    final ai = NotebookAi(c, Claude(c.store), (p, a, {scale = 1}) async => null);
    c.tapText(const Offset(100, 100));
    expect(c.page.texts.last.hand, isFalse, reason: 'no handwriting yet');
    await handwriting.use(writtenHand()..typed = false);
    c.tapText(const Offset(100, 500));
    expect(c.page.texts.last.hand, isFalse);
    expect(ai.addNote('x² = 4').hand, isTrue);
    ai.runTool('add_text', {'text': 'hi'});
    expect(c.page.texts.last.hand, isTrue);
    ai.addFlashcards([('q', 'a')]);
    ai.addPractice([('q', 'a')]);
    expect([for (final p in c.notebook.pages.skip(1)) ...p.texts].every((t) => t.hand), isTrue);
    await handwriting.use(writtenHand()..claude = false);
    expect(ai.addNote('x').hand, isFalse);
    c.tapText(const Offset(700, 60));
    expect(c.page.texts.last.hand, isTrue);
    c.dispose();
  });

  test('a text box keeps its handwriting when saved', () {
    final t = TextBlock(x: 0, y: 0, text: 'a', hand: true);
    expect(TextBlock.fromJson(t.toJson()).hand, isTrue);
    expect(TextBlock(x: 0, y: 0).toJson().containsKey('hand'), isFalse);
  });

  group('syncing', () {
    test('goes to Drive, to the website and to a second tablet; the newest wins', () async {
      final drive = FakeDrive();
      DriveApi api() => DriveApi(drive.token, client: drive.client);
      final one = tempStore(), two = tempStore();
      await one.save(Notebook(title: 'n'));
      Future<SyncResult> sync(LocalStore s) => DriveSync(s, api()).run();
      await sync(one);
      expect(drive.byKey('handwriting'), isNull);

      await one.saveHandwriting(writtenHand());
      expect((await sync(one)).uploaded, 1);
      expect((await sync(one)).uploaded, 0);

      await handwriting.use(HandDoc());
      final web = WebNotes(api(), tempStore(), MemoryDrafts());
      addTearDown(web.dispose);
      await web.load();
      for (var i = 0; i < 100 && !handwriting.ready; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(handwriting.ready, isTrue);

      await sync(two);
      expect((await two.loadHandwriting())!.glyphs.length, writtenHand().glyphs.length);
      expect((await sync(two)).uploaded, 0);

      // Changed on both: the later one stays, on both.
      await one.saveHandwriting((await one.loadHandwriting())!..clear('a'));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await two.saveHandwriting((await two.loadHandwriting())!
        ..clear('b')
        ..claude = false);
      await sync(two);
      await sync(one);
      await sync(two);
      for (final s in [one, two]) {
        final d = (await s.loadHandwriting())!;
        expect((d.glyphs.containsKey('a'), d.glyphs.containsKey('b'), d.claude), (true, false, false));
      }
      await web.check();
      expect(handwriting.doc.claude, isFalse);
    });

    test('a damaged file in Drive is replaced, not followed', () async {
      final drive = FakeDrive();
      final s = tempStore();
      await s.saveHandwriting(writtenHand());
      await DriveSync(s, DriveApi(drive.token, client: drive.client)).run();
      drive.replace('handwriting', utf8.encode('{oops'));
      await DriveSync(s, DriveApi(drive.token, client: drive.client)).run();
      expect((await s.loadHandwriting())!.glyphs, isNotEmpty);
      expect(jsonDecode(utf8.decode(drive.byKey('handwriting')!['content'] as List<int>)), isA<Map>());
    });
  });

  test('is in backups, and a restore keeps newer letters already here', () async {
    final from = tempStore(), to = tempStore();
    await from.save(Notebook(title: 'n'));
    await from.saveHandwriting(writtenHand());
    final zip = await Backup(from).create();
    await Backup(to).restore(zip);
    expect((await to.loadHandwriting())!.glyphs, isNotEmpty);
    expect(handwriting.ready, isTrue);
    await to.saveHandwriting(writtenHand(only: 'abc'));
    await Backup(to).restore(zip);
    expect((await to.loadHandwriting())!.glyphs.length, 3);
  });

  group('the screen', () {
    Future<void> settle(WidgetTester t) async {
      for (var i = 0; i < 12; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> write(WidgetTester t, String ch, {PointerDeviceKind kind = PointerDeviceKind.stylus}) async {
      final at = t.getCenter(find.bySemanticsLabel('Write $ch here'));
      final g = await t.startGesture(at - const Offset(20, 20), kind: kind);
      for (var i = 0; i < 8; i++) {
        await g.moveBy(Offset(5, i.isEven ? 6 : 2));
      }
      await g.up();
      await t.pump();
    }

    testWidgets('keeps what the pen writes; fingers scroll once a pen is used', (t) async {
      t.view
        ..physicalSize = const Size(1280, 800)
        ..devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final store = tempStore();
      await t.pumpWidget(MaterialApp(theme: AppTheme.light(), home: HandScreen(store: store)));
      await settle(t);
      await write(t, 'a', kind: PointerDeviceKind.touch);
      expect(find.text('Small letters  1/26'), findsOneWidget, reason: 'a finger writes until there is a pen');
      await write(t, 'b');
      await write(t, 'b');
      expect(find.text('Small letters  2/26'), findsOneWidget);
      final before = t.getTopLeft(find.bySemanticsLabel('Write c here'));
      await t.timedDragFrom(
          t.getCenter(find.bySemanticsLabel('Write c here')), const Offset(0, -120), const Duration(milliseconds: 300));
      await settle(t);
      expect(find.text('Small letters  2/26'), findsOneWidget);
      expect(t.getTopLeft(find.bySemanticsLabel('Write c here')).dy, lessThan(before.dy));

      await t.tap(find.byTooltip('Write a again'));
      await settle(t);
      final saved = (await t.runAsync(store.loadHandwriting))!;
      expect(saved.glyphs.keys, ['b']);
      expect(saved.glyphs['b'], hasLength(2));

      await t.pumpWidget(const SizedBox());
      await settle(t);
      expect(handwriting.ready, isTrue);
    });

    testWidgets('fits a phone', (t) async {
      t.view
        ..physicalSize = const Size(390, 800)
        ..devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(theme: AppTheme.dark(), home: HandScreen(store: tempStore())));
      await settle(t);
      expect(t.takeException(), isNull);
    });

    testWidgets('the text toolbar puts a box in handwriting and back', (t) async {
      t.view
        ..physicalSize = const Size(1280, 800)
        ..devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final nb = Notebook(title: 'n');
      final box = TextBlock(x: 100, y: 100, text: 'hello');
      nb.pages.first.texts.add(box);
      await t.runAsync(() => handwriting.use(writtenHand()));
      await t.pumpWidget(MaterialApp(theme: AppTheme.light(), home: NotebookScreen(notebook: nb, store: tempStore())));
      await settle(t);
      final c = (t.state(find.byType(NotebookScreen)) as dynamic).c as NotebookController;
      c
        ..setTool(Tool.text)
        ..tapText(const Offset(120, 115));
      await settle(t);
      String? shown() => t.widget<EditableText>(find.byType(EditableText).first).style.fontFamily;
      expect(shown(), isNot(startsWith('Hand-')));
      await t.tap(find.byTooltip('My handwriting'));
      await settle(t);
      expect(box.hand, isTrue);
      expect(shown(), startsWith('Hand-'));
      await t.tap(find.byTooltip('My handwriting'));
      await settle(t);
      expect(box.hand, isFalse);
      await t.pumpWidget(const SizedBox());
      await settle(t);
    });
  });
}
