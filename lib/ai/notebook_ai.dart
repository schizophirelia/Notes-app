import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import '../canvas/notebook_controller.dart';
import '../hand/handwriting.dart';
import '../models/models.dart';
import '../study/flashcards.dart' show flashcardCells;
import 'claude.dart';
import 'neat_ink.dart';

/// Renders an area of a page to PNG at [scale] (PageRenderer.renderArea).
typedef AreaRenderer = Future<Uint8List?> Function(NotePage page, Rect area, {double scale});

/// What Claude does with a selection.
enum AskMode { explain, check, solve }

extension AskModeText on AskMode {
  String get label => switch (this) {
        AskMode.explain => 'Explain this',
        AskMode.check => 'Check my work',
        AskMode.solve => 'Solve with steps',
      };
  String get prompt => switch (this) {
        AskMode.explain =>
          'Explain what is in this picture of my notes so a student understands it. Keep it short: a few sentences or a short list.',
        AskMode.check =>
          'Check my work in this picture. Say what is right, point out each mistake and how to fix it. Be encouraging and brief.',
        AskMode.solve =>
          'Solve the problem in this picture step by step. Number the steps, one short line each, and give the final answer last.',
      };
}

class QuizQuestion {
  QuizQuestion(this.question, this.options, this.answer, this.why);
  final String question;
  final List<String> options;
  final int answer;
  final String why;
}

/// Claude's features for one open notebook.
class NotebookAi {
  NotebookAi(this.c, this.claude, this.render);
  final NotebookController c;
  final Claude claude;
  final AreaRenderer render;

  /// Ink colour for text Claude adds, so it stands out from your own.
  static const claudeInk = 0xFF5B4FCF;

  static const _system = 'You help a student inside their handwritten note-taking app on an Android tablet. '
      'Answers are shown as plain text on the page: no Markdown, no LaTeX. Write maths with Unicode '
      '(x², √, ½, π, ≤, →, ∫, Σ) and a/b for fractions. Be concise and accurate.';

  // ---- pictures --------------------------------------------------------------

  Future<Uint8List> _shot(NotePage p, Rect area) async {
    // Long side about 1400 px: sharp enough to read handwriting, ~1.5k tokens.
    final long = math.max(area.width, area.height);
    final scale = (1400 / long).clamp(0.5, 3.0);
    final png = await render(p, area, scale: scale);
    if (png == null) throw AiError('Couldn\'t take a picture of the page.');
    return png;
  }

  Future<Uint8List> pageImage([NotePage? p]) {
    final pg = p ?? c.page;
    return _shot(pg, Rect.fromLTWH(0, 0, pg.width, pg.height));
  }

  Rect? get _selectionArea {
    final b = c.selectionBounds;
    if (b == null) return null;
    return b.inflate(16).intersect(Rect.fromLTWH(0, 0, c.page.width, c.page.height));
  }

  Future<Uint8List> selectionImage() async {
    final a = _selectionArea;
    if (a == null) throw AiError('Select something with the lasso first.');
    return _shot(c.page, a);
  }

  List<Stroke> get _selectedInk => c.page.strokes.where((s) => c.selection.contains(s.id) && s.tool.isInk).toList();

  // ---- selection -------------------------------------------------------------

  Future<(String, double)> ask(AskMode mode) async {
    final img = await selectionImage();
    return claude.ask(
        system: _system, prompt: mode.prompt, images: [img], effort: mode == AskMode.solve ? 'medium' : 'low');
  }

  /// Puts [text] on the page beside the selection (or below it), in Claude's colour.
  TextBlock addNote(String text, {double fontSize = 18}) {
    final a = _selectionArea ?? Rect.fromLTWH(60, _contentBottom(c.page) + 20, 0, 0);
    final room = c.page.width - a.right - 30;
    final t = room > 260
        ? TextBlock(
            x: a.right + 16,
            y: a.top,
            width: room - 10,
            text: text,
            fontSize: fontSize,
            color: claudeInk,
            hand: handwriting.forClaude)
        : TextBlock(
            x: math.max(40, a.left),
            y: a.bottom + 12,
            width: math.min(c.page.width - 80, 700),
            text: text,
            fontSize: fontSize,
            color: claudeInk,
            hand: handwriting.forClaude);
    c.checkpoint();
    c.page.texts.add(t);
    if (t.y + t.estHeight > c.page.height - 20) c.page.height = t.y + t.estHeight + 80;
    c.changed();
    return t;
  }

