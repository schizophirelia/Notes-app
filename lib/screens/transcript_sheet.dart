import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/audio_controller.dart';
import '../audio/transcriber.dart';
import '../audio/transcript_files.dart';
import '../canvas/notebook_controller.dart';
import '../data/local_store.dart';
import '../models/models.dart';
import '../sync/drive_sync.dart' show SyncState;
import '../theme.dart';
import '../widgets/app_icons.dart';
import 'sync_sheet.dart' show AutoSync;
import '../errors.dart';

/// What transcriptions are running, by recording id: a stage and, while the
/// speech model downloads, how far along it is.
class TranscriptionJobs {
  static final status = ValueNotifier<Map<String, (String, double?)>>({});

  static void _set(String id, (String, double?)? s) {
    final m = Map.of(status.value);
    if (s == null) {
      m.remove(id);
    } else {
      m[id] = s;
    }
    status.value = m;
  }

  static bool running(String id) => status.value.containsKey(id);

  /// Transcribes [r] (from [nb]) on the tablet, saves the text into the
  /// notebook and as a file Drive sync copies to "Notes transcripts".
  static Future<void> run(LocalStore store, Notebook nb, Recording r, String audioPath,
      {required TranscriptQuality quality, required String language}) async {
    if (running(r.id)) return;
    _set(r.id, ('Starting', null));
    try {
      final lines = await transcriber.transcribe(audioPath,
          quality: quality, language: language, onProgress: (stage, f) => _set(r.id, (stage, f)));
      _set(r.id, ('Saving', null));
      // Write into whichever copy of the notebook is open now (it may have
      // been closed and reopened while this ran).
      final c = NotebookController.live[nb.id];
      final book = c?.notebook ?? await store.loadNotebook(nb.id) ?? nb;
      final rec = book.recordings.where((x) => x.id == r.id).firstOrNull;
      if (rec == null) return; // deleted meanwhile
      rec
        ..transcript = [...lines]
        ..transcribedAt = DateTime.now();
      if (c != null) {
        c.changed();
        await c.flush();
      } else {
        await store.save(book);
      }
      await TranscriptFiles(store).save(book, rec);
      AutoSync.kick(store);
    } finally {
      _set(r.id, null);
    }
  }
}

