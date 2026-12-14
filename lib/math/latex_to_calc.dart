/// Turns LaTeX (what the formula reader sees in your handwriting) into an
/// expression for the maths engine (nerdamer), and says what kind of
/// question it is.
library;

import '../errors.dart';

enum CalcKind { value, integral, definiteIntegral, derivative, limit, sum, solve, simplify }

class CalcQuery {
  const CalcQuery(this.expr, this.kind, {this.variable});

  /// For the maths engine, e.g. "defint((x)^(2),0,3,x)".
  final String expr;
  final CalcKind kind;

  /// The variable solved for, integrated over, and so on.
  final String? variable;

  @override
  String toString() => 'CalcQuery($kind, $expr)';
}

class LatexError implements PlainError {
  LatexError(this.message);
  @override
  final String message;
  @override
  String toString() => message;
}

/// Splits LaTeX into tokens: commands (\frac), single characters, and
/// multi-digit numbers are kept apart so "12" stays 12.
List<String> latexTokens(String latex) {
  final out = <String>[];
  final s = latex;
  var i = 0;
  while (i < s.length) {
    final ch = s[i];
    if (ch.trim().isEmpty) {
      i++;
      continue;
    }
    if (ch == '\\') {
      var j = i + 1;
      while (j < s.length && RegExp(r'[A-Za-z]').hasMatch(s[j])) {
        j++;
      }
      if (j == i + 1 && j < s.length) j++; // \, \{ \\ and friends
      out.add(s.substring(i, j));
      i = j;
      continue;
    }
    out.add(ch);
    i++;
  }
  return _expandWrappers(out);
}

/// \mathrm{d}, \text{…}, \operatorname{sin} and similar wrappers become plain tokens.
List<String> _expandWrappers(List<String> t) {
  const wrappers = {
    r'\mathrm',
    r'\text',
    r'\textrm',
    r'\mathit',
    r'\mathbf',
    r'\boldsymbol',
    r'\mathsf',
    r'\rm',
    r'\displaystyle',
    r'\operatorname'
  };
  final out = <String>[];
  for (var i = 0; i < t.length; i++) {
    final tok = t[i];
    if (!wrappers.contains(tok)) {
      out.add(tok);
      continue;
    }
    if (i + 1 < t.length && t[i + 1] == '{') {
      var depth = 0, j = i + 1;
      final inner = <String>[];
      for (; j < t.length; j++) {
        if (t[j] == '{') {
          depth++;
          if (depth == 1) continue;
        }
        if (t[j] == '}') {
          depth--;
          if (depth == 0) break;
        }
        inner.add(t[j]);
      }
      final word = inner.join();
      if (tok == r'\operatorname' && RegExp(r'^[A-Za-z]+$').hasMatch(word)) {
        out.add('\\$word');
      } else {
        out.addAll(inner);
      }
      i = j;
    }
  }
  return out;
}

const _ignored = {
  r'\left', r'\right', r'\big', r'\Big', r'\bigg', r'\Bigg', r'\bigl', r'\bigr', r'\Bigl', r'\Bigr', //
  r'\biggl', r'\biggr', r'\Biggl', r'\Biggr', r'\,', r'\;', r'\:', r'\!', r'\quad', r'\qquad', r'\ ', //
  r'\limits', r'\nolimits', r'\displaystyle', r'\textstyle', r'\scriptstyle', '~', r'\mathrm', r'\\',
};

const _functions = {
  r'\sin': 'sin', r'\cos': 'cos', r'\tan': 'tan', r'\sec': 'sec', r'\csc': 'csc', r'\cot': 'cot', //
  r'\arcsin': 'asin', r'\arccos': 'acos', r'\arctan': 'atan', r'\sinh': 'sinh', r'\cosh': 'cosh', //
  r'\tanh': 'tanh', r'\ln': 'log', r'\log': 'log10', r'\exp': 'exp', r'\lg': 'log10', //
  r'\sqrt': 'sqrt', r'\det': 'determinant', r'\max': 'max', r'\min': 'min', r'\gcd': 'gcd', r'\abs': 'abs',
};

const _greek = {
  r'\alpha': 'alpha', r'\beta': 'beta', r'\gamma': 'gamma', r'\delta': 'delta', r'\theta': 'theta', //
  r'\lambda': 'lambda', r'\mu': 'mu', r'\phi': 'phi', r'\varphi': 'phi', r'\omega': 'omega', //
  r'\sigma': 'sigma', r'\rho': 'rho', r'\tau': 'tau', r'\epsilon': 'epsilon', r'\varepsilon': 'epsilon',
};

