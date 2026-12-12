// Prints what the calculator makes of some LaTeX, one per line (dev check).
import 'dart:io';
import 'package:study_app/math/latex_to_calc.dart';

void main(List<String> args) {
  for (final l in File(args.first).readAsLinesSync()) {
    if (l.trim().isEmpty) continue;
    try {
      final q = latexToCalc(l);
      stdout.writeln('${q.kind.name}\t${q.expr}');
    } catch (e) {
      stdout.writeln('ERROR\t$e');
    }
  }
}
