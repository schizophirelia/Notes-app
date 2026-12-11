import 'package:material_ui/material_ui.dart';

import '../canvas/notebook_controller.dart';
import '../canvas/page_canvas.dart';
import '../study/flashcards.dart';
import '../theme.dart';
import '../widgets/app_icons.dart';

/// Flashcard review. Cards come from written-in Flashcards pages (question
/// on top, answer below) and from every revision tape in the notebook.
/// Grading spaces each card out: hard cards come back soon, easy ones later.
class StudyScreen extends StatefulWidget {
  const StudyScreen({super.key, required this.c, required this.assetsDir, this.all = false});
  final NotebookController c;
  final String assetsDir;

  /// Review every card, not just the ones due.
  final bool all;

  @override
  State<StudyScreen> createState() => _StudyScreenState();
}

class _StudyScreenState extends State<StudyScreen> {
  late List<StudyCard> _queue;
  int _done = 0;
  bool _showAnswer = false;
  final Map<Grade, int> _tally = {};

  NotebookController get c => widget.c;

  @override
  void initState() {
    super.initState();
    final deck = buildDeck(c.notebook);
    _queue = widget.all ? deck : deck.where((k) => isDue(c.notebook, k)).toList();
  }

  void _grade(Grade g) {
    final card = _queue.removeAt(0);
    c.notebook.cards[card.key] = schedule(c.notebook.cards[card.key], g);
    _tally[g] = (_tally[g] ?? 0) + 1;
    if (g == Grade.again) {
      _queue.insert(_queue.length < 3 ? _queue.length : 3, card); // see it again shortly
    } else {
      _done++;
    }
    c.changed();
    setState(() => _showAnswer = false);
  }

  @override
  Widget build(BuildContext context) {
    final total = _done + _queue.length;
    return Scaffold(
      backgroundColor: context.pal.desk,
      appBar: AppBar(
        backgroundColor: context.pal.desk,
        title: Text('Study · ${c.notebook.title}'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(4),
          child: LinearProgressIndicator(value: total == 0 ? 1 : _done / total, minHeight: 4),
        ),
      ),
      body: _queue.isEmpty ? _finished(context) : _card(context, _queue.first),
    );
  }

  Widget _finished(BuildContext context) {
    final deck = buildDeck(c.notebook);
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 96,
          height: 96,
          decoration: BoxDecoration(color: context.pal.success.withValues(alpha: 0.14), shape: BoxShape.circle),
          child: Icon(AppIcons.check, size: 48, color: context.pal.success),
        ),
        const SizedBox(height: 8),
        const SizedBox(height: 12),
        Text(deck.isEmpty ? 'No cards yet' : 'All caught up!', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 8),
        SizedBox(
          width: 420,
          child: Text(
            deck.isEmpty
                ? 'Write questions on a Flashcards page (question on top, answer below), or cover answers with revision tape. They become cards here.'
                : 'You reviewed $_done card${_done == 1 ? '' : 's'}. Cards you found easy come back in a few days.',
            textAlign: TextAlign.center,
            style: TextStyle(color: context.pal.muted),
          ),
        ),
        const SizedBox(height: 20),
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Back to notes')),
      ]),
    );
  }

  Widget _card(BuildContext context, StudyCard card) {
    final page = c.notebook.pages[card.pageIndex];
    final state = c.notebook.cards[card.key];
    if (card.tapeId != null) {
      _showAnswer ? c.revealedTapes.add(card.tapeId!) : c.revealedTapes.remove(card.tapeId!);
    }
    return LayoutBuilder(builder: (context, box) {
      final w = (box.maxWidth - 64).clamp(200.0, 760.0);
      Widget face(Rect r, String label) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label,
                style:
                    TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: context.pal.faint, letterSpacing: 1.4)),
            const SizedBox(height: 10),
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(22),
                boxShadow: context.pal.shadowFor(14),
              ),
              clipBehavior: Clip.antiAlias,
              child: PageRegion(page: page, c: c, assetsDir: widget.assetsDir, rect: r.deflate(7), width: w),
            ),
          ]);
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.center, children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              decoration: BoxDecoration(color: context.pal.panel, borderRadius: BorderRadius.circular(20)),
              child: Text('Card ${_done + 1} of ${_done + _queue.length}  ·  page ${card.pageIndex + 1}',
                  style: TextStyle(color: context.pal.muted, fontWeight: FontWeight.w600, fontSize: 13)),
            ),
            const SizedBox(height: 20),
            face(card.front, card.tapeId != null ? (_showAnswer ? 'ANSWER' : 'WHAT\'S UNDER THE TAPE?') : 'QUESTION'),
            AnimatedSize(
              duration: const Duration(milliseconds: 280),
              curve: Curves.easeOutCubic,
              child: _showAnswer && card.back != null
                  ? FadeIn(
                      key: ValueKey(card.key),
                      child: Padding(padding: const EdgeInsets.only(top: 22), child: face(card.back!, 'ANSWER')))
                  : const SizedBox.shrink(),
            ),
            const SizedBox(height: 28),
            if (!_showAnswer)
              FilledButton.icon(
                style: FilledButton.styleFrom(minimumSize: const Size(220, 52)),
                onPressed: () => setState(() => _showAnswer = true),
                icon: Icon(AppIcons.reveal),
                label: const Text('Show answer'),
              )
            else
              Wrap(spacing: 12, runSpacing: 12, alignment: WrapAlignment.center, children: [
                for (final (g, label, color) in [
                  (Grade.again, 'Again', context.pal.danger),
                  (Grade.hard, 'Hard', context.pal.warning),
                  (Grade.good, 'Good', context.pal.success),
                  (Grade.easy, 'Easy', context.pal.info),
                ])
                  Pressable(
                    child: TextButton(
                      style: TextButton.styleFrom(
                        backgroundColor: Color.alphaBlend(color.withValues(alpha: 0.14), context.pal.panel),
                        foregroundColor: color,
                        minimumSize: const Size(132, 62),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                            side: BorderSide(color: color.withValues(alpha: 0.35))),
                      ),
                      onPressed: () => _grade(g),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text(label, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                        const SizedBox(height: 2),
                        Text(nextLabel(state, g),
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: context.pal.muted)),
                      ]),
                    ),
                  ),
              ]),
          ]),
        ),
      );
    });
  }
}
