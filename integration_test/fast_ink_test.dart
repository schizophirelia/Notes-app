// Fast ink on the Android emulator (see .github/scripts/inkshots.sh): pen
// events go through the real Android path (MainActivity -> NativeInk ->
// Flutter), and the run takes screenshots mid-stroke and after.
// ignore_for_file: avoid_print
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:study_app/canvas/native_ink.dart';
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/main.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/notebook_screen.dart';
import 'package:study_app/screens/sync_sheet.dart' show AutoSync;

Future<void> wait(WidgetTester t, int ms) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // The pen events here come from Android, like a real pen's: let them reach the app.
  binding.shouldPropagateDevicePointerEvents = true;

  testWidgets('fast ink draws the pen stroke and hands it to the page', (t) async {
    AutoSync.active = false;
    final store = await LocalStore.open();
    final nb = Notebook(title: 'Fast ink test');
    await store.save(nb);
    await t.pumpWidget(StudyApp(store: store));
    await wait(t, 3000);
    await t.tap(find.text('Fast ink test').first);
    await wait(t, 2000);
    final c = (t.state(find.byType(NotebookScreen)) as dynamic).c as NotebookController;
    await NativeInk.instance.init();
    print('INK available: ${NativeInk.instance.available}');
    expect(NativeInk.instance.available, isTrue);
    c.setColor(0xFFE53935); // red, easy to find in the screenshots
    c.setWidth(6);
    c.shapeSnap = false; // the slow emulator pauses mid-stroke, which would snap it to a shape
    await wait(t, 300);

    final dpr = t.view.devicePixelRatio;
    final mid = t.getCenter(find.byType(NotebookScreen));
    // Above the middle, where a system pop-up on the emulator can't hide it.
    final size = t.getSize(find.byType(NotebookScreen));
    Offset px(double dx, double dy) => (mid + Offset(dx, dy - size.height * 0.22)) * dpr;
    var p = px(-200, 0);
    await NativeInk.instance.testEvent(0, p.dx, p.dy);
    for (var i = 1; i <= 40; i++) {
      p = px(-200 + i * 10.0, 40 * (i % 10 < 5 ? (i % 5) / 5 : 1 - (i % 5) / 5));
      await NativeInk.instance.testEvent(2, p.dx, p.dy, pressure: 0.6);
      await t.pump(const Duration(milliseconds: 8));
    }
    await wait(t, 200);
    final during = await NativeInk.instance.stats();
    print('INK during: $during, liveIsNative ${c.liveIsNative}, live points ${c.liveStroke?.points.length}');
    expect(during['begins'], 1);
    expect(during['segments'] as int, greaterThan(20));
    expect(c.liveIsNative, isTrue);
    print('INKSHOT_MID');
    await wait(t, 4000);

    await NativeInk.instance.testEvent(1, p.dx, p.dy);
    await wait(t, 1000);
    final after = await NativeInk.instance.stats();
    print('INK after: $after, strokes ${c.page.strokes.length}');
    expect(c.page.strokes, hasLength(1));
    expect(c.page.strokes.single.color, 0xFFE53935);
    expect(after['onScreen'], isFalse);
    print('INKSHOT_AFTER');
    await wait(t, 4000);

    // A pen tap on the toolbar isn't ink: nothing is drawn for it.
    final undo = t.getCenter(find.byTooltip('Undo').first) * dpr;
    await NativeInk.instance.testEvent(0, undo.dx, undo.dy);
    await NativeInk.instance.testEvent(1, undo.dx, undo.dy);
    await wait(t, 800);
    final tap = await NativeInk.instance.stats();
    print('INK after toolbar tap: $tap, strokes ${c.page.strokes.length}');
    expect(tap['begins'], 1);
    expect(tap['onScreen'], isFalse);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
