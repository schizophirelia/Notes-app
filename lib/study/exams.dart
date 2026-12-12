import '../data/local_store.dart';
import '../models/models.dart';

/// An exam you're counting down to. Kept in prefs under 'exams'.
class Exam {
  Exam({String? id, required this.subject, required this.date, this.time, this.place = ''}) : id = id ?? newId();
  final String id;
  String subject;
  DateTime date;

  /// Start time as minutes after midnight, or null for an all-day exam.
  int? time;
  String place;

  Map<String, dynamic> toJson() => {
        'id': id,
        'subject': subject,
        'date': date.toIso8601String().substring(0, 10),
        if (time != null) 'time': time,
        if (place.isNotEmpty) 'place': place,
      };

  factory Exam.fromJson(Map<String, dynamic> j) => Exam(
        id: j['id'] as String?,
        subject: j['subject'] as String? ?? 'Exam',
        date: DateTime.tryParse(j['date'] as String? ?? '') ?? DateTime.now(),
        time: j['time'] as int?,
        place: j['place'] as String? ?? '',
      );

  /// Whole days from [now] to the exam (0 = today).
  int daysLeft([DateTime? now]) {
    final t = now ?? DateTime.now();
    return DateTime(date.year, date.month, date.day).difference(DateTime(t.year, t.month, t.day)).inDays;
  }

  String countdown([DateTime? now]) => switch (daysLeft(now)) {
        < 0 => 'Done',
        0 => 'Today',
        1 => 'Tomorrow',
        final d when d < 14 => 'In $d days',
        final d => 'In ${d ~/ 7} weeks${d % 7 == 0 ? '' : ', ${d % 7} d'}',
      };

  static Future<List<Exam>> load(LocalStore store) async {
    final p = await store.loadPrefs();
    final out = [for (final j in p['exams'] as List? ?? const []) Exam.fromJson(Map<String, dynamic>.from(j as Map))];
    out.sort((a, b) => a.date.compareTo(b.date));
    return out;
  }

  static Future<void> save(LocalStore store, List<Exam> exams) async {
    final p = await store.loadPrefs();
    p['exams'] = [for (final e in exams) e.toJson()];
    await store.savePrefs(p);
  }

  /// Exams still to come (or today), soonest first.
  static Future<List<Exam>> upcoming(LocalStore store) async =>
      (await load(store)).where((e) => e.daysLeft() >= 0).toList();
}
