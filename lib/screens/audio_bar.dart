import 'package:material_ui/material_ui.dart';

import '../audio/audio_controller.dart';
import '../theme.dart';
import '../widgets/app_icons.dart';
import '../widgets/asset_image.dart' show onWebsite;
import 'transcript_sheet.dart';

/// Recording and playback controls, floating under the app bar.
class AudioBar extends StatelessWidget {
  const AudioBar({super.key, required this.a, required this.onClose});
  final AudioController a;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: a,
      builder: (context, _) {
        if (a.isRecording) {
          return FloatingBar(
            padding: const EdgeInsets.fromLTRB(16, 6, 6, 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const _Pulse(),
              const SizedBox(width: 10),
              Text('Recording  ${formatMs(a.recordedMs)}',
                  style: const TextStyle(fontWeight: FontWeight.w700, fontFeatures: [FontFeature.tabularFigures()])),
              const SizedBox(width: 6),
              Text('· your notes are synced to the audio', style: TextStyle(color: context.pal.muted)),
              const SizedBox(width: 10),
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: context.pal.danger),
                onPressed: a.stopRecording,
                icon: Icon(AppIcons.stop, size: 18),
                label: const Text('Stop'),
              ),
            ]),
          );
        }
        final r = a.current ?? (a.recordings.isEmpty ? null : a.recordings.last);
        final dur = (r?.durationMs ?? 0).toDouble();
        final spoken = a.spokenNow;
        return FloatingBar(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              if (!onWebsite)
                IconButton(
                  tooltip: 'Record',
                  onPressed: () async {
                    final ok = await a.startRecording();
                    if (!ok && context.mounted && a.error != null) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(a.error!)));
                    }
                  },
                  icon: Icon(AppIcons.micOn, color: context.pal.danger),
                ),
              if (r != null) ...[
                IconButton.filledTonal(
                  tooltip: a.playing ? 'Pause' : 'Play',
                  onPressed: a.togglePlay,
                  icon: Icon(a.playing ? AppIcons.pause : AppIcons.play),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Recordings',
                  onSelected: (id) => a.select(a.recordings.firstWhere((x) => x.id == id)),
                  itemBuilder: (_) => [
                    for (final x in a.recordings.reversed)
                      CheckedPopupMenuItem(
                          value: x.id, checked: x == r, child: Text('${x.name} · ${formatMs(x.durationMs)}')),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(r.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  ),
                ),
                SizedBox(
                  width: 160,
                  child: Slider(
                    value: a.positionMs.clamp(0, dur.round()).toDouble(),
                    max: dur <= 0 ? 1 : dur,
                    onChanged: dur <= 0 ? null : (v) => a.seek(v.round()),
                  ),
                ),
                Text('${formatMs(a.positionMs)} / ${formatMs(r.durationMs)}',
                    style: TextStyle(fontFeatures: [FontFeature.tabularFigures()], color: context.pal.muted)),
                const SizedBox(width: 8),
                ValueListenableBuilder(
                  valueListenable: TranscriptionJobs.status,
                  builder: (context, jobs, _) {
                    final job = jobs[r.id];
                    if (job != null) {
                      final (stage, f) = job;
                      return Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2.4, value: f)),
                          const SizedBox(width: 8),
                          Text(f == null ? '$stage…' : '$stage ${(f * 100).round()}%',
                              style: TextStyle(color: context.pal.muted)),
                        ]),
                      );
                    }
                    return r.hasTranscript
                        ? TextButton.icon(
                            onPressed: () => showTranscript(context, a, r),
                            icon: Icon(AppIcons.transcript, size: 18),
                            label: const Text('Transcript'),
                          )
                        : onWebsite
                            ? const SizedBox.shrink()
                            : TextButton.icon(
                                onPressed: () => startTranscription(context, a, r),
                                icon: Icon(AppIcons.transcript, size: 18),
                                label: const Text('Transcribe'),
                              );
                  },
                ),
                IconButton(
                  tooltip: a.c.tapToPlay ? 'The pen plays words: tap to write again' : 'Tap words with the pen too',
                  isSelected: a.c.tapToPlay,
                  onPressed: () {
                    a.c.tapToPlay = !a.c.tapToPlay;
                    a.c.changed(save: false);
                  },
                  icon: Icon(AppIcons.headphones, size: 20),
                ),
                IconButton(
                  tooltip: 'Delete this recording',
                  onPressed: () => a.delete(r),
                  icon: Icon(AppIcons.delete, size: 20),
                ),
              ] else
                const Padding(
                  padding: EdgeInsets.only(right: 8),
                  child: Text('Record a lecture: your notes will be linked to the audio.'),
                ),
              IconButton(tooltip: 'Close audio', onPressed: onClose, icon: Icon(AppIcons.close, size: 18)),
            ]),
            if (r != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 620),
                  child: Text(
                    a.error ?? spoken ?? 'Tap a word you wrote or typed to hear that moment',
                    key: const ValueKey('spoken-now'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        color: a.error != null
                            ? context.pal.danger
                            : (spoken == null ? context.pal.muted : context.pal.text),
                        fontSize: spoken == null ? 12.5 : 15),
                  ),
                ),
              ),
          ]),
        );
      },
    );
  }
}

class _Pulse extends StatefulWidget {
  const _Pulse();

  @override
  State<_Pulse> createState() => _PulseState();
}

class _PulseState extends State<_Pulse> with SingleTickerProviderStateMixin {
  late final _a = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))..repeat(reverse: true);

  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: Tween(begin: 0.35, end: 1.0).animate(_a),
        child: Container(
            width: 12, height: 12, decoration: BoxDecoration(color: context.pal.danger, shape: BoxShape.circle)),
      );
}
