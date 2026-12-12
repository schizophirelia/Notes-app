import 'dart:math' as math;
import 'dart:ui';

import '../models/models.dart';

/// One card to review: an area of a page shown as the question, and the
/// answer area (a flashcard cell's bottom half, or the same area with the
/// revision tape peeled off).
class StudyCard {
  StudyCard({required this.key, required this.pageIndex, required this.front, this.back, this.tapeId});
  final String key;
  final int pageIndex;
  final Rect front;
  final Rect? back; // null: answer is the front area with the tape revealed
  final String? tapeId;
}

/// The cells of a Flashcards page, matching the layout's drawing.
List<Rect> flashcardCells(NotePage p) {
  final w = p.width, h = p.height;
  final cols = w > h ? 3 : 2, rows = w > h ? 2 : 4;
  const m = 40.0, gap = 24.0;
  final cw = (w - m * 2 - gap * (cols - 1)) / cols, ch = (h - m * 2 - gap * (rows - 1)) / rows;
  return [
    for (var r = 0; r < rows; r++)
      for (var c = 0; c < cols; c++) Rect.fromLTWH(m + c * (cw + gap), m + r * (ch + gap), cw, ch)
  ];
}

bool _hasContent(NotePage p, Rect r) =>
    p.strokes.any((s) => r.contains(s.bounds.center)) || p.texts.any((t) => r.contains(t.bounds.center));

/// Every card in the notebook: written-in flashcard cells, and every tape.
List<StudyCard> buildDeck(Notebook nb) {
  final out = <StudyCard>[];
  for (final (i, p) in nb.pages.indexed) {
    if (p.paper == PaperStyle.flashcards) {
      for (final (n, cell) in flashcardCells(p).indexed) {
        final q = Rect.fromLTRB(cell.left, cell.top, cell.right, cell.center.dy);
        final a = Rect.fromLTRB(cell.left, cell.center.dy, cell.right, cell.bottom);
        if (_hasContent(p, q)) out.add(StudyCard(key: '${p.id}:cell$n', pageIndex: i, front: q, back: a));
      }
    }
    for (final t in p.tapes.where((t) => !t.decorative)) {
      final r = t.rect.inflate(math.max(60, t.rect.height));
      final region = Rect.fromLTRB(
          math.max(0, r.left - 80), math.max(0, r.top), math.min(p.width, r.right + 80), math.min(p.height, r.bottom));
      out.add(StudyCard(key: 'tape:${t.id}', pageIndex: i, front: region, tapeId: t.id));
    }
  }
  return out;
}

bool isDue(Notebook nb, StudyCard c, {DateTime? now}) {
  final s = nb.cards[c.key];
  return s == null || !s.due.isAfter(now ?? DateTime.now());
}

/// Answer grades, as on the review buttons.
enum Grade { again, hard, good, easy }

/// SM-2 style scheduling: "again" brings the card back in a minute, the
/// others push it out by growing intervals.
CardState schedule(CardState? old, Grade g, {DateTime? now}) {
  final t = now ?? DateTime.now();
  final s = old ?? CardState();
  switch (g) {
    case Grade.again:
      return CardState(
          ease: math.max(1.3, s.ease - 0.2), intervalDays: 0, reps: 0, due: t.add(const Duration(minutes: 1)));
    case Grade.hard:
      final iv = math.max(1, (s.intervalDays * 1.2).round());
      return CardState(
          ease: math.max(1.3, s.ease - 0.15), intervalDays: iv, reps: s.reps + 1, due: t.add(Duration(days: iv)));
    case Grade.good:
    case Grade.easy:
      var iv = s.reps == 0 ? 1 : (s.reps == 1 ? 3 : (s.intervalDays * s.ease).round());
      var ease = s.ease;
      if (g == Grade.easy) {
        iv = math.max(iv + 1, (iv * 1.3).round());
        ease += 0.15;
      }
      return CardState(ease: ease, intervalDays: iv, reps: s.reps + 1, due: t.add(Duration(days: iv)));
  }
}

/// "in 3 days" style label for a grade button.
String nextLabel(CardState? old, Grade g) {
  final s = schedule(old, g, now: DateTime(2000));
  final d = s.due.difference(DateTime(2000));
  if (d.inDays == 0) return '${d.inMinutes} min';
  if (d.inDays < 30) return '${d.inDays} d';
  return '${(d.inDays / 30).round()} mo';
}
