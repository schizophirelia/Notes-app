import 'dart:io';

import '../data/local_store.dart';
import '../models/models.dart';

/// "01:23" or "1:02:03".
String clockOf(int ms) {
  final s = ms ~/ 1000;
  final h = s ~/ 3600, m = (s ~/ 60) % 60, sec = s % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
}

/// Transcripts are also kept as plain text files (one per recording) that
/// Drive sync copies into the "Notes transcripts" folder, where Claude can
/// read them.
class TranscriptFiles {
  TranscriptFiles(this.store);
  final LocalStore store;

  Directory get dir => Directory('${store.base.path}/transcripts');

  File fileFor(Recording r) => File('${dir.path}/${r.id}.txt');

  static String titleFor(Notebook nb, Recording r) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final d = r.createdAt.toLocal();
    return '${nb.title} – ${r.name} (${d.day} ${months[d.month - 1]} ${d.year})';
  }

  static String textFor(Notebook nb, Recording r) {
    final d = r.createdAt.toLocal();
    final b = StringBuffer()
      ..writeln(titleFor(nb, r))
      ..writeln('Notebook: ${nb.title}')
      ..writeln('Recorded: ${d.toIso8601String().substring(0, 16).replaceFirst('T', ' ')}'
          ' · length ${clockOf(r.durationMs)}')
      ..writeln();
    for (final l in r.transcript) {
      b.writeln('[${clockOf(l.ms)}] ${l.text}');
    }
    return b.toString();
  }

  /// Writes (or rewrites) the transcript file for [r].
  Future<void> save(Notebook nb, Recording r) async {
    await dir.create(recursive: true);
    // First line is the Drive title; the file name is the recording id.
    await fileFor(r).writeAsString(textFor(nb, r));
  }

  Future<void> remove(Recording r) async {
    final f = fileFor(r);
    if (await f.exists()) await f.delete();
  }

  /// Every transcript file, for Drive sync.
  Future<List<File>> all() async {
    if (!await dir.exists()) return const [];
    return [
      await for (final e in dir.list())
        if (e is File && e.path.endsWith('.txt')) e
    ];
  }
}
