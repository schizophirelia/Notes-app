import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:study_app/hand/hand_doc.dart';
import 'package:study_app/models/models.dart';

/// Stand-in handwriting: the script letters the app already has, leaning and
/// a little uneven, as if someone had written them in the boxes.
HandDoc writtenHand({String? only}) {
  final j = jsonDecode(File('assets/hershey/scripts.json').readAsStringSync()) as Map<String, dynamic>;
  final cap = (j['cap'] as num).toDouble(), base = (j['base'] as num).toDouble();
  final k = 0.72 / (base - cap);
  final glyphs = j['glyphs'] as Map<String, dynamic>;
  final doc = HandDoc();
  final rnd = math.Random(7);
  for (final ch in (only ?? HandDoc.groups.values.join()).split('')) {
    final g = glyphs[ch] as Map<String, dynamic>?;
    if (g == null) continue;
    // Script small letters are tiny next to the capitals.
    final up = ch.toUpperCase() == ch ? 1.0 : 1.5;
    final lean = 0.04 + rnd.nextDouble() * 0.08, lift = rnd.nextDouble() * 0.05 - 0.025;
    for (final s in g['s'] as List) {
      doc.addStroke(ch, [
        for (final (i, p) in (s as List).indexed)
          () {
            final y = ((p[1] as num) - base) * k * up, x = (p[0] as num) * k * up;
            return InkPoint(x - y * lean + 0.5, y + lift, 0.5 + 0.25 * math.sin(i * 0.6));
          }()
      ]);
    }
  }
  return doc;
}