/// Asks how to transcribe (quality and language), then starts it.
Future<void> startTranscription(BuildContext context, AudioController a, Recording r) async {
  final choice = await showDialog<(TranscriptQuality, String)>(
    context: context,
    builder: (_) => const _TranscribeDialog(),
  );
  if (choice == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  unawaited(() async {
    try {
      await TranscriptionJobs.run(a.c.store, a.c.notebook, r, a.pathOf(r), quality: choice.$1, language: choice.$2);
      messenger.showSnackBar(SnackBar(content: Text('"${r.name}" is transcribed')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(couldnt('transcribe "${r.name}"', e))));
    }
  }());
}

class _TranscribeDialog extends StatefulWidget {
  const _TranscribeDialog();

  @override
  State<_TranscribeDialog> createState() => _TranscribeDialogState();
}

class _TranscribeDialogState extends State<_TranscribeDialog> {
  TranscriptQuality _q = TranscriptQuality.fast;
  String _lang = 'auto';
  final _have = <TranscriptQuality, bool>{};

  @override
  void initState() {
    super.initState();
    for (final q in TranscriptQuality.values) {
      transcriber.hasModel(q).then((v) {
        if (mounted) setState(() => _have[q] = v);
      }).catchError((_) {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final needs = _have[_q] == false;
    return AlertDialog(
      title: const Text('Transcribe recording'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Runs on this tablet: free, private, and no Claude budget used.',
              style: TextStyle(color: context.pal.muted)),
          const SizedBox(height: 14),
          SegmentedButton<TranscriptQuality>(
            showSelectedIcon: false,
            segments: [
              for (final q in TranscriptQuality.values) ButtonSegment(value: q, label: Text(q.label)),
            ],
            selected: {_q},
            onSelectionChanged: (s) => setState(() => _q = s.first),
          ),
          const SizedBox(height: 6),
          Text(
            needs
                ? 'First time only: downloads the ${_q.label.toLowerCase()} speech model (${_q.hint}). '
                    'After that it works offline.'
                : _q == TranscriptQuality.fast
                    ? 'Good for clear lectures.'
                    : 'Better with accents, noise and technical words; takes longer.',
            style: TextStyle(fontSize: 12.5, color: context.pal.muted),
          ),
          const SizedBox(height: 14),
          DropdownButtonFormField<String>(
            initialValue: _lang,
            decoration: const InputDecoration(labelText: 'Language'),
            items: [
              for (final (code, name) in kTranscriptLanguages) DropdownMenuItem(value: code, child: Text(name)),
            ],
            onChanged: (v) => setState(() => _lang = v ?? 'auto'),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, (_q, _lang)), child: const Text('Transcribe')),
      ],
    );
  }
}

/// The transcript of a recording: tap a line to hear it, copy it, or put it
/// on a page.
Future<void> showTranscript(BuildContext context, AudioController a, Recording r) => showDialog(
      context: context,
      builder: (_) => _TranscriptDialog(a: a, r: r),
    );

class _TranscriptDialog extends StatefulWidget {
  const _TranscriptDialog({required this.a, required this.r});
  final AudioController a;
  final Recording r;

  @override
  State<_TranscriptDialog> createState() => _TranscriptDialogState();
}

class _TranscriptDialogState extends State<_TranscriptDialog> {
  bool? _driveOn;

  @override
  void initState() {
    super.initState();
    SyncState.load(widget.a.c.store).then((s) {
      if (mounted) setState(() => _driveOn = s.enabled);
    }).catchError((_) {});
  }

  String get _plain => [for (final l in widget.r.transcript) '[${clockOf(l.ms)}] ${l.text}'].join('\n');

  @override
  Widget build(BuildContext context) {
    final r = widget.r;
    final a = widget.a;
    final p = context.pal;
    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 720),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 20, 12, 4),
            child: Row(children: [
              Icon(AppIcons.transcript, color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text('${r.name} · transcript',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: p.text)),
              ),
              IconButton(tooltip: 'Close', onPressed: () => Navigator.pop(context), icon: Icon(AppIcons.close)),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 0, 22, 8),
            child: Text(
              _driveOn == null
                  ? ''
                  : _driveOn!
                      ? 'Saved to Google Drive › Notes transcripts'
                      : 'Goes to Google Drive › Notes transcripts once you\'re signed in to Google (Drive sync).',
              style: TextStyle(fontSize: 12.5, color: p.muted),
            ),
          ),
          const Divider(height: 1),
          Flexible(
            child: r.transcript.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(28),
                    child: Text('No speech was heard in this recording.', style: TextStyle(color: p.muted)),
                  )
                : ListView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    itemCount: r.transcript.length,
                    itemBuilder: (context, i) {
                      final l = r.transcript[i];
                      return InkWell(
                        onTap: () async {
                          await a.select(r);
                          await a.seek(l.ms);
                          if (!a.playing) await a.togglePlay();
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 6),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            SizedBox(
                              width: 64,
                              child: Text(clockOf(l.ms),
                                  style: TextStyle(
                                      color: Theme.of(context).colorScheme.primary,
                                      fontWeight: FontWeight.w700,
                                      fontFeatures: const [FontFeature.tabularFigures()])),
                            ),
                            Expanded(child: Text(l.text, style: TextStyle(color: p.body, height: 1.4))),
                          ]),
                        ),
                      );
                    },
                  ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.tonalIcon(
                onPressed: r.transcript.isEmpty
                    ? null
                    : () {
                        a.c.addTextPage('${r.name} transcript', _plain);
                        Navigator.pop(context);
                      },
                icon: Icon(AppIcons.insert, size: 18),
                label: const Text('Add to a new page'),
              ),
              OutlinedButton.icon(
                onPressed: r.transcript.isEmpty
                    ? null
                    : () async {
                        await Clipboard.setData(ClipboardData(text: _plain));
                        if (context.mounted) {
                          ScaffoldMessenger.of(context)
                              .showSnackBar(const SnackBar(content: Text('Transcript copied')));
                        }
                      },
                icon: Icon(AppIcons.copy, size: 18),
                label: const Text('Copy'),
              ),
              TextButton.icon(
                onPressed: () {
                  Navigator.pop(context);
                  startTranscription(context, a, r);
                },
                icon: Icon(AppIcons.syncNow, size: 18),
                label: const Text('Transcribe again'),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}