/// Reads [latex] as a question for the calculator.
CalcQuery latexToCalc(String latex) {
  var toks = _handwritingFixes(latexTokens(latex).where((t) => !_ignored.contains(t)).toList());
  // "2 + 3 =" asks for the value: drop a trailing equals sign (and a "?").
  while (toks.isNotEmpty && (toks.last == '=' || toks.last == '?' || toks.last == '.')) {
    toks = toks.sublist(0, toks.length - 1);
  }
  if (toks.isEmpty) throw LatexError('There is no maths to work out.');
  final p = _Parser(toks);
  // An equals sign outside any braces (not the one in \sum_{i=1}).
  var eq = -1, depth = 0;
  for (var k = 0; k < toks.length; k++) {
    if (toks[k] == '{') depth++;
    if (toks[k] == '}') depth--;
    if (toks[k] == '=' && depth == 0) {
      eq = k;
      break;
    }
  }
  if (eq > 0) {
    // An equation: solve for x (or the first letter used).
    final lhs = _Parser(toks.sublist(0, eq)).parseAll();
    final rhs = _Parser(toks.sublist(eq + 1)).parseAll();
    final vars = {...p.letters(toks.sublist(0, eq)), ...p.letters(toks.sublist(eq + 1))};
    if (vars.isEmpty) return CalcQuery('($lhs)-($rhs)', CalcKind.value);
    final v = vars.contains('x') ? 'x' : (vars.contains('y') ? 'y' : vars.first);
    return CalcQuery('solve(($lhs)-($rhs),$v)', CalcKind.solve, variable: v);
  }
  final expr = p.parseAll();
  final kind = p.topKind ?? (p.letters(toks).isEmpty ? CalcKind.value : CalcKind.simplify);
  return CalcQuery(kind == CalcKind.simplify ? 'simplify($expr)' : expr, kind, variable: p.topVariable);
}

bool _isDigit(String? t) => t != null && t.length == 1 && t.codeUnitAt(0) >= 48 && t.codeUnitAt(0) <= 57;

/// Things people write by hand that LaTeX would write differently:
/// "3 x 4" (x between numbers means times), "12 : 4" (divide), "10 %"
/// (per cent) and "2,5" (decimal comma).
List<String> _handwritingFixes(List<String> t) {
  final out = <String>[];
  for (var k = 0; k < t.length; k++) {
    final tok = t[k];
    final prev = out.isEmpty ? null : out.last;
    final next = k + 1 < t.length ? t[k + 1] : null;
    final afterNumber = _isDigit(prev) || prev == ')';
    final beforeNumber = _isDigit(next) || next == '(' || next == '-';
    if ((tok == 'x' || tok == 'X') && _isDigit(prev) && _isDigit(next)) {
      out.add(r'\times');
    } else if (tok == ':' && afterNumber && beforeNumber) {
      out.add(r'\div');
    } else if ((tok == r'\%' || tok == '%') && afterNumber) {
      out.addAll([r'\div', '1', '0', '0']);
    } else if (tok == ',' && _isDigit(prev) && _isDigit(next) && !_listOfNumbers(t)) {
      out.add('.');
    } else if (tok == '{' && next == ',' && k + 2 < t.length && t[k + 2] == '}' && _isDigit(prev)) {
      out.add('.'); // 2{,}5
      k += 2;
    } else {
      out.add(tok);
    }
  }
  return out;
}

/// A comma inside a function call such as \max(2,5) or \gcd(12,18) separates numbers.
bool _listOfNumbers(List<String> t) =>
    t.any((x) => x == r'\max' || x == r'\min' || x == r'\gcd' || x == r'\binom' || x == '_');

class _Parser {
  _Parser(this.t);
  final List<String> t;
  var i = 0;
  var _intDepth = 0;
  CalcKind? topKind;
  String? topVariable;
  var _depth = 0;

  String? get _peek => i < t.length ? t[i] : null;
  String? _at(int k) => i + k < t.length ? t[i + k] : null;
  String _next() {
    if (i >= t.length) throw LatexError('The maths ends too early.');
    return t[i++];
  }

  void _expect(String s) {
    if (_peek != s) throw LatexError('Expected "$s" in the maths.');
    i++;
  }

  static final _letter = RegExp(r'^[A-Za-z]$');
  static final _digit = RegExp(r'^[0-9]$');

  /// Single-letter variables in [toks] (not e, not the d of dx, not inside commands).
  Set<String> letters(List<String> toks) {
    final out = <String>{};
    for (var k = 0; k < toks.length; k++) {
      final s = toks[k];
      if (!_letter.hasMatch(s) || s == 'e') continue;
      if (s == 'd' && k + 1 < toks.length && _letter.hasMatch(toks[k + 1])) continue;
      out.add(s);
    }
    return out;
  }

  String parseAll() {
    final e = _expr();
    if (i < t.length) throw LatexError('Couldn\'t read "${t.sublist(i).join(' ')}".');
    return e;
  }

