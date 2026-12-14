import 'dart:math' as math;
import 'dart:ui';

import 'package:google_mlkit_digital_ink_recognition/google_mlkit_digital_ink_recognition.dart' as mlkit;

import '../models/models.dart';

/// Reads handwriting into text. The real one runs Google's ML Kit on the
/// device (free; it downloads a small language model the first time).
abstract class InkRecognizer {
  Future<String> recognize(List<Stroke> line);

  /// Several guesses for [line], best first (for the maths reader, which
  /// prefers a guess made of digits and signs).
  Future<List<String>> candidates(List<Stroke> line) async => [await recognize(line)];
  Future<void> dispose() async {}
}

class MlKitInkRecognizer implements InkRecognizer {
  MlKitInkRecognizer({this.language = 'en'});
  final String language;
  mlkit.DigitalInkRecognizer? _rec;

  Future<mlkit.DigitalInkRecognizer> _ready() async {
    if (_rec != null) return _rec!;
    final models = mlkit.DigitalInkRecognizerModelManager();
    if (!await models.isModelDownloaded(language)) await models.downloadModel(language);
    return _rec = mlkit.DigitalInkRecognizer(languageCode: language);
  }

  @override
  Future<String> recognize(List<Stroke> line) async {
    final all = await candidates(line);
    return all.isEmpty ? '' : all.first;
  }

  @override
  Future<List<String>> candidates(List<Stroke> line) async {
    final rec = await _ready();
    final ink = mlkit.Ink();
    var t = 0;
    var box = line.first.bounds;
    for (final s in line) {
      box = box.expandToInclude(s.bounds);
      final stroke = mlkit.Stroke();
      for (final p in s.points) {
        stroke.points.add(mlkit.StrokePoint(x: p.x, y: p.y, t: t += 10));
      }
      t += 150; // the pen lifts between strokes
      ink.strokes.add(stroke);
    }
    // The writing area tells it how big the letters are (a "-" vs a "_").
    final context = mlkit.DigitalInkRecognitionContext(
        writingArea: mlkit.WritingArea(width: box.width + 40, height: math.max(box.height * 1.6, 40)));
    final found = await rec.recognize(ink, context: context);
    return [for (final c in found) c.text];
  }

  @override
  Future<void> dispose() async => _rec?.close();
}

/// Groups pen strokes into lines of writing by vertical overlap.
List<List<Stroke>> groupLines(List<Stroke> strokes) {
  final pen = strokes.where((s) => s.tool.isInk && s.points.length > 1).toList()
    ..sort((a, b) => a.bounds.center.dy.compareTo(b.bounds.center.dy));
  final lines = <(Rect, List<Stroke>)>[];
  for (final s in pen) {
    final b = s.bounds;
    final i = lines.indexWhere((l) {
      final r = l.$1;
      final overlap = (b.bottom < r.bottom ? b.bottom : r.bottom) - (b.top > r.top ? b.top : r.top);
      return overlap > 0.4 * (b.height < r.height ? b.height : r.height);
    });
    if (i < 0) {
      lines.add((b, [s]));
    } else {
      lines[i] = (lines[i].$1.expandToInclude(b), [...lines[i].$2, s]);
    }
  }
  return [for (final l in lines) l.$2..sort((a, b) => a.bounds.left.compareTo(b.bounds.left))];
}

/// Re-reads the handwriting on pages whose ink changed since last time.
/// Returns true if anything was updated.
Future<bool> indexHandwriting(Notebook nb, InkRecognizer rec) async {
  var changed = false;
  for (final p in nb.pages) {
    final key = p.currentInkKey;
    if (p.inkKey == key) continue;
    final out = <InkLine>[];
    for (final line in groupLines(p.strokes)) {
      final text = (await rec.recognize(line)).trim();
      if (text.isEmpty) continue;
      out.add(InkLine(text, line.map((s) => s.bounds).reduce((a, b) => a.expandToInclude(b))));
    }
    p
      ..inkLines = out
      ..inkKey = key;
    changed = true;
  }
  return changed;
}

/// A search hit inside a notebook.
class PageHit {
  PageHit(this.pageIndex, this.snippet, this.rect);
  final int pageIndex;
  final String snippet;
  final Rect? rect;
}

List<PageHit> searchNotebook(Notebook nb, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return [];
  final out = <PageHit>[];
  for (final (i, p) in nb.pages.indexed) {
    if (p.title?.toLowerCase().contains(q) ?? false) out.add(PageHit(i, p.title!, null));
    for (final l in p.inkLines) {
      if (l.text.toLowerCase().contains(q)) out.add(PageHit(i, l.text, l.rect));
    }
    for (final t in p.texts) {
      if (t.text.toLowerCase().contains(q)) out.add(PageHit(i, t.text, t.bounds));
    }
  }
  return out;
}