  /// Handwritten maths becomes typed maths in the same place.
  Future<double> selectionToMath() async {
    final ink = _selectedInk;
    if (ink.isEmpty) throw AiError('Select some handwriting first.');
    final img = await selectionImage();
    final (text, cost) = await claude.ask(
        system: _system,
        prompt: 'Transcribe the handwritten maths in this picture exactly, as typed Unicode maths '
            '(e.g. "x² + 3x − 4 = 0", "√(b² − 4ac)", "∫₀¹ x dx"). Keep the line breaks. Output only the maths.',
        images: [img]);
    if (text.isEmpty) throw AiError('Claude couldn\'t find any maths there.');
    _replaceInkWithText(ink, text);
    return cost;
  }

  void _replaceInkWithText(List<Stroke> ink, String text) {
    var box = ink.first.bounds;
    for (final s in ink) {
      box = box.expandToInclude(s.bounds);
    }
    final lines = text.split('\n').length;
    final size = (box.height / lines / 1.5).clamp(14.0, 56.0);
    c.checkpoint();
    final ids = ink.map((s) => s.id).toSet();
    c.page.strokes.removeWhere((s) => ids.contains(s.id));
    final t = TextBlock(
        x: box.left,
        y: box.top,
        width: math.max(box.width + 60, 160),
        text: text,
        fontSize: size,
        color: ink.first.color);
    c.page.texts.add(t);
    c.selection = {t.id};
    c.changed();
  }

  /// Messy handwriting is rewritten as tidy ink, same colour, same place.
  Future<double> neatenSelection() async {
    final ink = _selectedInk;
    if (ink.isEmpty) throw AiError('Select some handwriting first.');
    final img = await selectionImage();
    final (text, cost) = await claude.ask(
        system: _system,
        prompt: 'Transcribe the handwriting in this picture exactly, keeping its line breaks and spelling '
            'mistakes fixed. Output only the text.',
        images: [img]);
    if (text.isEmpty) throw AiError('Claude couldn\'t read any handwriting there.');
    var box = ink.first.bounds;
    for (final s in ink) {
      box = box.expandToInclude(s.bounds);
    }
    final lines = text.split('\n').length;
    final height = (box.height / lines / 1.9).clamp(10.0, 40.0);
    final neat = (await NeatInk.load()).write(text, box.topLeft,
        height: height, maxWidth: math.max(box.width, 300), color: ink.first.color, width: ink.first.width);
    c.checkpoint();
    final ids = ink.map((s) => s.id).toSet();
    c.page.strokes
      ..removeWhere((s) => ids.contains(s.id))
      ..addAll(neat);
    c.selection = {for (final s in neat) s.id};
    c.changed();
    return cost;
  }

  // ---- pages -----------------------------------------------------------------

  Future<(String, double)> summarize({bool wholeNotebook = false}) async {
    final pages = wholeNotebook ? c.notebook.pages.take(8).toList() : [c.page];
    final imgs = [for (final p in pages) await pageImage(p)];
    return claude.ask(
        system: _system,
        prompt: 'Summarise ${wholeNotebook ? 'these notebook pages' : 'this page of notes'} for revision: '
            'the key points as a short list (max 8), then one line on what to focus on.',
        images: imgs);
  }

  static const _cardsSchema = {
    'type': 'object',
    'properties': {
      'cards': {
        'type': 'array',
        'items': {
          'type': 'object',
          'properties': {
            'q': {'type': 'string'},
            'a': {'type': 'string'},
          },
          'required': ['q', 'a'],
          'additionalProperties': false,
        },
      },
    },
    'required': ['cards'],
    'additionalProperties': false,
  };