  void _mark(CalcKind k, [String? v]) {
    if (_depth == 0 && topKind == null) {
      topKind = k;
      topVariable = v;
    }
  }

  String _expr() {
    var s = _term();
    while (_peek == '+' || _peek == '-' || _peek == r'\pm' || _peek == r'\mp') {
      final op = _next();
      s = '$s${op == '+' ? '+' : '-'}${_term()}';
    }
    return s;
  }

  bool get _atDx =>
      _intDepth > 0 && _peek == 'd' && _at(1) != null && _letter.hasMatch(_at(1)!) && _at(1) != 'e' ||
      _intDepth > 0 && _peek == r'\partial';

  bool get _startsFactor {
    final p = _peek;
    if (p == null || _atDx) return false;
    if (const {'+', '-', '=', ')', '}', ']', '|', ',', '^', '_', '!', r'\pm', r'\mp', '&'}.contains(p)) return false;
    if (const {r'\cdot', r'\times', r'\div', '*', '/', r'\to', r'\rightarrow'}.contains(p)) return false;
    return true;
  }

  String _term() {
    var s = _factor();
    while (true) {
      final p = _peek;
      if (p == r'\cdot' || p == r'\times' || p == '*') {
        i++;
        s = '$s*${_factor()}';
      } else if (p == r'\div' || p == '/') {
        i++;
        s = '$s/${_factor()}';
      } else if (_startsFactor) {
        s = '$s*${_factor()}'; // 2x, x y, 3(x+1)
      } else {
        return s;
      }
    }
  }

  String _factor() {
    if (_peek == '-') {
      i++;
      return '(-${_factor()})';
    }
    if (_peek == '+') {
      i++;
      return _factor();
    }
    var base = _primary();
    while (true) {
      if (_peek == '^') {
        i++;
        base = '($base)^(${_group()})';
      } else if (_peek == '!') {
        i++;
        base = 'factorial($base)';
      } else if (_peek == "'" || _peek == r'\prime') {
        i++;
        base = '$base\'';
      } else {
        return base;
      }
    }
  }

  /// A braced group or a single token (as after ^ or _).
  String _group() {
    if (_peek == '{') {
      i++;
      _depth++;
      final e = _peek == '}' ? '' : _expr();
      _depth--;
      _expect('}');
      return e;
    }
    // x^2, x^-1, e^x: one token (a number keeps all its digits only in braces).
    if (_peek == '-') {
      i++;
      return '-${_primary(single: true)}';
    }
    return _primary(single: true);
  }

  String _number() {
    final b = StringBuffer();
    while (_peek != null && (_digit.hasMatch(_peek!) || (_peek == '.' && _at(1) != null && _digit.hasMatch(_at(1)!)))) {
      b.write(_next());
    }
    return b.toString();
  }

  String _primary({bool single = false}) {
    final tok = _peek;
    if (tok == null) throw LatexError('The maths ends too early.');
    if (_digit.hasMatch(tok)) return single ? _next() : _number();
    if (tok == '.' && _at(1) != null && _digit.hasMatch(_at(1)!)) return '0${_number()}';
    if (tok == '(' || tok == '[' || tok == r'\{') {
      i++;
      _depth++;
      final e = _expr();
      _depth--;
      final close = tok == '(' ? ')' : (tok == '[' ? ']' : r'\}');
      if (_peek == close) i++;
      return '($e)';
    }
    if (tok == '{') return '(${_group()})';
    if (tok == '|' || tok == r'\vert' || tok == r'\lvert' || tok == r'\mid') {
      i++;
      _depth++;
      final e = _expr();
      _depth--;
      if (_peek == '|' || _peek == r'\vert' || _peek == r'\rvert' || _peek == r'\mid') i++;
      return 'abs($e)';
    }
    if (_letter.hasMatch(tok)) {
      i++;
      var name = tok;
      if (_peek == '_' && !single) {
        i++;
        final sub = _group().replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
        name = '$name$sub';
      }
      return name;
    }
    switch (tok) {
      case r'\pi':
        i++;
        return 'pi';
      case r'\infty':
        i++;
        return 'Infinity';
      case r'\frac' || r'\dfrac' || r'\tfrac':
        i++;
        return _frac();
      case r'\sqrt':
        i++;
        if (_peek == '[') {
          i++;
          final n = _expr();
          _expect(']');
          return 'nthroot(${_group()},$n)';
        }
        return 'sqrt(${_group()})';
      case r'\int' || r'\iint' || r'\oint':
        i++;
        return _integral();
      case r'\lim':
        i++;
        return _limit();
      case r'\sum' || r'\prod':
        i++;
        return _sum(tok == r'\prod' ? 'product' : 'sum');
      case r'\binom' || r'\dbinom' || r'\choose':
        i++;
        final n = _group(), k = _group();
        return 'factorial($n)/(factorial($k)*factorial(($n)-($k)))';
      case r'\log':
        i++;
        if (_peek == '_') {
          i++;
          final b = _group();
          final x = _fnArg();
          return '(log($x)/log($b))';
        }
        return 'log10(${_fnArg()})';
    }
    final fn = _functions[tok];
    if (fn != null) {
      i++;
      String? power;
      if (_peek == '^') {
        i++;
        power = _group();
      }
      final arg = _fnArg();
      final call = '$fn($arg)';
      if (power == null) return call;
      final inverse = (power == '-1' || power == '(-1)') && const {'sin', 'cos', 'tan'}.contains(fn);
      return inverse ? 'a$call' : '($call)^($power)';
    }
    final g = _greek[tok];
    if (g != null) {
      i++;
      return g;
    }
    throw LatexError('The calculator doesn\'t know "$tok" yet.');
  }

