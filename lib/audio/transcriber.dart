import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
// The website can't run whisper.cpp, so it gets a stand-in.
import 'package:whisper_kit/whisper_kit.dart' if (dart.library.js_interop) 'whisper_web.dart';

import '../models/models.dart';
import 'transcript_files.dart' show clockOf;

/// How careful transcription is. Both run on the tablet with no internet
/// once their speech model has been downloaded (a one-time download).
enum TranscriptQuality {
  fast('Fast', 'about 140 MB, quick', WhisperModel.base, 142),
  accurate('Accurate', 'about 470 MB, slower', WhisperModel.small, 466);

  const TranscriptQuality(this.label, this.hint, this.model, this.sizeMb);
  final String label, hint;
  final WhisperModel model;
  final int sizeMb;
}

/// Languages offered for transcription; 'auto' lets the model tell.
const kTranscriptLanguages = <(String, String)>[
  ('auto', 'Detect automatically'),
  ('en', 'English'),
  ('es', 'Spanish'),
  ('fr', 'French'),
  ('de', 'German'),
  ('ar', 'Arabic'),
  ('it', 'Italian'),
  ('pt', 'Portuguese'),
];

/// Where a transcription is: downloading the model (with a fraction), getting
/// the audio ready, or listening.
typedef TranscribeProgress = void Function(String stage, double? fraction);

/// Turns a recording into text, entirely on the device.
abstract class Transcriber {
  Future<bool> hasModel(TranscriptQuality q);
  Future<List<TranscriptLine>> transcribe(String audioPath,
      {TranscriptQuality quality = TranscriptQuality.fast, String language = 'auto', TranscribeProgress? onProgress});
}

/// Whisper (whisper.cpp) on the tablet's processor. The recording is first
/// turned into 16 kHz WAV by Android's own decoder.
class DeviceTranscriber implements Transcriber {
  DeviceTranscriber({this.modelOverride});

  /// Forces a model (the emulator test uses the tiny one).
  final WhisperModel? modelOverride;

  static const _channel = MethodChannel('notes/audio');

  Future<String> _modelDir() async => (await getApplicationSupportDirectory()).path;

  @override
  Future<bool> hasModel(TranscriptQuality q) async => File(q.model.getPath(await _modelDir())).existsSync();

  @override
  Future<List<TranscriptLine>> transcribe(String audioPath,
      {TranscriptQuality quality = TranscriptQuality.fast,
      String language = 'auto',
      TranscribeProgress? onProgress}) async {
    final whisper = Whisper(
      model: modelOverride ?? quality.model,
      modelDir: await _modelDir(),
      onDownloadProgress: (got, total) =>
          onProgress?.call('Downloading the speech model', total > 0 ? got / total : null),
    );
    onProgress?.call('Getting the audio ready', null);
    final wav = '${(await getTemporaryDirectory()).path}/transcribe_${DateTime.now().microsecondsSinceEpoch}.wav';
    await _channel.invokeMethod<int>('toWav16k', {'input': audioPath, 'output': wav});
    try {
      if (modelOverride == null && !await hasModel(quality)) onProgress?.call('Downloading the speech model', 0);
      final threads = Platform.numberOfProcessors.clamp(2, 8);
      final res = await whisper.transcribe(
        transcribeRequest: TranscribeRequest(audio: wav, language: language, threads: threads),
      );
      onProgress?.call('Listening', null);
      final segs = res.segments;
      if (segs == null || segs.isEmpty) {
        final t = res.text.trim();
        return t.isEmpty ? const [] : [TranscriptLine(0, t)];
      }
      return [
        for (final s in segs)
          if (s.text.trim().isNotEmpty && !_noise(s.text)) TranscriptLine(s.fromTs.inMilliseconds, s.text.trim()),
      ];
    } finally {
      try {
        File(wav).deleteSync();
      } catch (_) {}
    }
  }

  /// Whisper marks silence and music as "[BLANK_AUDIO]", "(music)" and so on.
  static bool _noise(String t) => RegExp(r'^\s*[\[(][^\])]*[\])]\s*$').hasMatch(t);
}

/// The transcriber the app uses; tests swap in a fake.
Transcriber transcriber = DeviceTranscriber();

/// "01:23"-style clock for a transcript line.
String transcriptClock(int ms) => clockOf(ms);