  /// Reads this page and adds flashcard pages after it. Returns (cards, cost).
  Future<(int, double)> makeFlashcards() async {
    final (j, cost) = await claude.json(
        system: _system,
        prompt: 'Make 6 to 12 revision flashcards from these notes. Question on the front, short answer on the back.',
        schema: _cardsSchema,
        images: [await pageImage()]);
    final cards = _pairs(j['cards']);
    if (cards.isEmpty) throw AiError('Claude didn\'t find anything to make cards from.');
    addFlashcards(cards);
    return (cards.length, cost);
  }

  static List<(String, String)> _pairs(Object? list) => [
        for (final m in (list as List? ?? const []).cast<Map>())
          if ((m['q'] as String? ?? '').trim().isNotEmpty) ((m['q'] as String).trim(), (m['a'] as String? ?? '').trim())
      ];

  /// Flashcard pages: question in the top half of each cell, answer below.
  /// They join the notebook's study deck like hand-made cards.
  void addFlashcards(List<(String, String)> cards) {
    final pages = <NotePage>[];
    var i = 0;
    while (i < cards.length) {
      final p = c.notebook.design.newPage()..paper = PaperStyle.flashcards;
      p.title = 'Flashcards (Claude)';
      for (final cell in flashcardCells(p)) {
        if (i >= cards.length) break;
        final (q, a) = cards[i++];
        final half = cell.height / 2;
        p.texts
          ..add(TextBlock(
              x: cell.left + 18,
              y: cell.top + 40,
              width: cell.width - 36,
              text: q,
              fontSize: _fit(q, cell.width, half - 48),
              hand: handwriting.forClaude))
          ..add(TextBlock(
              x: cell.left + 18,
              y: cell.top + half + 38,
              width: cell.width - 36,
              text: a,
              fontSize: _fit(a, cell.width, half - 48),
              color: claudeInk,
              hand: handwriting.forClaude));
      }
      pages.add(p);
    }
    c.insertPages(pages);
  }

  static double _fit(String text, double w, double h) {
    for (var size = 22.0; size > 11; size -= 1) {
      final perLine = (w - 36) / (size * (handwriting.forClaude ? TextBlock.handCharWidth * 1.04 : 0.52));
      final lines = text.split('\n').fold<int>(0, (n, l) => n + math.max(1, (l.length / perLine).ceil()));
      if (lines * size * 1.35 < h - 28) return size;
    }
    return 11;
  }

  /// New questions like the ones on this worksheet, on a new page, with each
  /// answer hidden under revision tape (tap to check; they join the deck).
  Future<(int, double)> practiceQuestions() async {
    final (j, cost) = await claude.json(
        system: _system,
        prompt: 'This is a worksheet or notes page. Write 5 new practice questions of the same kind and '
            'difficulty (different numbers or examples), each with a short worked answer.',
        schema: _cardsSchema,
        images: [await pageImage()],
        effort: 'medium');
    final qs = _pairs(j['cards']);
    if (qs.isEmpty) throw AiError('Claude couldn\'t make questions from this page.');
    addPractice(qs);
    return (qs.length, cost);
  }

  void addPractice(List<(String, String)> qs) {
    final p = c.notebook.design.newPage()..paper = PaperStyle.lined;
    p.title = 'Practice (Claude)';
    var y = 90.0;
    final w = p.width - 160;
    for (final (n, (q, a)) in qs.indexed) {
      final qt = TextBlock(x: 80, y: y, width: w, text: '${n + 1}. $q', fontSize: 20, hand: handwriting.forClaude);
      y += qt.estHeight + 14;
      final at =
          TextBlock(x: 110, y: y, width: w - 30, text: a, fontSize: 18, color: claudeInk, hand: handwriting.forClaude);
      p.texts.addAll([qt, at]);
      p.tapes.add(Tape(rect: Rect.fromLTWH(100, y - 6, w - 10, at.estHeight + 12)));
      y += at.estHeight + 60;
    }
    if (y > p.height - 40) p.height = y + 80;
    c.insertPages([p]);
  }

