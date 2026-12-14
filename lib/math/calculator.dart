import 'latex_to_calc.dart';
import 'math_engine.dart';

/// One worked-out calculation: what was read, what was asked, the answer.
class Calculation {
  Calculation({required this.latex, this.query, this.result, this.error});
  final String latex;
  final CalcQuery? query;
  final CalcResult? result;
  final String? error;

  bool get ok => error == null && result != null && result!.ok;

  /// The answer to write on the page, e.g. "= 9", "x = 2, 3", "≈ 0.7468241548".
  String get answerText => ok ? formatAnswer(query!, result!) : '';

  /// The answer as LaTeX, for the sheet.
  String get answerTex {
    if (!ok) return '';
    final r = result!;
    final q = query!;
    switch (q.kind) {
      case CalcKind.solve:
        return '${q.variable} = ${_list(r.exact ?? '').map(_texOf).join(r',\ ')}';
      case CalcKind.integral:
        return '${r.tex ?? r.exact} + C';
      default:
        final exact = r.unsolved ? null : r.tex;
        final dec = r.decimal == null ? null : formatDecimal(r.decimal!);
        if (exact != null && dec != null && !_isPlainNumber(r.exact ?? '')) return '$exact \\approx $dec';
        return exact ?? dec ?? '';
    }
  }

  static String _texOf(String s) => s.replaceAll('*', r' \cdot ').replaceAll('sqrt', r'\sqrt').replaceAll('pi', r'\pi');
}

/// Reads [latex] and works it out with [engine].
Future<Calculation> calculateLatex(String latex, {MathEngine? engine}) async {
  final CalcQuery q;
  try {
    q = latexToCalc(latex);
  } on LatexError catch (e) {
    return Calculation(latex: latex, error: e.message);
  }
  final r = await (engine ?? mathEngine).run(q.expr);
  if (!r.ok) {
    return Calculation(
        latex: latex,
        query: q,
        result: r,
        error: 'The calculator couldn\'t solve that. Tap Fix to check what it read.');
  }
  if (r.unsolved && r.decimal == null) {
    return Calculation(
        latex: latex, query: q, result: r, error: 'There\'s no exact answer the calculator can find for that.');
  }
  return Calculation(latex: latex, query: q, result: r);
}

bool _isPlainNumber(String s) => RegExp(r'^-?\d+(\.\d+)?$').hasMatch(s);
bool _isFraction(String s) => RegExp(r'^-?\d+/\d+$').hasMatch(s);

List<String> _list(String s) {
  final t = s.trim();
  if (!t.startsWith('[')) return [t];
  final inner = t.substring(1, t.length - 1).trim();
  if (inner.isEmpty) return [];
  final out = <String>[];
  var depth = 0, start = 0;
  for (var i = 0; i < inner.length; i++) {
    final c = inner[i];
    if (c == '(' || c == '[') depth++;
    if (c == ')' || c == ']') depth--;
    if (c == ',' && depth == 0) {
      out.add(inner.substring(start, i).trim());
      start = i + 1;
    }
  }
  out.add(inner.substring(start).trim());
  return out;
}

/// "0.7468241547999761281" → "0.7468241548"; "2.9999999999999995559" → "3".
String formatDecimal(String d) {
  if (d.startsWith('[')) return _list(d).map(formatDecimal).join(', ');
  final v = double.tryParse(d);
  if (v == null) return d;
  if (v == v.roundToDouble() && v.abs() < 1e15) return v.toStringAsFixed(0);
  var s = v.toStringAsPrecision(10);
  if (s.contains('e')) return s;
  if (s.contains('.')) s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  return s;
}

const _sup = {
  '0': '⁰',
  '1': '¹',
  '2': '²',
  '3': '³',
  '4': '⁴',
  '5': '⁵',
  '6': '⁶',
  '7': '⁷',
  '8': '⁸',
  '9': '⁹',
  '-': '⁻'
};

/// The engine's notation in everyday maths: x^2 → x², * → ·, sqrt → √, pi → π.
String prettyMath(String s) {
  var t = s;
  t = t.replaceAllMapped(RegExp(r'\^\(?(-?\d+)\)?'), (m) => m[1]!.split('').map((c) => _sup[c] ?? c).join());
  t = t.replaceAll('sqrt', '√').replaceAll('pi', 'π').replaceAll('Infinity', '∞');
  t = t.replaceAll('log10(', 'log₁₀(').replaceAll('log(', 'ln(');
  // A number times a letter or bracket reads better without the dot: 3x², 2(x+1).
  t = t.replaceAllMapped(RegExp(r'(\d)\*(?=[A-Za-zπ√(])'), (m) => m[1]!);
  t = t.replaceAll('*', '·');
  t = t.replaceAll('+', ' + ').replaceAllMapped(RegExp(r'(?<=[^\s(^,])-'), (m) => ' − ');
  return t.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// The answer as it is written beside the circled maths.
String formatAnswer(CalcQuery q, CalcResult r) {
  final exact = r.exact ?? '';
  final dec = r.decimal == null ? null : formatDecimal(r.decimal!);
  switch (q.kind) {
    case CalcKind.solve:
      final roots = _list(exact);
      if (roots.isEmpty) return 'no solution';
      final shown = [
        for (final x in roots) _isPlainNumber(x) || _isFraction(x) ? x : prettyMath(x),
      ];
      final approx = dec != null && roots.any((x) => !_isPlainNumber(x)) ? '  (≈ $dec)' : '';
      return '${q.variable} = ${shown.join(', ')}$approx';
    case CalcKind.integral:
      return '= ${prettyMath(exact)} + C';
    case CalcKind.derivative || CalcKind.simplify:
      if (dec != null) return '= $dec';
      return '= ${prettyMath(exact)}';
    default:
      if (_isPlainNumber(exact)) return '= $exact';
      if (_isFraction(exact)) return dec == null ? '= $exact' : '= $exact ≈ $dec';
      if (dec != null) return '≈ $dec';
      return '= ${prettyMath(exact)}';
  }
}
