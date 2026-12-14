import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/canvas/notebook_controller.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/math/calculator.dart';
import 'package:study_app/math/ink_layout.dart';
import 'package:study_app/math/latex_to_calc.dart';
import 'package:study_app/math/math_engine.dart';
import 'package:study_app/math/math_reader.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/calc_sheet.dart';
import 'package:study_app/screens/notebook_screen.dart';

class FakeReader implements MathReader {
  FakeReader(this.latex, {this.has = true});
  final String latex;
  bool has;
  int downloads = 0;
  List<Stroke>? got;

  @override
  Future<bool> hasModel() async => has;

  @override
  Future<void> download({void Function(double)? onProgress}) async {
    downloads++;
    onProgress?.call(1);
    has = true;
  }

  @override
  Future<String> read(List<Stroke> ink) async {
    got = ink;
    return latex;
  }
}

class FakeEngine implements MathEngine {
  FakeEngine(this.answers);
  final Map<String, CalcResult> answers;
  final asked = <String>[];

  @override
  Future<CalcResult> run(String expr) async {
    asked.add(expr);
    return answers[expr] ?? const CalcResult(ok: false, error: 'unknown');
  }
}

void main() {
  test('handwritten maths in LaTeX becomes a question for the engine', () {
    String e(String l) => latexToCalc(l).expr;
    CalcKind k(String l) => latexToCalc(l).kind;
    expect(e(r'\int _ { 0 } ^ { 3 } x ^ { 2 } d x'), 'defint((x)^(2),0,3,x)');
    expect(k(r'\int _ { 0 } ^ { 3 } x ^ { 2 } d x'), CalcKind.definiteIntegral);
    expect(e(r'\int x \sin x d x'), 'integrate(x*sin(x),x)');
    expect(e(r'\int_1^e \frac{1}{x} \mathrm{d}x'), 'defint(((1)/(x)),1,e,x)');
    expect(e(r'\frac { d } { d x } x ^ { 3 } \sin x'), 'diff((x)^(3)*sin(x),x)');
    expect(e(r'\frac { d ^ { 2 } } { d x ^ { 2 } } x ^ { 4 }'), 'diff((x)^(4),x,2)');
    expect(e(r'\lim _ { x \to \infty } \frac { 1 } { x }'), 'limit(((1)/(x)),x,Infinity)');
    // "i" would be the imaginary unit, so the sum counts with another letter.
    expect(e(r'\sum _ { i = 1 } ^ { 1 0 } i ^ { 2 }'), 'sum((kk)^(2),kk,1,10)');
    final q = latexToCalc('x ^ { 2 } - 5 x + 6 = 0');
    expect(q.kind, CalcKind.solve);
    expect(q.expr, 'solve(((x)^(2)-5*x+6)-(0),x)');
    expect(q.variable, 'x');
    expect(e(r'\frac { 1 } { 2 } + \frac { 1 } { 3 } ='), '((1)/(2))+((1)/(3))'); // trailing "=" asks for the value
    expect(e(r'\sqrt [ 3 ] { 2 7 } + 1 2 \times 3 . 5'), 'nthroot(27,3)+12*3.5');
    expect(e(r'\sin ^ { 2 } 3 + \log _ { 2 } 8'), '(sin(3))^(2)+(log(8)/log(2))');
    expect(e(r'\tan ^ { - 1 } ( 1 )'), 'atan((1))');
    expect(e(r'| - 3 | + \left( 2 + 1 \right) ^ { 2 }'), 'abs((-3))+((2+1))^(2)');
    expect(() => latexToCalc(r'\weird x'), throwsA(isA<LatexError>()));
  });

  test('basic sums written by hand read right', () {
    String e(String l) => latexToCalc(l).expr;
    expect(e(r'2 + 3 \times 4'), '2+3*4');
    expect(e('2+3x4'), '2+3*4'); // x between numbers means times
    expect(e('3 x 4 ='), '3*4');
    expect(e(r'\frac { 3 } { 4 } + \frac { 1 } { 2 }'), '((3)/(4))+((1)/(2))');
    expect(e('2 ^ { 1 0 }'), '(2)^(10)');
    expect(e(r'\sqrt { 1 6 }'), 'sqrt(16)');
    expect(e(r'1 2 \div 4'), '12/4');
    expect(e('1 2 : 4'), '12/4');
    expect(e(r'5 0 \% \times 8'), '50/100*8');
    expect(e(r'2 , 5 \times 2'), '2.5*2');
    expect(e(r'2 {,} 5'), '2.5');
    expect(latexToCalc('2+3x4').kind, CalcKind.value);
    expect(latexToCalc('2x+3').kind, CalcKind.simplify); // still algebra
  });

  test('answers are written the way you would write them', () {
    expect(formatDecimal('0.7468241547999761281'), '0.7468241548');
    expect(formatDecimal('2.9999999999999995559'), '3');
    expect(formatDecimal('[2,-2]'), '2, -2');
    expect(prettyMath('(1/3)*x^3'), '(1/3)·x³');
    expect(prettyMath('3*sin(x)*x^2+cos(x)*x^3'), '3sin(x)·x² + cos(x)·x³');
    expect(prettyMath('-cos(x)*x+sin(x)'), '-cos(x)·x + sin(x)');
    CalcResult r(String exact, [String? dec]) => CalcResult(ok: true, exact: exact, decimal: dec);
    expect(formatAnswer(latexToCalc(r'\int_0^3 x^2 dx'), r('9', '9')), '= 9');
    expect(
        formatAnswer(latexToCalc(r'\frac{1}{2}+\frac{1}{3}'), r('5/6', '0.8333333333333333')), '= 5/6 ≈ 0.8333333333');
    expect(formatAnswer(latexToCalc(r'\log_2 8'), r('log(2)^(-1)*log(8)', '2.9999999999999995559')), '≈ 3');
    expect(formatAnswer(latexToCalc('x^2-5x+6=0'), r('[2,3]', '[2,3]')), 'x = 2, 3');
    expect(formatAnswer(latexToCalc(r'\int x \sin x dx'), r('-cos(x)*x+sin(x)')), '= -cos(x)·x + sin(x) + C');
    expect(formatAnswer(latexToCalc('x^2+1=0'), r('[]')), 'no solution');
  });

  test('the reader gets the ink cropped, scaled to 384 and normalised like its training pictures', () async {
    final ink = [
      Stroke(points: [InkPoint(100, 100, 0.5), InkPoint(300, 120, 0.5)], color: 0xFF000000, width: 3),
    ];
    final px = await mathPixels(ink);
    const n = kMathImageSize;
    expect(px.length, 3 * n * n);
    expect(px[0], closeTo((0 - 0.7931) / 0.1738, 0.01)); // black padding top-left (wide picture)
    final mid = (n ~/ 2) * n;
    expect(px[mid + 10], closeTo((1 - 0.7931) / 0.1738, 0.01)); // white paper beside the line
    expect(px.sublist(mid, mid + n).any((v) => v < 0), isTrue); // the ink itself
  });

  test('a question goes from LaTeX to an answer', () async {
    final engine =
        FakeEngine({'defint((x)^(2),0,3,x)': const CalcResult(ok: true, exact: '9', decimal: '9', tex: '9')});
    final calc = await calculateLatex(r'\int _ { 0 } ^ { 3 } x ^ { 2 } d x', engine: engine);
    expect(calc.ok, isTrue);
    expect(calc.answerText, '= 9');
    final bad = await calculateLatex(r'\weird', engine: engine);
    expect(bad.ok, isFalse);
    expect(bad.error, contains('doesn\'t know'));
  });

  testWidgets('circle maths, tap Calculate, and the answer is written beside it', (tester) async {
    tester.view.physicalSize = const Size(2944, 1840);
    tester.view.devicePixelRatio = 2.2;
    addTearDown(tester.view.reset);
    final reader = FakeReader(r'\int _ { 0 } ^ { 3 } x ^ { 2 } d x', has: false);
    final engine =
        FakeEngine({'defint((x)^(2),0,3,x)': const CalcResult(ok: true, exact: '9', decimal: '9', tex: '9')});
    mathReader = reader;
    mathEngine = engine;
    final nb = Notebook(title: 'Calc');
    final ink = Stroke(points: [InkPoint(100, 100, 0.5), InkPoint(200, 140, 0.5)], color: 0xFF000000, width: 2.5);
    nb.pages.first.strokes.add(ink);
    final store = LocalStore.at(Directory.systemTemp.createTempSync('calc'));
    await tester.pumpWidget(MaterialApp(home: NotebookScreen(notebook: nb, store: store)));
    await tester.pumpAndSettle();
    final c = (tester.state(find.byType(NotebookScreen)) as dynamic).c as NotebookController;
    c.selection = {ink.id};
    c.changed();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('calculate')));
    await tester.pumpAndSettle();
    expect(find.text('Set up the calculator'), findsOneWidget); // the reader isn't on the tablet yet
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    expect(reader.downloads, 1);
    expect(reader.got, [ink]);
    expect(find.byKey(const ValueKey('calc-answer')), findsOneWidget);
    expect(find.text('= 9'), findsOneWidget);

    await tester.tap(find.text('Write on page'));
    await tester.pumpAndSettle();
    final t = c.page.texts.single;
    expect(t.text, '= 9');
    expect(t.color, kCalcInk);
    expect(t.x, greaterThan(200)); // to the right of the maths
  });

  test('the two readers: digits from the strokes, integrals from the picture', () {
    expect(chooseReading('2 + 3 x 9', r'2+3 \times 4'), r'2+3 \times 4');
    expect(chooseReading(r'\int _ { 0 } ^ { 3 } x ^ { 2 } d x', 'S03x2dx'), r'\int _ { 0 } ^ { 3 } x ^ { 2 } d x');
    expect(chooseReading(r'\frac { 3 } { 4 }', r'\weird'), r'\frac { 3 } { 4 }');
    expect(chooseReading(r'\weird', r'\frac{3}{4}'), r'\frac{3}{4}');
  });

  testWidgets('when the readers disagree, the other reading is one tap away', (tester) async {
    tester.view.physicalSize = const Size(2944, 1840);
    tester.view.devicePixelRatio = 2.2;
    addTearDown(tester.view.reset);
    final engine = FakeEngine({
      '2+3*4': const CalcResult(ok: true, exact: '14', decimal: '14', tex: '14'),
      '2+3*9': const CalcResult(ok: true, exact: '29', decimal: '29', tex: '29'),
    });
    mathReader = HybridMathReader(FakeReader('2 + 3 x 9'), InkLayoutReader((_) async => ['2+3x4']));
    mathEngine = engine;
    final nb = Notebook(title: 'Calc');
    final ink = Stroke(points: [InkPoint(100, 100, 0.5), InkPoint(200, 140, 0.5)], color: 0xFF000000, width: 2.5);
    nb.pages.first.strokes.add(ink);
    final store = LocalStore.at(Directory.systemTemp.createTempSync('calc'));
    await tester.pumpWidget(MaterialApp(home: NotebookScreen(notebook: nb, store: store)));
    await tester.pumpAndSettle();
    final c = (tester.state(find.byType(NotebookScreen)) as dynamic).c as NotebookController;
    c.selection = {ink.id};
    c.changed();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('calculate')));
    await tester.pumpAndSettle();
    expect(find.text('= 14'), findsOneWidget);
    expect(find.text('Or did you write'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('calc-other')));
    await tester.pumpAndSettle();
    expect(find.text('= 29'), findsOneWidget);
    expect(engine.asked.last, '2+3*9');
    // ...and the first reading is now the one offered.
    expect(find.byKey(const ValueKey('calc-other')), findsOneWidget);
  });
}
