import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/audio/audio_controller.dart';
import 'package:study_app/audio/audio_service.dart';
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/notebook_screen.dart';
import 'package:study_app/sync/drive_api.dart';
import 'package:study_app/sync/drive_sync.dart';
import 'package:study_app/theme.dart';

import 'fake_drive.dart';

class FakeAudio implements AudioService {
  final pos = StreamController<int>.broadcast(sync: true);
  final playCtl = StreamController<bool>.broadcast(sync: true);
  final log = <String>[];
  (String, int)? played;

  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<void> startRecording(String path) async => log.add('start');
  @override
  Future<void> stopRecording() async {
    await Future<void>.delayed(Duration.zero);
    log.add('stop');
  }

  @override
  Future<void> play(String path, {int fromMs = 0}) async {
    played = (path, fromMs);
    playCtl.add(true);
  }

  @override
  Future<void> pause() async => playCtl.add(false);
  @override
  Future<void> resume() async {}
  @override
  Future<void> seek(int ms) async {}
  @override
  Stream<int> get positionMs => pos.stream;
  @override
  Stream<bool> get playing => playCtl.stream;
  @override
  Future<void> dispose() async => log.add('dispose');
}

class _NoSound extends FakeAudio {
  @override
  Future<void> play(String path, {int fromMs = 0}) async => throw Exception('no file');
}

/// A letter: a short upright stroke at [x] written [ms] into recording [id].
Stroke letter(double x, int ms, {double y = 200, String? id = 'r', StrokeTool tool = StrokeTool.pen}) => Stroke(
      points: [for (var i = 0; i <= 6; i++) InkPoint(x + i * 2, y + i * 5, 0.5)],
      color: 0xFF111111,
      width: 3,
      tool: tool,
      audioId: id,
      audioMs: id == null ? null : ms,
    );

