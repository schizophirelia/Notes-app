import 'dart:async';

import 'package:flutter/foundation.dart';

import '../canvas/notebook_controller.dart';
import '../models/models.dart';
import 'audio_service.dart';
import 'transcript_files.dart';

/// Lecture recording synced to the notes: while recording, every stroke is
/// stamped with the time; later, tapping the ink plays from that moment and
/// replay fades in the notes as they were written.
class AudioController extends ChangeNotifier {
  AudioController(this.c, this.service, this.assetsDir);
  final NotebookController c;
  final AudioService service;
  final String assetsDir;

  Recording? recording; // being recorded now
  Recording? current; // selected for playback
  bool playing = false;
  int positionMs = 0;
  DateTime? _startedAt;
  Timer? _tick;
  StreamSubscription<int>? _posSub;
  StreamSubscription<bool>? _playSub;
  String? error;

  bool get isRecording => recording != null;
  int get recordedMs => _startedAt == null ? 0 : DateTime.now().difference(_startedAt!).inMilliseconds;
  List<Recording> get recordings => c.notebook.recordings;

  String pathOf(Recording r) => '$assetsDir/${r.file}';

  void _listen() {
    _posSub ??= service.positionMs.listen((ms) {
      positionMs = ms;
      if (current != null) c.setReplay(playing ? current!.id : null, ms);
      notifyListeners();
    });
    _playSub ??= service.playing.listen((p) {
      playing = p;
      if (!p) c.setReplay(null, 0);
      notifyListeners();
    });
  }

  Future<bool> startRecording() async {
    error = null;
    if (!await service.hasPermission()) {
      error = 'Microphone permission is needed to record.';
      notifyListeners();
      return false;
    }
    if (playing) await service.pause();
    final n = recordings.length + 1;
    final r = Recording(file: 'rec_${newId()}.m4a', name: 'Recording $n');
    await service.startRecording(pathOf(r));
    recording = r;
    _startedAt = DateTime.now();
    c.startRecordingStamp(r.id);
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => notifyListeners());
    notifyListeners();
    return true;
  }

  Future<void> stopRecording() async {
    final r = recording;
    if (r == null) return;
    await service.stopRecording();
    _tick?.cancel();
    r.durationMs = recordedMs;
    recording = null;
    _startedAt = null;
    c.stopRecordingStamp();
    c.notebook.recordings.add(r);
    current = r;
    c.changed();
    notifyListeners();
  }

  Future<void> select(Recording r) async {
    if (playing) await service.pause();
    current = r;
    positionMs = 0;
    notifyListeners();
  }

  Future<void> togglePlay() async {
    final r = current ?? (recordings.isEmpty ? null : recordings.last);
    if (r == null) return;
    _listen();
    current = r;
    if (playing) {
      await service.pause();
    } else {
      await service.play(pathOf(r), fromMs: positionMs >= r.durationMs - 300 ? 0 : positionMs);
    }
    notifyListeners();
  }

  Future<void> seek(int ms) async {
    positionMs = ms;
    await service.seek(ms);
    notifyListeners();
  }

  /// Plays the moment [s] was written (a couple of seconds before it).
  Future<void> playStroke(Stroke s) async {
    final r = recordings.where((r) => r.id == s.audioId).firstOrNull;
    if (r == null) return;
    _listen();
    current = r;
    positionMs = ((s.audioMs ?? 0) - 2000).clamp(0, r.durationMs);
    await service.play(pathOf(r), fromMs: positionMs);
    notifyListeners();
  }

  Future<void> delete(Recording r) async {
    if (current == r) {
      if (playing) await service.pause();
      current = null;
    }
    c.notebook.recordings.remove(r);
    await TranscriptFiles(c.store).remove(r);
    for (final p in c.notebook.pages) {
      for (final s in p.strokes) {
        if (s.audioId == r.id) {
          s.audioId = null;
          s.audioMs = null;
        }
      }
    }
    c.changed();
    notifyListeners();
  }

  @override
  void dispose() {
    _tick?.cancel();
    _posSub?.cancel();
    _playSub?.cancel();
    if (recording != null) stopRecording();
    service.dispose();
    super.dispose();
  }
}

String formatMs(int ms) {
  final s = ms ~/ 1000;
  final m = s ~/ 60;
  return '${m.toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
}
