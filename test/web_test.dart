import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/lock.dart' show hashPin;
import 'package:study_app/sync/drive_api.dart';
import 'package:study_app/sync/drive_sync.dart';
import 'package:study_app/web/web_viewer.dart';

import 'fake_drive.dart';

void main() {
  testWidgets('website: sign in, see folders and notebooks, PIN-locked notebook asks for PIN', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final drive = FakeDrive();
    await tester.runAsync(() async {
      final store = LocalStore.at(Directory.systemTemp.createTempSync('web'));
      final sem = Folder(name: 'Semester 1');
      final sci = Folder(name: 'Science', parentId: sem.id);
      await store.saveFolders([sem, sci]);
      await store.save(Notebook(title: 'Physics', folderId: sci.id));
      final secret = Notebook(title: 'Diary');
      await store.save(secret);
      final meta = secret.meta..lockHash = hashPin(secret.id, '1234');
      await store.saveMeta(meta);
      await DriveSync(store, DriveApi(drive.token, client: drive.client)).run();
    });

    var signIns = 0;
    await tester.pumpWidget(NotesWebApp(
      session: WebSession(
          cached: () => null,
          signIn: ({bool chooseAccount = false}) async {
            signIns++;
            return 'tok';
          },
          signOut: () {}),
      apiFor: (t) => DriveApi(t, client: drive.client),
      store: LocalStore.at(Directory.systemTemp.createTempSync('site')),
    ));
    expect(find.text('Sign in with Google'), findsOneWidget);
    await tester.tap(find.text('Sign in with Google'));
    for (var i = 0; i < 300 && find.text('All notebooks').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump();
    }
    expect(signIns, 1);
    expect(find.text('All notebooks'), findsOneWidget);
    expect(find.text('Physics'), findsWidgets);
    expect(find.text('Diary'), findsWidgets);

    // Semester 1 holds Science, which holds Physics.
    await tester.tap(find.text('Semester 1'));
    await tester.pump();
    expect(find.text('Diary'), findsNothing);
    expect(find.text('Physics'), findsWidgets);

    await tester.tap(find.text('All notebooks'));
    await tester.pump();
    await tester.tap(find.text('Diary').last);
    await tester.pumpAndSettle();
    expect(find.text('Diary is locked'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '0000');
    await tester.tap(find.text('Open'));
    await tester.pump();
    expect(find.text('Wrong PIN'), findsOneWidget);
  });
}
