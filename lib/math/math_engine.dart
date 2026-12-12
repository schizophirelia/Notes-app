import 'dart:convert';

import 'package:flutter/services.dart';

/// What the maths engine made of one expression.
class CalcResult {
  const CalcResult({required this.ok, this.exact, this.decimal, this.tex, this.unsolved = false, this.error});

  factory CalcResult.fromJson(Map<String, dynamic> j) => CalcResult(
        ok: j['ok'] == true,
        exact: j['exact'] as String?,
        decimal: j['decimal'] as String?,
        tex: j['tex'] as String?,
        unsolved: j['unsolved'] == true,
        error: j['error'] as String?,
      );

  final bool ok;

  /// Exact answer in the engine's notation, e.g. "5/6" or "-cos(x)*x+sin(x)".
  final String? exact;

  /// Decimal value (or list of values) when the answer is a number.
  final String? decimal;

  /// The answer as LaTeX, for showing it nicely.
  final String? tex;

  /// The engine handed the question back (it couldn't do it exactly).
  final bool unsolved;
  final String? error;
}

/// Works out maths expressions (nerdamer: integrals, derivatives, limits,
/// equations, simplifying), on the tablet.
abstract class MathEngine {
  Future<CalcResult> run(String expr);
}

/// nerdamer in Android's sandboxed JavaScript engine (MathNative.js).
class DeviceMathEngine implements MathEngine {
  static const _channel = MethodChannel('notes/math');
  Future<void>? _loading;

  Future<String> _js(String code, {bool fresh = false}) async =>
      await _channel.invokeMethod<String>('js', {'code': code, 'fresh': fresh}) ?? '';

  Future<void> _load() async {
    if (await _channel.invokeMethod<bool>('jsSupported') != true) {
      throw StateError('This tablet\'s Android System WebView is too old for the calculator. '
          'Update "Android System WebView" in the Play Store and try again.');
    }
    final src = await rootBundle.loadString('assets/math/nerdamer.js');
    final calc = await rootBundle.loadString('assets/math/calc.js');
    // The library goes over in pieces (one big message can be too large),
    // then runs as one script.
    await _js('var __src = ""; 0', fresh: true);
    const piece = 120000;
    for (var k = 0; k < src.length; k += piece) {
      await _js('__src += ${jsonEncode(src.substring(k, k + piece > src.length ? src.length : k + piece))}; 0');
    }
    // The bundle is strict-mode code, whose "var nerdamer" stays inside the
    // eval: hand it to the global scope from within.
    final ok = await _js('(0, eval)(__src + "\\n;globalThis.nerdamer = nerdamer;"); __src = null; '
        '(0, eval)(${jsonEncode(calc)}); typeof nerdamer + " " + typeof notesCalc');
    if (ok != 'function function') throw StateError('The maths engine didn\'t start ($ok).');
  }

  @override
  Future<CalcResult> run(String expr) async {
    for (var attempt = 0;; attempt++) {
      try {
        await (_loading ??= _load());
        final out = await _js('notesCalc(${jsonEncode(expr)})');
        return CalcResult.fromJson(jsonDecode(out) as Map<String, dynamic>);
      } on PlatformException catch (e) {
        // Android stopped the JavaScript sandbox: start it again once.
        _loading = null;
        if (attempt > 0 || !(e.message ?? '').contains('JS_DEAD')) rethrow;
      } catch (_) {
        _loading = null;
        rethrow;
      }
    }
  }
}

/// The engine the app uses; tests swap in a fake.
MathEngine mathEngine = DeviceMathEngine();
