import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../data/local_store.dart';
import '../models/models.dart';
import '../services/language.dart' show addToGoogleCalendar;
import '../study/exams.dart';
import '../study/study_stats.dart';
import '../theme.dart';
import '../widgets/app_icons.dart';

/// Streak, study time per day and per subject, and exam countdowns.
class StatsScreen extends StatefulWidget {
  const StatsScreen({super.key, required this.store});
  final LocalStore store;

  @override
  State<StatsScreen> createState() => _StatsScreenState();
}

class _StatsScreenState extends State<StatsScreen> {
  StudyStats? _stats;
  List<Exam> _exams = [];
  List<Folder> _folders = [];
  List<NotebookMeta> _notebooks = [];
  bool _allTime = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final folders = await widget.store.loadFolders();
    final notebooks = await widget.store.listNotebooks();
    final exams = await Exam.load(widget.store);
    if (!mounted) return;
    setState(() {
      _folders = folders;
      _notebooks = notebooks;
      _stats = StudyStats(notebooks, folders);
      _exams = exams;
    });
  }

  Future<void> _calendar(Exam e) async {
    final when = e.time == null
        ? ''
        : ' at ${(e.time! ~/ 60).toString().padLeft(2, '0')}:${(e.time! % 60).toString().padLeft(2, '0')}';
    await addToGoogleCalendar(
      title: '${e.subject} exam',
      day: e.date,
      startMinute: e.time,
      details: [
        'Exam$when${e.place.isEmpty ? '' : ' in ${e.place}'}.',
        'Added from Notes.',
      ].join(' '),
    );
  }

  Future<void> _revisionDay(Exam e) => addToGoogleCalendar(
        title: 'Start revising: ${e.subject} (exam in 7 days)',
        day: e.date.subtract(const Duration(days: 7)),
        details: 'Your ${e.subject} exam is on ${e.date.day}/${e.date.month}/${e.date.year}. Added from Notes.',
      );

  Future<void> _edit([Exam? existing]) async {
    final subjects = {
      for (final f in _folders.where((f) => f.parentId == null && f.name != 'Inbox')) f.name,
    }.toList()
      ..sort();
    final r = await showDialog<Exam>(
      context: context,
      builder: (_) => _ExamDialog(subjects: subjects, exam: existing),
    );
    if (r == null) return;
    final list = [..._exams.where((e) => e.id != r.id), r];
    await Exam.save(widget.store, list);
    await _load();
    if (!mounted || existing != null) return;
    final add = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add it to Google Calendar?'),
        content: Text('Opens Google Calendar with "${r.subject} exam" on ${r.date.day}/${r.date.month}/${r.date.year}, '
            'ready to save.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add to Google Calendar')),
        ],
      ),
    );
    if (add == true) await _calendar(r);
  }

  Future<void> _delete(Exam e) async {
    await Exam.save(widget.store, _exams.where((x) => x.id != e.id).toList());
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final s = _stats;
    final pal = context.pal;
    final notebookExams = [
      for (final m in _notebooks)
        if (m.deletedAt == null &&
            m.examDate != null &&
            !m.examDate!.isBefore(DateTime.now().subtract(const Duration(days: 1))))
          Exam(id: 'nb:${m.id}', subject: m.title, date: m.examDate!),
    ];
    final upcoming = [..._exams.where((e) => e.daysLeft() >= 0), ...notebookExams]
      ..sort((a, b) => a.date.compareTo(b.date));
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(backgroundColor: pal.bg, title: const Text('Study stats')),
      body: s == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 820),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      _Hero(stats: s),
                      const SizedBox(height: 16),
                      _Section(
                        title: 'Last 14 days',
                        child: _DayBars(days: s.lastDays(14)),
                      ),
                      const SizedBox(height: 16),
                      _Section(
                        title: 'By subject',
                        trailing: SegmentedButton<bool>(
                          showSelectedIcon: false,
                          style: const ButtonStyle(visualDensity: VisualDensity.compact),
                          segments: const [
                            ButtonSegment(value: false, label: Text('This week')),
                            ButtonSegment(value: true, label: Text('All time')),
                          ],
                          selected: {_allTime},
                          onSelectionChanged: (v) => setState(() => _allTime = v.first),
                        ),
                        child: _SubjectBars(minutes: _allTime ? s.allTime : s.week, colors: s.subjectColor),
                      ),
                      const SizedBox(height: 16),
                      _Section(
                        title: 'Exams',
                        trailing: FilledButton.tonalIcon(
                          onPressed: () => _edit(),
                          icon: Icon(AppIcons.add, size: 18),
                          label: const Text('Add exam'),
                        ),
                        child: upcoming.isEmpty
                            ? Padding(
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                child: Text(
                                    'Add your exams to see a countdown here and in the library, and put them in your Google Calendar.',
                                    style: TextStyle(color: pal.muted)),
                              )
                            : Column(children: [
                                for (final e in upcoming)
                                  _ExamRow(
                                    exam: e,
                                    fromNotebook: e.id.startsWith('nb:'),
                                    onCalendar: () => _calendar(e),
                                    onRevision: () => _revisionDay(e),
                                    onEdit: e.id.startsWith('nb:') ? null : () => _edit(e),
                                    onDelete: e.id.startsWith('nb:') ? null : () => _delete(e),
                                  ),
                              ]),
                      ),
                    ]),
                  ),
                ),
              ],
            ),
    );
  }
}