  static const _quizSchema = {
    'type': 'object',
    'properties': {
      'questions': {
        'type': 'array',
        'items': {
          'type': 'object',
          'properties': {
            'question': {'type': 'string'},
            'options': {
              'type': 'array',
              'items': {'type': 'string'},
            },
            'answer': {'type': 'integer', 'description': 'index of the right option, 0-3'},
            'why': {'type': 'string'},
          },
          'required': ['question', 'options', 'answer', 'why'],
          'additionalProperties': false,
        },
      },
    },
    'required': ['questions'],
    'additionalProperties': false,
  };

  Future<(List<QuizQuestion>, double)> quiz({bool wholeNotebook = false}) async {
    final pages = wholeNotebook ? c.notebook.pages.take(8).toList() : [c.page];
    final (j, cost) = await claude.json(
        system: _system,
        prompt: 'Write a 6-question multiple-choice quiz on these notes. Exactly 4 options each, one right. '
            'Keep "why" to one sentence.',
        schema: _quizSchema,
        images: [for (final p in pages) await pageImage(p)]);
    final out = <QuizQuestion>[];
    for (final m in (j['questions'] as List? ?? const []).cast<Map>()) {
      final opts = [for (final o in (m['options'] as List? ?? const [])) '$o'];
      final a = (m['answer'] as num?)?.toInt() ?? -1;
      if (opts.length < 2 || a < 0 || a >= opts.length) continue;
      out.add(QuizQuestion('${m['question']}', opts, a, '${m['why'] ?? ''}'));
    }
    if (out.isEmpty) throw AiError('Claude couldn\'t make a quiz from this page.');
    return (out, cost);
  }

  // ---- Ask Claude: plain-language edits ----------------------------------------

  static final _layouts = [for (final p in PaperStyle.values) p.name];

