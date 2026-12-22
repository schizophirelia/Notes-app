import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../ai/claude.dart';
import '../ai/notebook_ai.dart';
import '../data/local_store.dart';
import '../hand/handwriting.dart';
import '../theme.dart';
import '../widgets/app_icons.dart';

// ---- Claude settings: key, monthly cap, usage ------------------------------------

Future<void> showClaudeSettings(BuildContext context, LocalStore store) =>
    showDialog(context: context, builder: (_) => _ClaudeSettings(store: store));

class _ClaudeSettings extends StatefulWidget {
  const _ClaudeSettings({required this.store});
  final LocalStore store;
  @override
  State<_ClaudeSettings> createState() => _ClaudeSettingsState();
}

class _ClaudeSettingsState extends State<_ClaudeSettings> {
  final _key = TextEditingController();
  late final _budget = AiBudget(widget.store);
  bool _hasKey = false, _busy = false;
  String? _status;
  double _spent = 0, _cap = 5;
  int _requests = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final has = await Claude.hasKey();
    final b = await _budget.read();
    if (!mounted) return;
    setState(() {
      _hasKey = has;
      _spent = b.spent;
      _cap = b.cap;
      _requests = b.requests;
    });
  }

  Future<void> _save() async {
    final k = _key.text.trim();
    if (!k.startsWith('sk-ant-')) {
      setState(() => _status = 'That doesn\'t look like a Claude API key (they start with sk-ant-).');
      return;
    }
    setState(() {
      _busy = true;
      _status = 'Checking the key…';
    });
    final err = await Claude.testKey(k);
    if (!mounted) return;
    if (err == null) {
      await keyStore.write(k);
      _key.clear();
    }
    setState(() {
      _busy = false;
      _status = err ?? 'Key saved. It stays on this tablet, in encrypted storage.';
    });
    await _load();
  }

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final frac = _cap <= 0 ? 1.0 : (_spent / _cap).clamp(0.0, 1.0);
    return AlertDialog(
      icon: Icon(AppIcons.claude, color: Theme.of(context).colorScheme.primary),
      title: const Text('Claude'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
                _hasKey
                    ? 'Connected with your API key.'
                    : 'Paste your Claude API key to turn on explain, check, solve, flashcards, quizzes and Ask Claude.',
                style: TextStyle(color: p.body)),
            const SizedBox(height: 12),
            TextField(
              controller: _key,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: _hasKey ? 'Replace key' : 'API key',
                hintText: 'sk-ant-…',
                prefixIcon: Icon(AppIcons.apiKey, size: 20),
                suffixIcon: IconButton(
                  tooltip: 'Paste',
                  icon: Icon(AppIcons.paste, size: 18),
                  onPressed: () async {
                    final d = await Clipboard.getData('text/plain');
                    if (d?.text != null) _key.text = d!.text!.trim();
                  },
                ),
              ),
            ),
            if (_status != null) ...[
              const SizedBox(height: 8),
              Text(_status!, style: TextStyle(color: p.muted, fontSize: 13)),
            ],
            const SizedBox(height: 18),
            Row(children: [
              Icon(AppIcons.meter, size: 18, color: p.muted),
              const SizedBox(width: 8),
              Expanded(
                child: Text('This month: ${formatCost(_spent)} of \$${_cap.toStringAsFixed(0)} · $_requests requests',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
            ]),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: frac,
                minHeight: 8,
                color: frac > 0.85 ? p.danger : null,
                backgroundColor: p.panelAlt,
              ),
            ),
            const SizedBox(height: 12),
            Text('Monthly limit in the app', style: TextStyle(color: p.muted, fontSize: 13)),
            Slider(
              value: _cap.clamp(1, 20),
              min: 1,
              max: 20,
              divisions: 19,
              label: '\$${_cap.round()}',
              onChanged: (v) => setState(() => _cap = v),
              onChangeEnd: (v) => _budget.setCap(v.roundToDouble()),
            ),
            Text(
                'The app stops before a request could go over this. Set the same limit in the Anthropic Console '
                'as a second lock. Typical costs: explain 0.5–1¢, flashcards from a page 2–4¢.',
                style: TextStyle(color: p.muted, fontSize: 12.5)),
          ]),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () =>
              launchUrl(Uri.parse('https://console.anthropic.com/settings/keys'), mode: LaunchMode.externalApplication),
          child: const Text('Get a key'),
        ),
        if (_hasKey)
          TextButton(
            onPressed: () async {
              await keyStore.write(null);
              setState(() => _status = 'Key removed from this tablet.');
              await _load();
            },
            child: const Text('Remove key'),
          ),
        FilledButton(onPressed: _busy ? null : _save, child: Text(_busy ? 'Checking…' : 'Save key')),
      ],
    );
  }
}

// ---- an answer ---------------------------------------------------------------------

/// Claude's answer, with "Add to page".
Future<void> showAnswerSheet(BuildContext context,
    {required String title, required String text, required double cost, VoidCallback? onAddToPage}) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.7, maxWidth: 760),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(AppIcons.claude, color: const Color(NotebookAi.claudeInk), size: 20),
              const SizedBox(width: 8),
              Text(title, style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
              const Spacer(),
              Text(formatCost(cost), style: TextStyle(color: ctx.pal.faint, fontSize: 12)),
            ]),
            const SizedBox(height: 12),
            Flexible(
              child: SingleChildScrollView(
                child: SelectableText(text,
                    style: handwriting.forClaude
                        ? handwriting.style(const TextStyle(fontSize: 20, height: 1.4))
                        : const TextStyle(fontSize: 16, height: 1.5)),
              ),
            ),
            const SizedBox(height: 16),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              TextButton.icon(
                  onPressed: () => Clipboard.setData(ClipboardData(text: text)),
                  icon: Icon(AppIcons.copy, size: 18),
                  label: const Text('Copy')),
              const SizedBox(width: 8),
              if (onAddToPage != null)
                FilledButton.icon(
                    onPressed: () {
                      onAddToPage();
                      Navigator.pop(ctx);
                    },
                    icon: Icon(AppIcons.add, size: 18),
                    label: const Text('Add to page')),
            ]),
          ]),
        ),
      ),
    ),
  );
}