class _Hero extends StatelessWidget {
  const _Hero({required this.stats});
  final StudyStats stats;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final pal = context.pal;
    final n = stats.streak;
    Widget figure(String value, String label) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(value, style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800)),
          Text(label, style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontSize: 12)),
        ]);
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient:
            LinearGradient(colors: [scheme.primary, pal.accent2], begin: Alignment.topLeft, end: Alignment.bottomRight),
        boxShadow: pal.shadowFor(8),
      ),
      child: Row(children: [
        Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.18), shape: BoxShape.circle),
          child: Icon(AppIcons.streak, color: n > 0 ? const Color(0xFFFFD166) : Colors.white70, size: 34),
        ),
        const SizedBox(width: 18),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(n == 0 ? 'No streak yet' : '$n-day streak',
                style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w800)),
            const SizedBox(height: 2),
            Text(
              n == 0
                  ? 'Write in any notebook today to start one.'
                  : stats.todayMinutes > 0
                      ? 'You studied today. Keep it going tomorrow.'
                      : 'Study today to keep it alive.',
              style: TextStyle(color: Colors.white.withValues(alpha: 0.85)),
            ),
            const SizedBox(height: 14),
            Wrap(spacing: 28, runSpacing: 10, children: [
              figure(formatMinutes(stats.todayMinutes), 'today'),
              figure(formatMinutes(stats.weekMinutes), 'this week'),
              figure('${stats.best} days', 'best streak'),
            ]),
          ]),
        ),
      ]),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child, this.trailing});
  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
      decoration: BoxDecoration(
        color: pal.panel,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: pal.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text(title, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: pal.text))),
          if (trailing != null) trailing!,
        ]),
        const SizedBox(height: 12),
        child,
      ]),
    );
  }
}

/// One bar per day (one series, so one colour and no legend). Tap or hover
/// a bar for its exact minutes; today's total is written above its bar.
class _DayBars extends StatelessWidget {
  const _DayBars({required this.days});
  final List<(DateTime, int)> days;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final pal = context.pal;
    final most = math.max(30, days.fold(0, (m, d) => math.max(m, d.$2)));
    const h = 120.0;
    const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return Semantics(
      label: 'Minutes studied each day for the last 14 days',
      child: SizedBox(
        height: h + 44,
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          for (final (i, (day, m)) in days.indexed)
            Expanded(
              child: Tooltip(
                message: '${names[day.weekday - 1]} ${day.day}/${day.month}: ${formatMinutes(m)}',
                triggerMode: TooltipTriggerMode.tap,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3), // 2px+ gap between bars
                  child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                    if (i == days.length - 1 && m > 0)
                      Text('$m', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: pal.body)),
                    const SizedBox(height: 2),
                    Container(
                      height: m == 0 ? 2 : math.max(4, h * m / most),
                      decoration: BoxDecoration(
                        color: m == 0 ? pal.border : scheme.primary.withValues(alpha: i == days.length - 1 ? 1 : 0.72),
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(i == days.length - 1 ? 'Today' : names[day.weekday - 1].substring(0, 1),
                        style: TextStyle(fontSize: 11, color: pal.muted)),
                  ]),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Horizontal bars, one row per subject, longest first. The subject's name
/// and minutes are written out; the colour is the folder's own colour.
class _SubjectBars extends StatelessWidget {
  const _SubjectBars({required this.minutes, required this.colors});
  final Map<String, int> minutes;
  final Map<String, int> colors;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final rows = minutes.entries.where((e) => e.value > 0).toList()..sort((a, b) => b.value.compareTo(a.value));
    if (rows.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text('Nothing yet. Time spent writing in a notebook (or with the study timer) shows up here.',
            style: TextStyle(color: pal.muted)),
      );
    }
    final most = rows.first.value;
    return Column(children: [
      for (final e in rows.take(8))
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(children: [
            SizedBox(
              width: 130,
              child: Text(e.key,
                  overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w600, color: pal.body)),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) => Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    width: math.max(4, box.maxWidth * e.value / most),
                    height: 14,
                    decoration: BoxDecoration(
                      color: Color(colors[e.key] ?? 0xFF90A4AE),
                      borderRadius: const BorderRadius.horizontal(right: Radius.circular(4)),
                    ),
                  ),
                ),
              ),
            ),
            SizedBox(
              width: 90,
              child: Text(formatMinutes(e.value),
                  textAlign: TextAlign.end,
                  style: TextStyle(color: pal.muted, fontFeatures: const [FontFeature.tabularFigures()])),
            ),
          ]),
        ),
    ]);
  }
}

