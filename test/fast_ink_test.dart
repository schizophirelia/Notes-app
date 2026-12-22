import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/canvas/native_ink.dart';
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/notebook_screen.dart';

void main() {
  const ch = MethodChannel('notes/ink');
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, (call) async {
      calls.add(call);
      return call.method == 'available' ? true : null;
    });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, null);
    NativeInk.instance.available = false;
  });

  Future<NotebookController> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(2944, 1840);
    tester.view.devicePixelRatio = 2.2;
    addTearDown(tester.view.reset);
    final nb = Notebook(title: 'Fast');
    final store = LocalStore.at(Directory.systemTemp.createTempSync('fast'));
    await tester.pumpWidget(MaterialApp(home: NotebookScreen(notebook: nb, store: store)));
    await tester.pumpAndSettle();
    NativeInk.instance.available = true;
    return (tester.state(find.byType(NotebookScreen)) as dynamic).c as NotebookController;
  }

  Future<TestGesture> write(WidgetTester tester, {PointerDeviceKind kind = PointerDeviceKind.stylus}) async {
    final mid = tester.getCenter(find.byType(NotebookScreen));
    final g = await tester.startGesture(mid, kind: kind);
    for (var i = 1; i <= 5; i++) {
      await g.moveTo(mid + Offset(i * 12.0, 3));
      await tester.pump();
    }
    return g;
  }

  testWidgets('a pen stroke is drawn by fast ink, and cleared once the page shows it', (tester) async {
    final c = await open(tester);
    final g = await write(tester);
    expect(c.liveIsNative, isTrue);
    final begin = calls.singleWhere((m) => m.method == 'begin');
    final args = begin.arguments as Map;
    expect(args['color'], c.penColor);
    expect(args['widthPx'], greaterThan(0));
    expect(calls.where((m) => m.method == 'done'), isEmpty);
    await g.up();
    await tester.pump();
    await tester.pump();
    expect(c.liveIsNative, isFalse);
    expect(c.page.strokes, hasLength(1));
    expect(calls.where((m) => m.method == 'done'), hasLength(1));
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('no fast ink for the highlighter, the eraser end, or when it is turned off', (tester) async {
    final c = await open(tester);
    c.setTool(Tool.highlighter);
    await (await write(tester)).up();
    await tester.pump(const Duration(milliseconds: 100));
    await (await write(tester, kind: PointerDeviceKind.invertedStylus)).up();
    await tester.pump(const Duration(milliseconds: 100));
    c.setTool(Tool.pen);
    c.toggleFastInk();
    expect(c.fastInk, isFalse);
    await (await write(tester)).up();
    await tester.pump(const Duration(seconds: 2));
    expect(calls.where((m) => m.method == 'begin'), isEmpty);
    c.toggleFastInk();
  });

  testWidgets('a stroke that becomes a clean shape is taken back from fast ink', (tester) async {
    final c = await open(tester);
    c.shapeSnap = true;
    final mid = tester.getCenter(find.byType(NotebookScreen));
    final g = await tester.startGesture(mid, kind: PointerDeviceKind.stylus);
    for (var i = 1; i <= 20; i++) {
      await g.moveTo(mid + Offset(i * 15.0, 0));
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(c.liveIsNative, isTrue);
    await tester.pump(const Duration(milliseconds: NotebookController.snapHoldMs + 100));
    expect(calls.where((m) => m.method == 'drop'), hasLength(1));
    expect(c.liveIsNative, isFalse);
    await g.up();
    await tester.pump(const Duration(seconds: 2));
  });
}
