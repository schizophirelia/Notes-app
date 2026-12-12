import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/audio/audio_service.dart';
import 'package:study_app/audio/transcriber.dart';
import 'package:study_app/audio/transcript_files.dart';
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/notebook_screen.dart';
import 'package:study_app/screens/transcript_sheet.dart';
import 'package:study_app/sync/drive_api.dart';
import 'package:study_app/sync/drive_sync.dart';

import 'fake_drive.dart';

LocalStore tempStore() => LocalStore.at(Directory.systemTemp.createTempSync('tr'));

class FakeTranscriber implements Transcriber {
  final calls = <(String, TranscriptQuality, String)>[];
  Completer<void>? gate;
  @override
  Future<bool> hasModel(TranscriptQuality q) async => q == TranscriptQuality.fast;
  @override
  Future<List<TranscriptLine>> transcribe(String audioPath,
      {TranscriptQuality quality = TranscriptQuality.fast,
      String language = 'auto',
      TranscribeProgress? onProgress}) async {
    calls.add((audioPath, quality, language));
    onProgress?.call('Downloading the speech model', 0.5);
    if (gate != null) await gate!.future;
    return const [TranscriptLine(0, 'Today we look at the cell.'), TranscriptLine(12500, 'The nucleus holds the DNA.')];
  }
}

class FakeAudio implements AudioService {
  final pos = StreamController<int>.broadcast();
  final playCtl = StreamController<bool>.broadcast();
  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<void> startRecording(String path) async {}
  @override
  Future<void> stopRecording() async {}
  @override
  Future<void> play(String path, {int fromMs = 0}) async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<void> seek(int ms) async {}
  @override
  Stream<int> get positionMs => pos.stream;
  @override
  Stream<bool> get playing => playCtl.stream;
  @override
  Future<void> dispose() async {}
}

void main() {
  late FakeTranscriber fake;
  setUp(() => transcriber = fake = FakeTranscriber());
  tearDown(() => transcriber = DeviceTranscriber());

  test('a transcript is saved into the notebook and as a file for Drive', () async {
    final store = tempStore();
    final r =
        Recording(file: 'rec.m4a', name: 'Lecture 3', durationMs: 65000, createdAt: DateTime(2026, 12, 12, 14, 5));
    final nb = Notebook(title: 'Biology', recordings: [r]);
    await store.save(nb);
    await TranscriptionJobs.run(store, nb, r, '/x/rec.m4a', quality: TranscriptQuality.accurate, language: 'en');
    expect(fake.calls.single, ('/x/rec.m4a', TranscriptQuality.accurate, 'en'));
    final saved = (await store.loadNotebook(nb.id))!;
    expect(saved.recordings.single.transcript.map((l) => l.text),
        ['Today we look at the cell.', 'The nucleus holds the DNA.']);
    expect(saved.recordings.single.transcribedAt, isNotNull);
    final text = await TranscriptFiles(store).fileFor(r).readAsString();
    expect(text.split('\n').first, 'Biology – Lecture 3 (12 Dec 2026)');
    expect(text, contains('length 01:05'));
    expect(text, contains('[00:12] The nucleus holds the DNA.'));
    expect(TranscriptionJobs.running(r.id), isFalse);
  });

  test('a notebook open on screen gets the transcript in its own copy', () async {
    final store = tempStore();
    final r = Recording(file: 'rec.m4a');
    final nb = Notebook(title: 'Open', recordings: [r]);
    await store.save(nb);
    final reopened = (await store.loadNotebook(nb.id))!;
    final c = NotebookController(reopened, store);
    await TranscriptionJobs.run(store, nb, r, 'a', quality: TranscriptQuality.fast, language: 'auto');
    expect(reopened.recordings.single.hasTranscript, isTrue);
    expect(nb.recordings.single.hasTranscript, isFalse);
    c.dispose();
  });

  test('transcripts go to the "Notes transcripts" Drive folder as Google Docs', () async {
    final drive = FakeDrive();
    final store = tempStore();
    final api = DriveApi(drive.token, client: drive.client);
    final r = Recording(file: 'rec.m4a', name: 'Lecture 1', transcript: [const TranscriptLine(0, 'Hello class')]);
    final nb = Notebook(title: 'Chem', recordings: [r]);
    await TranscriptFiles(store).save(nb, r);

    expect(await DriveSync(store, api).transcriptsOnly(), 1);
    final folder = drive.files.entries.firstWhere((e) => e.value['name'] == kTranscriptsFolderName);
    final doc = drive.files.values.firstWhere((f) => (f['appProperties'] as Map?)?['kind'] == 'transcript');
    expect(doc['name'], startsWith('Chem – Lecture 1'));
    expect(doc['mimeType'], 'application/vnd.google-apps.document');
    expect(doc['parents'], [folder.key]);
    // Unchanged: not sent again.
    expect(await DriveSync(store, api).transcriptsOnly(), 0);
    // Changed: the same Doc is updated.
    r.transcript.add(const TranscriptLine(4000, 'More'));
    await TranscriptFiles(store).save(nb, r);
    expect(await DriveSync(store, api).transcriptsOnly(), 1);
    expect(drive.files.values.where((f) => (f['appProperties'] as Map?)?['kind'] == 'transcript'), hasLength(1));
    // Recording deleted: its Doc goes to the Drive trash.
    await TranscriptFiles(store).remove(r);
    await DriveSync(store, api).transcriptsOnly();
    expect(drive.files.values.where((f) => (f['appProperties'] as Map?)?['kind'] == 'transcript').single['trashed'],
        isTrue);
  });

  testWidgets('Transcribe in the audio bar, then read the transcript and put it on a page', (tester) async {
    tester.view.physicalSize = const Size(2944, 1840);
    tester.view.devicePixelRatio = 2.2;
    addTearDown(tester.view.reset);
    audioServiceFactory = FakeAudio.new;
    final store = tempStore();
    final r = Recording(file: 'rec.m4a', name: 'Lecture 3', durationMs: 30000);
    final nb = Notebook(title: 'Bio', recordings: [r]);
    await tester.runAsync(() => store.save(nb));
    await tester.pumpWidget(MaterialApp(home: NotebookScreen(notebook: nb, store: store)));
    await tester.pumpAndSettle();
    final c = (tester.state(find.byType(NotebookScreen)) as dynamic).c as NotebookController;

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Record audio'));
    await tester.pumpAndSettle();
    expect(find.text('Transcribe'), findsOneWidget);

    fake.gate = Completer();
    await tester.tap(find.text('Transcribe'));
    await tester.pumpAndSettle();
    expect(find.text('Transcribe recording'), findsOneWidget);
    expect(find.text('Fast'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Transcribe'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Downloading the speech model 50%'), findsOneWidget);

    fake.gate!.complete();
    for (var i = 0; i < 100 && TranscriptionJobs.running(r.id); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pump();
    expect(find.text("Transcript"), findsOneWidget);

    await tester.tap(find.text('Transcript'));
    await tester.pumpAndSettle();
    expect(find.text('The nucleus holds the DNA.'), findsOneWidget);
    expect(find.text('00:12'), findsOneWidget);
    final pages = c.notebook.pages.length;
    await tester.tap(find.text('Add to a new page'));
    await tester.pumpAndSettle();
    expect(c.notebook.pages.length, pages + 1);
    expect(c.page.texts.single.text, contains('[00:12] The nucleus holds the DNA.'));
    expect(c.page.title, 'Lecture 3 transcript');
  });
}
