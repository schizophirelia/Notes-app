import 'dart:async';

import 'package:flutter/foundation.dart';

import '../canvas/notebook_controller.dart';
import '../data/local_store.dart';
import '../errors.dart';
import '../models/models.dart';
import 'audio_service.dart';
import 'transcript_files.dart';

/// Lecture recording synced to the notes: while recording, every stroke and
/// typed word is stamped with the time. Later, tapping a word plays from that
/// moment, and playing a recording fades in the notes as they were written.
class AudioController extends ChangeNotifier {
  AudioController(this.c, this.service, this.assetsDir);
  final NotebookController c;
  final AudioService service;
  final String assetsDir;

  Recording? recording; // being recorded now

  /// Selected for playback. Looked up each time, because a sync can replace
  /// the recordings of an open notebook with newer copies.
  Recording? get current => recordings.where((r) => r.id == _currentId).firstOrNull;
  set current(Recording? r) => _currentId = r?.id;
  String? _currentId;
  Future<bool>? _starting;
  bool _disposed = false;

  bool playing = false;
  int positionMs = 0;
  DateTime? _startedAt;
  Timer? _tick;
  StreamSubscription<int>? _posSub;
  StreamSubscription<bool>? _playSub;
  String? error;

  /// How long before a word playback starts: people write a moment after
  /// they hear something.
  static const leadMs = 2000;

  /// The word that was tapped, highlighted until playback gets to it.
  AudioMoment? _tapped;

  /// Play fades in the notes; playing one word leaves them as they are.
  bool _replay = true;

  bool get isRecording => recording != null;
  int get recordedMs => _startedAt == null ? 0 : DateTime.now().difference(_startedAt!).inMilliseconds;
  List<Recording> get recordings => c.notebook.recordings;

  String pathOf(Recording r) => '$assetsDir/${r.file}';

  void _listen() {
    _posSub ??= service.positionMs.listen((ms) {
      positionMs = ms;
      _showMoment();
      notifyListeners();
    });
    _playSub ??= service.playing.listen((p) {
      playing = p;
      _showMoment();
      notifyListeners();
    });
  }

  /// Marks the word that belongs to what is playing now.
  void _showMoment() {
    final r = current;
    if (r == null || !playing) {
      c.setReplay(null, 0);
      c.setPlayingWord(null);
      return;
    }
    c.setReplay(_replay ? r.id : null, positionMs);
    final t = _tapped;
    var word = t != null && positionMs < t.ms ? t : c.writtenAt(r.id, positionMs);
    if (t != null && positionMs < t.ms + 5000 && (word == null || word.ms <= t.ms)) word = t;
    c.setPlayingWord(word == null ? null : (word.pageId, word.box));
  }

  /// What is being said now, when the recording has been transcribed.
  String? get spokenNow => playing ? current?.transcript.where((l) => l.ms <= positionMs + 300).lastOrNull?.text : null;

  Future<bool> startRecording() async {
    if (isRecording) return true;
    // A second tap on Record while the microphone starts waits for the first.
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  Future<bool> _start() async {
    error = null;
    if (!await service.hasPermission()) {
      error = 'Microphone permission is needed to record.';
      notifyListeners();
      return false;
    }
    if (playing) await service.pause();
    final n = recordings.length + 1;
    final r = Recording(file: 'rec_${newId()}.m4a', name: 'Recording $n');
    LocalStore.unfinishedAssets.add(r.file);
    try {
      await service.startRecording(pathOf(r));
    } catch (e) {
      LocalStore.unfinishedAssets.remove(r.file);
      error = couldnt('start recording', e);
      notifyListeners();
      return false;
    }
    if (_disposed) {
      // The notebook was closed while the microphone was starting.
      await _finish(r);
      return false;
    }
    recording = r;
    _startedAt = DateTime.now();
    c.startRecordingStamp(r.id);
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => notifyListeners());
    notifyListeners();
    return true;
  }

  Future<void> stopRecording() async {
    final r = _keepRecording();
    if (r == null) return;
    c.changed();
    notifyListeners();
    await _finish(r);
  }

  /// Puts the running recording in the notebook.
  Recording? _keepRecording() {
    final r = recording;
    if (r == null) return null;
    _tick?.cancel();
    r.durationMs = recordedMs;
    recording = null;
    _startedAt = null;
    c.stopRecordingStamp();
    c.addRecording(r);
    current = r;
    positionMs = 0;
    return r;
  }

  Future<void> _finish(Recording r) async {
    try {
      await service.stopRecording();
    } finally {
      LocalStore.unfinishedAssets.remove(r.file);
    }
  }

  Future<void> select(Recording r) async {
    if (playing) await service.pause();
    current = r;
    positionMs = 0;
    error = null;
    _tapped = null;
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
      _tapped = null;
      _replay = true;
      await _play(r, positionMs >= r.durationMs - 300 ? 0 : positionMs);
    }
    notifyListeners();
  }

  Future<void> pause() async {
    if (playing) await service.pause();
  }

  Future<void> seek(int ms) async {
    positionMs = ms;
    _tapped = null;
    await service.seek(ms);
    notifyListeners();
  }

  Future<void> _play(Recording r, int fromMs) async {
    error = null;
    try {
      await service.play(pathOf(r), fromMs: fromMs);
    } catch (_) {
      error = 'There is no sound saved for "${r.name}".';
    }
  }

  /// Plays what was being said when the word [m] was written.
  Future<void> playMoment(AudioMoment m) async {
    final r = recordings.where((r) => r.id == m.audioId).firstOrNull;
    if (r == null || isRecording) return;
    _listen();
    current = r;
    _tapped = m;
    _replay = false;
    positionMs = (m.ms - leadMs).clamp(0, r.durationMs);
    await _play(r, positionMs);
    notifyListeners();
  }

  Future<void> delete(Recording r) async {
    if (current?.id == r.id) {
      if (playing) await service.pause();
      current = null;
    }
    c.notebook.recordings.removeWhere((x) => x.id == r.id);
    await TranscriptFiles(c.store).remove(r);
    for (final p in c.notebook.pages) {
      for (final s in p.strokes) {
        if (s.audioId == r.id) {
          s.audioId = null;
          s.audioMs = null;
        }
      }
      for (final t in p.texts) {
        if (t.audio.any((a) => a.audioId == r.id)) t.audio = [...t.audio.where((a) => a.audioId != r.id)];
      }
    }
    c.changed();
    notifyListeners();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _tick?.cancel();
    _posSub?.cancel();
    _playSub?.cancel();
    // Leaving the notebook while recording: the notebook is saved right after
    // this, so the recording goes in now and its file is finished after.
    final r = _keepRecording();
    () async {
      try {
        await _starting;
        if (r != null) await _finish(r);
      } finally {
        await service.dispose();
      }
    }()
        .ignore();
    super.dispose();
  }
}

String formatMs(int ms) {
  final s = ms ~/ 1000;
  final m = s ~/ 60;
  return '${m.toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
}