class _SlowStart extends FakeAudio {
  @override
  Future<void> startRecording(String path) async {
    log.add('start');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  late LocalStore store;
  setUp(() => store = LocalStore.at(Directory.systemTemp.createTempSync('audsync')));

  Notebook lecture() =>
      Notebook(title: 'Lecture', recordings: [Recording(id: 'r', file: 'rec.m4a', durationMs: 90000)]);

  group('typed text remembers when it was typed', () {
    TextBlock type(TextBlock t, String s, int ms, {String? id = 'r'}) {
      for (final ch in s.split('')) {
        t.retext(t.text + ch, audioId: id, ms: id == null ? null : ms);
      }
      return t;
    }

    List<(String, int)> spans(TextBlock t) => [for (final a in t.audio) (t.text.substring(a.start, a.end), a.ms)];

    test('each word keeps the moment its first letter was typed', () {
      final t = TextBlock(x: 0, y: 0);
      type(t, 'cells ', 1000);
      type(t, 'divide', 5000);
      expect(spans(t), [('cells ', 1000), ('divide', 5000)]);
      expect(t.audioAt(7)!.ms, 5000);
      expect(t.audioAt(12), isNull);
    });

    test('editing afterwards moves the words along with their moments', () {
      final t = TextBlock(x: 0, y: 0);
      type(t, 'cells ', 1000);
      type(t, 'divide', 5000);
      t.retext('All cells divide'); // not recording any more
      expect(spans(t), [('cells ', 1000), ('divide', 5000)]);
      t.retext('All cels divide');
      expect(spans(t), [('cels ', 1000), ('divide', 5000)]);
      t.retext('All cells divide'); // typo fixed: still the same word
      expect(spans(t), [('cells ', 1000), ('divide', 5000)]);
      t.retext('All cells');
      expect(spans(t), [('cells', 1000)]);
      t.retext('');
      expect(t.audio, isEmpty);
    });

    test('text typed when nothing records has no moment', () {
      final t = type(TextBlock(x: 0, y: 0), 'plain', 0, id: null);
      expect(t.audio, isEmpty);
      expect(t.toJson().containsKey('audio'), isFalse);
    });

    test('bullets on and off keep every line on its moment', () {
      final nb = lecture();
      final c = NotebookController(nb, store);
      final t = TextBlock(x: 0, y: 0);
      type(t, 'one\n', 1000);
      type(t, 'two', 9000);
      c.page.texts.add(t);
      c.selection = {t.id};
      c.formatText(toggleBullets: true);
      expect(t.text, '• one\n• two');
      expect(t.audioAt(t.text.indexOf('two'))!.ms, 9000);
      c.formatText(toggleBullets: true);
      expect(t.text, 'one\ntwo');
      expect(t.audioAt(0)!.ms, 1000);
      expect(t.audioAt(4)!.ms, 9000);
      c.dispose();
    });

    test('saved and loaded; older and damaged notebooks open too', () {
      final t = type(TextBlock(x: 0, y: 0), 'cells', 1000);
      final j = jsonDecode(jsonEncode(t.toJson())) as Map<String, dynamic>;
      expect(TextBlock.fromJson(j).audioAt(2)!.ms, 1000);
      expect(TextBlock.fromJson({...j}..remove('audio')).audio, isEmpty);
      expect(
          TextBlock.fromJson({
            ...j,
            'audio': [
              [0, 'x'],
              null,
              [3, 1, 'r', 5]
            ]
          }).audio,
          isEmpty);
    });
  });

  test('a tap finds the whole word, not just the letter or the next word', () {
    final nb = lecture();
    final c = NotebookController(nb, store);
    c.page.strokes.addAll([
      for (var i = 0; i < 4; i++) letter(100 + i * 18, 20000 + i * 400),
      for (var i = 0; i < 4; i++) letter(210 + i * 18, 22500 + i * 400), // the next word
      letter(154, 70000), // squeezed in much later
      letter(100, 60000, tool: StrokeTool.highlighter),
      letter(500, 5000, id: null),
      letter(700, 5000, id: 'gone'),
    ]);
    final m = c.inkMomentAt(const Offset(160, 215))!;
    expect(m.ms, 20000);
    expect(m.box.left, lessThan(100));
    expect(m.box.right, inInclusiveRange(160, 200));
    expect(c.inkMomentAt(const Offset(220, 215))!.ms, 22500);
    expect(c.inkMomentAt(const Offset(505, 215)), isNull, reason: 'not written during a recording');
    expect(c.inkMomentAt(const Offset(705, 215)), isNull, reason: 'its recording is not in this notebook');
    c.dispose();
  });

  test('playing a word marks it, then follows the writing', () async {
    final nb = lecture();
    final c = NotebookController(nb, store);
    c.page.strokes.addAll([letter(100, 20000), letter(400, 26000)]);
    final fake = FakeAudio();
    final a = AudioController(c, fake, '/x');
    await a.playMoment(c.inkMomentAt(const Offset(102, 205))!);
    expect(fake.played!.$2, 18000);
    fake.pos.add(18200);
    expect(c.playingWord!.$2.left, closeTo(98.5, 1));
    expect(c.replayId, isNull, reason: 'one word must not fade the rest');
    fake.pos.add(26500);
    expect(c.playingWord!.$2.left, closeTo(398.5, 1));
    fake.pos.add(40000);
    expect(c.playingWord, isNull);
    await a.pause();
    await a.togglePlay();
    fake.pos.add(21000);
    expect(c.replayId, 'r');
    a.dispose();
    c.dispose();
  });

  test('a recording whose sound is missing says so', () async {
    final nb = lecture();
    final c = NotebookController(nb, store);
    final a = AudioController(c, _NoSound(), '/x');
    await a.togglePlay();
    expect(a.error, 'There is no sound saved for "Recording".');
    a.dispose();
    c.dispose();
  });

  test('handwriting turned into text still plays', () async {
    final nb = lecture();
    final c = NotebookController(nb, store);
    c.page.strokes.addAll([letter(100, 20000), letter(118, 20500)]);
    await c.convertPageToText((_) async => 'cell');
    expect(c.page.texts.single.audioAt(1)!.ms, 20000);
    c.dispose();
  });

  test('leaving the notebook while recording keeps the recording', () async {
    final nb = Notebook(title: 'Left early');
    final c = NotebookController(nb, store);
    final fake = FakeAudio();
    final a = AudioController(c, fake, store.assetsDir(nb.id).path);
    await a.startRecording();
    c.beginStroke(const Offset(100, 100), 0.5);
    c.extendStroke(const Offset(200, 120), 0.5);
    c.endStroke();
    final file = a.recording!.file;
    expect(LocalStore.unfinishedAssets, contains(file));
    a.dispose();
    c.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(fake.log, ['start', 'stop', 'dispose']);
    expect(LocalStore.unfinishedAssets, isNot(contains(file)));
    final saved = (await store.loadNotebook(nb.id))!;
    expect(saved.recordings.single.file, file);
    expect(saved.pages.first.strokes.single.audioId, saved.recordings.single.id);
  });

  test('leaving while recording keeps the recording even when nothing was written', () async {
    final nb = Notebook(title: 'Only listening');
    await store.save(nb);
    final c = NotebookController(nb, store);
    final a = AudioController(c, FakeAudio(), store.assetsDir(nb.id).path);
    await a.startRecording();
    a.dispose();
    c.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect((await store.loadNotebook(nb.id))!.recordings, hasLength(1));
  });

  test('a double tap on Record, and leaving while the microphone starts', () async {
    final nb = Notebook(title: 'Quick');
    final c = NotebookController(nb, store);
    final fake = _SlowStart();
    final a = AudioController(c, fake, store.assetsDir(nb.id).path);
    final both = [a.startRecording(), a.startRecording()];
    await Future<void>.delayed(const Duration(milliseconds: 5));
    a.dispose();
    c.dispose();
    expect(await Future.wait(both), [false, false]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(fake.log, ['start', 'stop', 'dispose'], reason: 'the microphone is off again');
    expect(LocalStore.unfinishedAssets, isEmpty);
  });

  test('a recording replaced by a sync can still be deleted', () async {
    final nb = lecture();
    final c = NotebookController(nb, store);
    final a = AudioController(c, FakeAudio(), '/x');
    final before = nb.recordings.single;
    await a.select(before);
    nb.recordings = [Recording(id: 'r', file: 'rec.m4a', durationMs: 90000, name: 'Renamed')];
    expect(a.current!.name, 'Renamed');
    await a.delete(before);
    expect(nb.recordings, isEmpty);
    expect(a.current, isNull);
    a.dispose();
    c.dispose();
  });

  test('Drive sync waits for a recording to finish before copying it', () async {
    final nb = Notebook(title: 'Syncing');
    await store.save(nb);
    final dir = store.assetsDir(nb.id)..createSync(recursive: true);
    File('${dir.path}/rec_1.m4a').writeAsBytesSync([1, 2, 3]);
    final drive = FakeDrive();
    final api = DriveApi(drive.token, client: drive.client);
    LocalStore.unfinishedAssets.add('rec_1.m4a');
    await DriveSync(store, api).run();
    expect(drive.byKey('asset:${nb.id}/rec_1.m4a'), isNull);
    LocalStore.unfinishedAssets.remove('rec_1.m4a');
    await DriveSync(store, api).run();
    expect(drive.byKey('asset:${nb.id}/rec_1.m4a'), isNotNull);
  });

  testWidgets('tapping a word offers to play it, and plays at once with the audio bar open', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fake = FakeAudio();
    audioServiceFactory = () => fake;
    addTearDown(() => audioServiceFactory = DeviceAudioService.new);
    final nb = lecture();
    nb.recordings.single.transcript = const [TranscriptLine(0, 'Welcome'), TranscriptLine(17000, 'Cells divide')];
    nb.pages.first.strokes.addAll([letter(300, 20000), letter(318, 20300)]);
    nb.pages.first.texts.add(TextBlock(x: 300, y: 330, text: 'photosynthesis happens')
      ..audio = const [AudioSpan(0, 15, 'r', 40000), AudioSpan(15, 22, 'r', 44000)]);
    await tester.pumpWidget(MaterialApp(theme: AppTheme.light(), home: NotebookScreen(store: store, notebook: nb)));
    await tester.pump(const Duration(milliseconds: 400));

    Offset onScreen(Offset page) {
      // The typed text's place on screen gives the page's position and scale.
      final box = tester.renderObject<RenderBox>(find.text('photosynthesis happens'));
      final o = box.localToGlobal(Offset.zero), s = box.localToGlobal(const Offset(100, 0)).dx - o.dx;
      return o + (page - const Offset(304, 334)) * (s / 100);
    }

    Future<void> tap(Offset page) async {
      await tester.tapAt(onScreen(page), kind: PointerDeviceKind.touch);
      await tester.pump(const Duration(milliseconds: 50));
    }

    await tap(const Offset(306, 215));
    expect(fake.played, isNull);
    await tester.tap(find.text('Play 00:20'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(fake.played!.$2, 18000);
    fake.pos.add(18000);
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Cells divide'), findsOneWidget);
    expect(find.byKey(const ValueKey('playing-word')), findsOneWidget);

    // The bar is open now: a typed word plays straight away.
    await tap(const Offset(330, 350));
    expect(fake.played!.$2, 38000);
    final box = tester.renderObject<RenderBox>(find.text('photosynthesis happens'));
    await tester.tapAt(box.localToGlobal(Offset(textWidth(tester) - 10, 12)), kind: PointerDeviceKind.touch);
    await tester.pump(const Duration(milliseconds: 50));
    expect(fake.played!.$2, 42000);

    // Closing the bar stops the sound and the highlight.
    await tester.tap(find.byTooltip('Close audio'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('playing-word')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });
}

/// How wide the typed line is drawn.
double textWidth(WidgetTester t) {
  final w = t.widget<Text>(find.text('photosynthesis happens'));
  final tp = TextPainter(
      text: TextSpan(
          text: w.data,
          style: DefaultTextStyle.of(t.element(find.text('photosynthesis happens'))).style.merge(w.style)),
      textDirection: TextDirection.ltr)
    ..layout();
  return tp.width;
}
