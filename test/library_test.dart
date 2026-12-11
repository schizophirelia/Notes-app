import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/library_screen.dart';

void main() {
  testWidgets('library shows folders and notebooks, opening a folder filters', (tester) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1;
    final store = LocalStore.at(Directory.systemTemp.createTempSync('lib'));
    final bio = Folder(name: 'Biology');
    await tester.runAsync(() async {
      await store.saveFolders([bio]);
      await store.save(Notebook(title: 'Cells', folderId: bio.id, design: NotebookDesign(coverPattern: 'stripe')));
      await store.save(Notebook(title: 'Diary', design: NotebookDesign(coverColor: 0xFFD81B60)));
    });
    await tester.pumpWidget(MaterialApp(home: LibraryScreen(store: store)));
    for (var i = 0; i < 40 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Diary'), findsWidgets);
    expect(find.text('Biology'), findsWidgets);
    expect(find.text('Cells'), findsNothing); // inside the folder

    await tester.tap(find.text('1 notebook'));
    await tester.pumpAndSettle();
    expect(find.text('Cells'), findsWidgets);
    expect(find.text('Diary'), findsNothing);
  });
}
