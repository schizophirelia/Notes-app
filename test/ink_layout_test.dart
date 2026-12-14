import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/math/ink_layout.dart';
import 'package:study_app/math/latex_to_calc.dart';
import 'package:study_app/models/models.dart';

/// Builds handwriting from simple shapes and remembers what each stroke "is",
/// so a fake recognizer can read a line back in writing order.
class Ink {
  final strokes = <Stroke>[];
  final label = <Stroke, String>{};

  void _add(String what, List<(double, double)> pts) {
    final s = Stroke(points: [for (final (x, y) in pts) InkPoint(x, y, 0.5)], color: 0xFF000000, width: 2.5);
    strokes.add(s);
    label[s] = what;
  }

  /// A symbol drawn as a tall zigzag in the box (x, y, w, h).
  void sym(String what, double x, double y, {double w = 18, double h = 30}) =>
      _add(what, [(x, y), (x + w, y + h * 0.3), (x, y + h * 0.6), (x + w, y + h)]);

  /// A flat stroke: a fraction bar or a minus sign.
  void bar(double x, double y, double w, [String what = '-']) => _add(what, [(x, y), (x + w / 2, y + 1), (x + w, y)]);

  Future<List<String>> read(List<Stroke> line) async => [line.map((s) => label[s] ?? '?').join()];
}

void main() {
  test('plain sums are read as one line', () async {
    final ink = Ink()
      ..sym('2', 0, 0)
      ..sym('+', 30, 5, h: 20)
      ..sym('3', 60, 0)
      ..sym('x', 90, 8, h: 18)
      ..sym('4', 120, 0);
    final latex = await InkLayoutReader(ink.read).read(ink.strokes);
    expect(latexToCalc(latex).expr, '2+3*4');
  });

  test('a fraction bar with numbers above and below becomes a fraction', () async {
    final ink = Ink()
      ..sym('3', 10, 0)
      ..bar(0, 40, 40)
      ..sym('4', 10, 50)
      ..sym('+', 60, 35, h: 20)
      ..sym('1', 100, 35);
    final latex = await InkLayoutReader(ink.read).read(ink.strokes);
    expect(latex.replaceAll(' ', ''), contains(r'\frac{3}{4}'));
    expect(latexToCalc(latex).expr, '((3)/(4))+1');
  });

  test('a small raised number after a symbol is a power', () async {
    final ink = Ink()
      ..sym('2', 0, 20)
      ..sym('5', 22, 0, w: 10, h: 15);
    final latex = await InkLayoutReader(ink.read).read(ink.strokes);
    expect(latexToCalc(latex).expr, '(2)^(5)');
  });

  test('a minus sign between numbers is not a fraction', () async {
    final ink = Ink()
      ..sym('9', 0, 0)
      ..bar(28, 15, 18)
      ..sym('4', 56, 0);
    final latex = await InkLayoutReader(ink.read).read(ink.strokes);
    expect(latexToCalc(latex).expr, '9-4');
  });

  test('a short bar with a dot above and below is a divide sign', () async {
    final ink = Ink()
      ..sym('1', 0, 0)
      ..sym('2', 22, 0)
      ..bar(50, 15, 20)
      ..sym('.', 58, 5, w: 3, h: 3)
      ..sym('.', 58, 24, w: 3, h: 3)
      ..sym('4', 80, 0);
    final latex = await InkLayoutReader(ink.read).read(ink.strokes);
    expect(latexToCalc(latex).expr, '12/4');
  });

  test('a π is not read as a square root', () async {
    final ink = Ink()
      ..sym('2', 0, 0)
      .._add('Γ', [(30, 30), (30, 2), (55, 2)])
      .._add('|', [(48, 4), (49, 30)]);
    final latex = await InkLayoutReader(ink.read).read(ink.strokes);
    expect(latex, isNot(contains('sqrt')));
  });

  test('look-alike letters next to digits become digits', () {
    expect(toMathLatex('1O + 2'), '10 + 2');
    expect(toMathLatex('12÷4'), r'12 \div 4');
    expect(toMathLatex('2,5×4'), r'2.5 \times 4');
    expect(pickMathGuess(['hello', '2+3', '2+B']), '2+3');
  });
}
