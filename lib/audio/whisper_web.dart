/// Stands in for whisper_kit on the website: it runs native code, which a
/// browser can't. Only the parts lib/audio/transcriber.dart uses. The website
/// never offers to transcribe, so none of this is reached.
enum WhisperModel {
  tiny,
  base,
  small;

  String getPath(String dir) => '$dir/$name';
}

class TranscribeRequest {
  const TranscribeRequest({required this.audio, required this.language, required this.threads});
  final String audio, language;
  final int threads;
}

class WhisperSegment {
  const WhisperSegment(this.fromTs, this.text);
  final Duration fromTs;
  final String text;
}

class WhisperResult {
  const WhisperResult(this.text, this.segments);
  final String text;
  final List<WhisperSegment>? segments;
}

class Whisper {
  const Whisper({required this.model, required this.modelDir, this.onDownloadProgress});
  final WhisperModel model;
  final String modelDir;
  final void Function(int got, int total)? onDownloadProgress;

  Future<WhisperResult> transcribe({required TranscribeRequest transcribeRequest}) =>
      throw UnsupportedError('Transcribing works in the tablet app.');
}