// ---- quiz ----------------------------------------------------------------------------

class QuizScreen extends StatefulWidget {
  const QuizScreen({super.key, required this.title, required this.questions});
  final String title;
  final List<QuizQuestion> questions;
  @override
  State<QuizScreen> createState() => _QuizScreenState();
}

class _QuizScreenState extends State<QuizScreen> {
  int _i = 0, _score = 0;
  int? _picked;

  @override
  Widget build(BuildContext context) {
    final qs = widget.questions;
    final done = _i >= qs.length;
    final p = context.pal;
    return Scaffold(
      backgroundColor: p.bg,
      appBar: AppBar(title: Text('Quiz · ${widget.title}')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: done
                ? Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(AppIcons.quiz, size: 48, color: Theme.of(context).colorScheme.primary),
                    const SizedBox(height: 16),
                    Text('$_score of ${qs.length} right',
                        style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
                    const SizedBox(height: 24),
                    FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Back to notes')),
                  ])
                : _question(context, qs[_i]),
          ),
        ),
      ),
    );
  }

  Widget _question(BuildContext context, QuizQuestion q) {
    final p = context.pal;
    final scheme = Theme.of(context).colorScheme;
    return ListView(children: [
      Text('Question ${_i + 1} of ${widget.questions.length}', style: TextStyle(color: p.muted)),
      const SizedBox(height: 8),
      Text(q.question, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
      const SizedBox(height: 20),
      for (final (n, o) in q.options.indexed)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Material(
            color: _picked == null
                ? p.panel
                : n == q.answer
                    ? p.success.withValues(alpha: 0.18)
                    : n == _picked
                        ? p.danger.withValues(alpha: 0.16)
                        : p.panel,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: p.border)),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: _picked != null
                  ? null
                  : () => setState(() {
                        _picked = n;
                        if (n == q.answer) _score++;
                      }),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(children: [
                  CircleAvatar(
                      radius: 14,
                      backgroundColor: scheme.primaryContainer,
                      child: Text(String.fromCharCode(65 + n), style: const TextStyle(fontWeight: FontWeight.w700))),
                  const SizedBox(width: 14),
                  Expanded(child: Text(o, style: const TextStyle(fontSize: 16))),
                ]),
              ),
            ),
          ),
        ),
      if (_picked != null) ...[
        const SizedBox(height: 8),
        Text(_picked == q.answer ? 'Right!' : 'Not quite.',
            style: TextStyle(fontWeight: FontWeight.w800, color: _picked == q.answer ? p.success : p.danger)),
        const SizedBox(height: 4),
        Text(q.why, style: TextStyle(color: p.body)),
        const SizedBox(height: 16),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
              onPressed: () => setState(() {
                    _i++;
                    _picked = null;
                  }),
              child: Text(_i + 1 < widget.questions.length ? 'Next' : 'See score')),
        ),
      ],
    ]);
  }
}

// ---- the Ask Claude bar ---------------------------------------------------------------

/// A prompt bar floating over the page, with quick actions.
class AskClaudeBar extends StatefulWidget {
  const AskClaudeBar({super.key, required this.onAsk, required this.onQuick, required this.onClose, this.busy = false});
  final ValueChanged<String> onAsk;
  final ValueChanged<String> onQuick; // summary, cards, quiz, practice
  final VoidCallback onClose;
  final bool busy;
  @override
  State<AskClaudeBar> createState() => _AskClaudeBarState();
}

class _AskClaudeBarState extends State<AskClaudeBar> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _send() {
    final t = _text.text.trim();
    if (t.isEmpty || widget.busy) return;
    widget.onAsk(t);
    _text.clear();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget chip(String id, IconData icon, String label) => Padding(
          padding: const EdgeInsets.only(right: 8),
          child: ActionChip(
            avatar: Icon(icon, size: 16),
            label: Text(label),
            onPressed: widget.busy ? null : () => widget.onQuick(id),
          ),
        );
    return FloatingBar(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            Icon(AppIcons.claude, color: const Color(NotebookAi.claudeInk)),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _text,
                autofocus: true,
                enabled: !widget.busy,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _send(),
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  hintText: widget.busy ? 'Claude is working…' : 'Ask Claude: "give me more space", "add a grid page"…',
                  hintStyle: TextStyle(color: p.faint),
                ),
              ),
            ),
            if (widget.busy)
              const Padding(
                padding: EdgeInsets.all(10),
                child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4)),
              )
            else
              IconButton(tooltip: 'Send', onPressed: _send, icon: Icon(AppIcons.send, size: 20)),
            IconButton(tooltip: 'Close Claude', onPressed: widget.onClose, icon: Icon(AppIcons.close, size: 18)),
          ]),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              chip('summary', AppIcons.summary, 'Summarise page'),
              chip('cards', AppIcons.cards, 'Flashcards from page'),
              chip('quiz', AppIcons.quiz, 'Quiz me'),
              chip('practice', AppIcons.practice, 'Practice questions'),
              chip('space', AppIcons.minus, 'More space'),
            ]),
          ),
        ]),
      ),
    );
  }
}