  /// The argument of sin, cos, ln…: brackets, or the factors up to the next operator.
  String _fnArg() {
    final p = _peek;
    if (p == '(' || p == '[' || p == '{') return _primary();
    if (p == null) throw LatexError('A function is missing what it applies to.');
    var s = _factor();
    while (_startsFactor && !_functions.containsKey(_peek) && _peek != r'\log') {
      s = '$s*${_factor()}';
    }
    return s;
  }

  String _frac() {
    // d/dx f, d^2/dx^2 f: derivatives.
    final save = i;
    if (_peek == '{' && (_at(1) == 'd' || _at(1) == r'\partial')) {
      var k = 2;
      String? order;
      if (_at(k) == '^') {
        order = _at(k + 1) == '{' ? _at(k + 2) : _at(k + 1);
        k += _at(k + 1) == '{' ? 4 : 2;
      }
      if (_at(k) == '}' && _at(k + 1) == '{' && (_at(k + 2) == 'd' || _at(k + 2) == r'\partial')) {
        final v = _at(k + 3);
        if (v != null && _letter.hasMatch(v)) {
          i += k + 4;
          if (_peek == '^') {
            i++;
            _group();
          }
          _expect('}');
          _mark(CalcKind.derivative, v);
          _depth++;
          final f = _term();
          _depth--;
          return order == null ? 'diff($f,$v)' : 'diff($f,$v,$order)';
        }
      }
    }
    i = save;
    final a = _group(), b = _group();
    return '(($a)/($b))';
  }

  String _integral() {
    String? lo, hi;
    for (var k = 0; k < 2; k++) {
      if (_peek == '_') {
        i++;
        lo = _group();
      } else if (_peek == '^') {
        i++;
        hi = _group();
      }
    }
    _intDepth++;
    _depth++;
    final f = _atDx ? '1' : _expr();
    _depth--;
    _intDepth--;
    var v = 'x';
    if (_peek == 'd' || _peek == r'\partial') {
      i++;
      v = _next();
    }
    if (lo != null && hi != null) {
      _mark(CalcKind.definiteIntegral, v);
      return 'defint($f,$lo,$hi,$v)';
    }
    _mark(CalcKind.integral, v);
    return 'integrate($f,$v)';
  }

  String _limit() {
    var v = 'x', to = '0';
    if (_peek == '_') {
      i++;
      _expect('{');
      v = _next();
      if (_peek != r'\to' && _peek != r'\rightarrow' && _peek != r'\longrightarrow') {
        throw LatexError('Couldn\'t read where the limit goes.');
      }
      i++;
      _depth++;
      to = _expr();
      _depth--;
      if (_peek == '^' || _peek == '+' || _peek == '-') i++; // one-sided: x→0⁺
      _expect('}');
    }
    _mark(CalcKind.limit, v);
    _depth++;
    final f = _term();
    _depth--;
    return 'limit($f,$v,$to)';
  }

  String _sum(String fn) {
    var v = 'k', lo = '1', hi = '10';
    for (var k = 0; k < 2; k++) {
      if (_peek == '_') {
        i++;
        _expect('{');
        v = _next();
        _expect('=');
        _depth++;
        lo = _expr();
        _depth--;
        _expect('}');
      } else if (_peek == '^') {
        i++;
        hi = _group();
      }
    }
    // "i" is the imaginary unit to the maths engine: count with another letter.
    final iv = v == 'i' || v == 'e' ? 'kk' : v;
    _mark(CalcKind.sum, iv);
    _depth++;
    var f = _term();
    _depth--;
    if (iv != v) f = f.replaceAll(RegExp('(?<![A-Za-z])$v(?![A-Za-z(])'), iv);
    return '$fn($f,$iv,$lo,$hi)';
  }
}