class _ExamRow extends StatelessWidget {
  const _ExamRow({
    required this.exam,
    required this.fromNotebook,
    required this.onCalendar,
    required this.onRevision,
    this.onEdit,
    this.onDelete,
  });
  final Exam exam;
  final bool fromNotebook;
  final VoidCallback onCalendar, onRevision;
  final VoidCallback? onEdit, onDelete;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final scheme = Theme.of(context).colorScheme;
    final days = exam.daysLeft();
    final urgent = days <= 3;
    final d = exam.date;
    final time = exam.time == null
        ? ''
        : ' · ${(exam.time! ~/ 60).toString().padLeft(2, '0')}:${(exam.time! % 60).toString().padLeft(2, '0')}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
        decoration: BoxDecoration(color: pal.panelAlt, borderRadius: BorderRadius.circular(16)),
        child: Row(children: [
          Container(
            width: 58,
            padding: const EdgeInsets.symmetric(vertical: 6),
            decoration: BoxDecoration(
              color: urgent ? pal.danger.withValues(alpha: 0.14) : scheme.primaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(children: [
              Text(days < 0 ? '–' : '$days',
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: urgent ? pal.danger : scheme.onPrimaryContainer)),
              Text(days == 1 ? 'day' : 'days',
                  style: TextStyle(fontSize: 11, color: urgent ? pal.danger : scheme.onPrimaryContainer)),
            ]),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${exam.subject} exam',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: pal.text)),
              Text(
                  '${exam.countdown()} · ${d.day}/${d.month}/${d.year}$time'
                  '${exam.place.isEmpty ? '' : ' · ${exam.place}'}${fromNotebook ? ' · set on the notebook' : ''}',
                  style: TextStyle(color: pal.muted, fontSize: 13)),
            ]),
          ),
          IconButton(tooltip: 'Add to Google Calendar', onPressed: onCalendar, icon: Icon(AppIcons.calendarAdd)),
          MenuAnchor(
            menuChildren: [
              MenuItemButton(
                  leadingIcon: Icon(AppIcons.calendar, size: 20),
                  onPressed: onRevision,
                  child: const Text('Add a "start revising" day a week before')),
              if (onEdit != null)
                MenuItemButton(
                    leadingIcon: Icon(AppIcons.rename, size: 20), onPressed: onEdit, child: const Text('Edit')),
              if (onDelete != null)
                MenuItemButton(
                    leadingIcon: Icon(AppIcons.delete, size: 20), onPressed: onDelete, child: const Text('Remove')),
            ],
            builder: (context, ctl, _) => IconButton(
              tooltip: 'More',
              onPressed: () => ctl.isOpen ? ctl.close() : ctl.open(),
              icon: Icon(AppIcons.more),
            ),
          ),
        ]),
      ),
    );
  }
}

class _ExamDialog extends StatefulWidget {
  const _ExamDialog({required this.subjects, this.exam});
  final List<String> subjects;
  final Exam? exam;

  @override
  State<_ExamDialog> createState() => _ExamDialogState();
}

class _ExamDialogState extends State<_ExamDialog> {
  late final _subject = TextEditingController(text: widget.exam?.subject ?? '');
  late final _place = TextEditingController(text: widget.exam?.place ?? '');
  late DateTime _date = widget.exam?.date ?? DateTime.now().add(const Duration(days: 14));
  late int? _time = widget.exam?.time;

  @override
  void dispose() {
    _subject.dispose();
    _place.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _date.isBefore(now) ? now : _date,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 730)),
    );
    if (d != null) setState(() => _date = d);
  }

  Future<void> _pickTime() async {
    final t = await showTimePicker(
        context: context,
        initialTime:
            _time == null ? const TimeOfDay(hour: 9, minute: 0) : TimeOfDay(hour: _time! ~/ 60, minute: _time! % 60));
    if (t != null) setState(() => _time = t.hour * 60 + t.minute);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.exam == null ? 'Add an exam' : 'Edit exam'),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(
            controller: _subject,
            autofocus: widget.exam == null,
            decoration: const InputDecoration(labelText: 'Subject', hintText: 'Anatomy'),
          ),
          if (widget.subjects.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final s in widget.subjects.take(10))
                ActionChip(label: Text(s), onPressed: () => setState(() => _subject.text = s)),
            ]),
          ],
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _pickDate,
                icon: Icon(AppIcons.calendar, size: 18),
                label: Text('${_date.day}/${_date.month}/${_date.year}'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _pickTime,
                icon: Icon(AppIcons.timer, size: 18),
                label: Text(_time == null
                    ? 'All day'
                    : '${(_time! ~/ 60).toString().padLeft(2, '0')}:${(_time! % 60).toString().padLeft(2, '0')}'),
              ),
            ),
          ]),
          const SizedBox(height: 8),
          TextField(controller: _place, decoration: const InputDecoration(labelText: 'Room (optional)')),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            final s = _subject.text.trim();
            if (s.isEmpty) return;
            Navigator.pop(
                context,
                Exam(
                    id: widget.exam?.id,
                    subject: s,
                    date: DateTime(_date.year, _date.month, _date.day),
                    time: _time,
                    place: _place.text.trim()));
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
