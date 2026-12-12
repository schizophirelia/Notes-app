import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/import/importer.dart';
import 'package:study_app/screens/inbox_sheet.dart';
import 'package:study_app/screens/library_screen.dart';
import 'package:study_app/screens/notebook_screen.dart';
import 'package:study_app/sync/drive_api.dart';
import 'package:study_app/sync/drive_inbox.dart';

import 'fake_drive.dart';

// 1x1 white PNG.
final _png = Uint8List.fromList(const [
  137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, //
  137, 0, 0, 0, 13, 73, 68, 65, 84, 120, 156, 99, 248, 255, 255, 255, 127, 0, 9, 251, 3, 253, 5, 67, 69, 202, 0, 0, //
  0, 0, 73, 69, 78, 68, 174, 66, 96, 130,
]);

LocalStore _store() => LocalStore.at(Directory.systemTemp.createTempSync('inbox'));

void main() {
  late FakeDrive drive;
  late String folder;

  setUp(() {
    drive = FakeDrive();
    folder = drive.addFolder(kInboxFolderName, id: kInboxFolderId);
    drive.addPdf(folder, 'Worksheet 3.pdf', [1, 2, 3], modified: DateTime(2026, 12, 10));
    drive.addPdf(folder, 'Past paper.pdf', [4, 5, 6], modified: DateTime(2026, 12, 12));
    drive.addPdf('elsewhere', 'Not for us.pdf', [7]);
    inboxApi = () => DriveApi(drive.token, client: drive.client);
    connectInboxDrive = () async {};
    inboxConfigured = () => true;
    Importer.testRenderer = (imp, id, path) async {
      final name = await imp.store.addAsset(id, _png, 'png');
      return [imp.pageFor(name, 600, 800)];
    };
  });
  tearDown(() {
    Importer.testRenderer = null;
    DriveInbox.waiting.value = 0;
  });

  test('lists only PDFs in the Notes Inbox, newest first, and remembers imports', () async {
    final store = _store();
    final inbox = DriveInbox(store, inboxApi());
    var pdfs = await inbox.list();
    expect(pdfs.map((p) => p.title), ['Past paper', 'Worksheet 3']);
    expect(DriveInbox.waiting.value, 2);

    expect(await File(await inbox.download(pdfs.first)).readAsBytes(), [4, 5, 6]);
    await inbox.markImported(pdfs.first, 'nb1');
    expect(DriveInbox.waiting.value, 1);
    // The notebook doesn't exist (deleted), so it counts as new again.
    pdfs = await inbox.list();
    expect(pdfs.where((p) => p.isNew).length, 2);
  });

  test('PDFs in Drive subfolders, or tagged with a folder, sort into matching app folders; answer keys pair up',
      () async {
    final store = _store();
    final anatomy = drive.addFolder('Anatomy', parent: folder);
    final prac = drive.addFolder('Practicals', parent: anatomy);
    drive.addPdf(prac, 'Bones sheet.pdf', [1], modified: DateTime(2026, 12, 11));
    drive.addPdf(prac, 'Bones sheet - answers.pdf', [2], modified: DateTime(2026, 12, 11));
    drive.addPdf(folder, 'Cells quiz.pdf', [3], description: 'folder: Biology/Cells');
    drive.addPdf(folder, 'Monkey facts.pdf', [4]);

    final pdfs = await DriveInbox(store, inboxApi()).list();
    final byTitle = {for (final p in pdfs) p.title: p};
    expect(byTitle.keys, isNot(contains('Bones sheet - answers')));
    expect(byTitle['Bones sheet']!.path, ['Anatomy', 'Practicals']);
    expect(byTitle['Bones sheet']!.answers?.name, 'Bones sheet - answers.pdf');
    expect(byTitle['Cells quiz']!.path, ['Biology', 'Cells']);
    expect(byTitle['Monkey facts']!.answers, isNull);
    expect(DriveInbox.answerKeyFor('Monkey.pdf'), isNull);
    expect(DriveInbox.answerKeyFor('Sheet 2 (Mark scheme).pdf'), 'Sheet 2');

    // Folders are made once and reused.
    final a = await sortedFolderFor(store, ['Anatomy', 'Practicals'], 'Bones sheet');
    final b = await sortedFolderFor(store, ['anatomy', 'Practicals'], 'Other');
    expect(a, b);
    final folders = await store.loadFolders();
    final top = folders.firstWhere((f) => f.name == 'Anatomy');
    expect(top.parentId, isNull);
    expect(folders.firstWhere((f) => f.id == a).parentId, top.id);
    // No path: a subject named in the title wins, otherwise Inbox.
    expect(await sortedFolderFor(store, const [], 'Anatomy practical sheet 1'), top.id);
    final inboxId = await sortedFolderFor(store, const [], 'Random handout');
    expect((await store.loadFolders()).firstWhere((f) => f.id == inboxId).name, 'Inbox');
  });

  testWidgets('connect once, then open a PDF from Claude with one tap', (tester) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = _store();
    await tester.pumpWidget(MaterialApp(home: LibraryScreen(store: store)));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
    }

    await tester.tap(find.text('PDFs from Claude'));
    for (var i = 0; i < 20 && find.text('Connect Google Drive').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
    }
    expect(find.text('Connect Google Drive'), findsOneWidget);

    await tester.tap(find.text('Connect Google Drive'));
    for (var i = 0; i < 20 && find.text('Past paper').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
    }
    expect(find.text('Past paper'), findsOneWidget);
    expect(find.text('Worksheet 3'), findsOneWidget);
    expect(find.text('Not for us'), findsNothing);
    expect(find.text('Add all 2'), findsOneWidget);
    expect(find.text('2 new'), findsOneWidget); // sidebar badge
    expect(await tester.runAsync(() => DriveInbox.connected(store)), isTrue);

    await tester.tap(find.text('Open').first);
    for (var i = 0; i < 200 && find.byType(NotebookScreen).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
    }
    expect(find.byType(NotebookScreen), findsOneWidget);
    expect(find.text('Past paper'), findsWidgets);

    final metas = await tester.runAsync(store.listNotebooks);
    expect(metas!.single.title, 'Past paper');
    final folders = await tester.runAsync(store.loadFolders);
    expect(folders!.single.name, 'Inbox');
    expect(metas.single.folderId, folders.single.id);
    expect(DriveInbox.waiting.value, 1);
    await tester.pump(const Duration(seconds: 5));
  });
}
