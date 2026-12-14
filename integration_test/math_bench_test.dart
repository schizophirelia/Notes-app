// Measures the maths reader on real handwriting (CROHME test sets): for each
// sample prints what Texo (picture) and the stroke reader (ML Kit + layout)
// read, next to the truth. Run by .github/workflows/mathbench.yml.
// ignore_for_file: avoid_print
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:study_app/math/ink_layout.dart';
import 'package:study_app/math/math_reader.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/search/handwriting.dart';

import 'crohme_samples.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('maths reading benchmark', (t) async {
    final texo = DeviceMathReader();
    if (!await texo.hasModel()) await texo.download();
    final mlkit = MlKitInkRecognizer();
    final layout = InkLayoutReader(mlkit.candidates);
    var texoMs = 0, layoutMs = 0;
    for (final (i, (truth, raw)) in crohmeSamples.indexed) {
      final ink = [
        for (final s in raw)
          Stroke(
              points: [for (var k = 0; k + 1 < s.length; k += 2) InkPoint(s[k], s[k + 1], 0.5)],
              color: 0xFF000000,
              width: 2.5)
      ];
      var sw = Stopwatch()..start();
      String a, b;
      try {
        a = await texo.read(ink);
      } catch (e) {
        a = 'ERR $e';
      }
      texoMs += sw.elapsedMilliseconds;
      sw = Stopwatch()..start();
      try {
        b = await layout.read(ink);
      } catch (e) {
        b = 'ERR $e';
      }
      layoutMs += sw.elapsedMilliseconds;
      final whole = await mlkit.candidates(ink).catchError((_) => <String>[]);
      print('BENCH|$i|$truth|$a|$b|${whole.take(3).join(' ~ ')}');
    }
    print(
        'BENCHTIME texo ${texoMs ~/ crohmeSamples.length} ms, layout ${layoutMs ~/ crohmeSamples.length} ms per sample');
  }, timeout: const Timeout(Duration(minutes: 70)));
}