  static final List<Map<String, dynamic>> tools = [
    {
      'name': 'insert_space',
      'description': 'Open empty writing room on the current page. "here" pushes everything below the middle of '
          'the screen down; "bottom" makes the page longer.',
      'input_schema': {
        'type': 'object',
        'properties': {
          'where': {
            'type': 'string',
            'enum': ['here', 'bottom']
          },
          'height': {'type': 'number', 'description': 'page units; a line of writing is about 34'},
        },
        'required': ['where'],
      },
    },
    {
      'name': 'add_page',
      'description': 'Add a new page after the current one and go to it.',
      'input_schema': {
        'type': 'object',
        'properties': {
          'layout': {'type': 'string', 'enum': _layouts},
        },
        'required': ['layout'],
      },
    },
    {
      'name': 'set_layout',
      'description': 'Change the paper layout of the current page.',
      'input_schema': {
        'type': 'object',
        'properties': {
          'layout': {'type': 'string', 'enum': _layouts},
        },
        'required': ['layout'],
      },
    },
    {
      'name': 'add_text',
      'description': 'Write typed text on the current page, below what is already there.',
      'input_schema': {
        'type': 'object',
        'properties': {
          'text': {'type': 'string'},
        },
        'required': ['text'],
      },
    },
    {
      'name': 'make_flashcards',
      'description': 'Add flashcard pages (question / answer) after the current page. They join the study deck.',
      'input_schema': {
        'type': 'object',
        'properties': {
          'cards': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'q': {'type': 'string'},
                'a': {'type': 'string'},
              },
              'required': ['q', 'a'],
            },
          },
        },
        'required': ['cards'],
      },
    },
    {
      'name': 'add_practice_questions',
      'description': 'Add a page of practice questions with answers hidden under revision tape.',
      'input_schema': {
        'type': 'object',
        'properties': {
          'questions': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'q': {'type': 'string'},
                'a': {'type': 'string'},
              },
              'required': ['q', 'a'],
            },
          },
        },
        'required': ['questions'],
      },
    },
    {
      'name': 'go_to_page',
      'description': 'Show another page of this notebook. Pages count from 1.',
      'input_schema': {
        'type': 'object',
        'properties': {
          'page': {'type': 'integer'},
        },
        'required': ['page'],
      },
    },
  ];

  /// Carries out a request like "give me more space" or "turn this into
  /// flashcards", with Claude choosing the steps. Returns Claude's short reply.
  Future<(String, double)> command(String request) async {
    final nb = c.notebook;
    final context = 'Notebook "${nb.title}", ${nb.pages.length} pages. Current page ${c.pageIndex + 1}'
        '${c.page.title == null ? '' : ' ("${c.page.title}")'}, layout ${c.page.paper.name}. '
        'The picture shows the current page.';
    final messages = <Map<String, dynamic>>[
      Claude.userMessage('$context\n\nRequest: $request', images: [await pageImage()]),
    ];
    var total = 0.0;
    for (var turn = 0; turn < 5; turn++) {
      final r = await claude.send(
        system: '$_system Use the tools to change the notebook when asked; answer in one or two short '
            'sentences when the request is a question. Never say you cannot see the page: you can.',
        messages: messages,
        tools: tools,
        imageCount: 1,
        maxTokens: 6000,
      );
      total += r.cost;
      final uses = r.toolUses;
      if (uses.isEmpty || r.stopReason != 'tool_use') return (r.text, total);
      messages.add({'role': 'assistant', 'content': r.content});
      messages.add({
        'role': 'user',
        'content': [
          for (final u in uses)
            {
              'type': 'tool_result',
              'tool_use_id': u['id'],
              'content': runTool(u['name'] as String, (u['input'] as Map).cast())
            },
        ],
      });
    }
    return ('Done.', total);
  }

  /// One tool call from Claude, applied to the notebook.
  String runTool(String name, Map<String, dynamic> input) {
    PaperStyle? layout() => PaperStyle.values.asNameMap()[input['layout']];
    switch (name) {
      case 'insert_space':
        final h = ((input['height'] as num?)?.toDouble() ?? 320).clamp(40.0, 2000.0);
        if (input['where'] == 'bottom') {
          c.extendPage(h);
        } else {
          final seen = c.viewRect.value;
          c.insertSpaceAt(seen == null ? c.page.height / 2 : seen.center.dy, height: h);
        }
        return 'Added ${h.round()} units of space.';
      case 'add_page':
        c.addPage(paper: layout());
        return 'Added page ${c.pageIndex + 1}.';
      case 'set_layout':
        final l = layout();
        if (l == null) return 'Unknown layout.';
        c.setPaper(l);
        return 'Layout is now ${l.name}.';
      case 'add_text':
        final text = '${input['text'] ?? ''}'.trim();
        if (text.isEmpty) return 'Nothing to add.';
        final y = _contentBottom(c.page) + 24;
        c.checkpoint();
        final t = TextBlock(
            x: 80,
            y: y,
            width: c.page.width - 160,
            text: text,
            fontSize: 20,
            color: claudeInk,
            hand: handwriting.forClaude);
        c.page.texts.add(t);
        if (y + t.estHeight > c.page.height - 20) c.page.height = y + t.estHeight + 80;
        c.changed();
        return 'Added the text.';
      case 'make_flashcards':
        final cards = _pairs(input['cards']);
        if (cards.isEmpty) return 'No cards given.';
        addFlashcards(cards);
        return 'Added ${cards.length} flashcards.';
      case 'add_practice_questions':
        final qs = _pairs(input['questions']);
        if (qs.isEmpty) return 'No questions given.';
        addPractice(qs);
        return 'Added ${qs.length} questions.';
      case 'go_to_page':
        final i = ((input['page'] as num?)?.toInt() ?? 1) - 1;
        if (i < 0 || i >= c.notebook.pages.length) return 'There is no such page.';
        c.goToPage(i);
        return 'Showing page ${i + 1}.';
    }
    return 'Unknown tool.';
  }

  static double _contentBottom(NotePage p) {
    var y = 60.0;
    for (final s in p.strokes) {
      y = math.max(y, s.bounds.bottom);
    }
    for (final t in p.texts) {
      y = math.max(y, t.bounds.bottom);
    }
    for (final i in p.images.where((i) => !i.locked)) {
      y = math.max(y, i.bounds.bottom);
    }
    return y;
  }
}
