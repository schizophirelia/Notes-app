import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/design_sheet.dart';

void main() {
  for (final size in const [Size(1600, 1100), Size(800, 1280)]) {
    testWidgets('design sheet lays out and returns choices at $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      DesignResult? result;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (ctx) => TextButton(
            onPressed: () async => result = await DesignSheet.show(ctx),
            child: const Text('go'),
          ),
        ),
      ));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Chemistry');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tester.ensureVisible(find.text('Grid'));
      await tester.tap(find.text('Grid'));
      await tester.scrollUntilVisible(find.text('Landscape'), 100, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Landscape'));
      await tester.pump();
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      expect(result!.title, 'Chemistry');
      expect(result!.design.paper, PaperStyle.grid);
      expect(result!.design.landscape, isTrue);
      expect(result!.design.newPage().width, kPageHeight);
    });
  }
}
