import '../models/models.dart';
import 'study_timer.dart' show dayKey;

/// Study minutes across the whole library: streaks, days and subjects.
class StudyStats {
  StudyStats(List<NotebookMeta> notebooks, List<Folder> folders, {DateTime? now}) : now = now ?? DateTime.now() {
    final byId = {for (final f in folders) f.id: f};
    Folder? top(String? id) {
      var f = id == null ? null : byId[id];
      var guard = 0;
      while (f?.parentId != null && byId[f!.parentId] != null && guard++ < 20) {
        f = byId[f.parentId];
      }
      return f;
    }

    for (final m in notebooks.where((m) => m.deletedAt == null)) {
      final subject = top(m.folderId);
      final name = subject?.name ?? 'Not in a folder';
      subjectColor[name] = subject?.color ?? 0xFF90A4AE;
      for (final e in m.studyLog.entries) {
        perDay[e.key] = (perDay[e.key] ?? 0) + e.value;
        allTime[name] = (allTime[name] ?? 0) + e.value;
        final d = DateTime.tryParse(e.key);
        if (d != null && !d.isBefore(weekStart)) week[name] = (week[name] ?? 0) + e.value;
      }
    }
  }

  final DateTime now;

  /// Minutes per day, all subjects together.
  final perDay = <String, int>{};

  /// Minutes per subject (top-level folder) this week and ever.
  final week = <String, int>{}, allTime = <String, int>{};
  final subjectColor = <String, int>{};

  DateTime get today => DateTime(now.year, now.month, now.day);

  /// Monday of this week.
  DateTime get weekStart => today.subtract(Duration(days: today.weekday - 1));

  int minutesOn(DateTime d) => perDay[dayKey(d)] ?? 0;
  int get todayMinutes => minutesOn(today);
  int get weekMinutes => week.values.fold(0, (a, b) => a + b);
  int get totalMinutes => perDay.values.fold(0, (a, b) => a + b);

  /// Days in a row with some study, up to today. Today not studied yet
  /// doesn't break it: the streak counts up to yesterday until midnight.
  int get streak {
    var d = minutesOn(today) > 0 ? today : today.subtract(const Duration(days: 1));
    var n = 0;
    while (minutesOn(d) > 0) {
      n++;
      d = DateTime(d.year, d.month, d.day - 1);
    }
    return n;
  }

  /// Longest run of study days ever.
  int get best {
    final days = perDay.entries.where((e) => e.value > 0).map((e) => DateTime.parse(e.key)).toList()..sort();
    var bestRun = 0, run = 0;
    DateTime? prev;
    for (final d in days) {
      run = prev != null && d.difference(prev).inHours.abs() <= 25 && d != prev ? run + 1 : 1;
      if (run > bestRun) bestRun = run;
      prev = d;
    }
    return bestRun;
  }

  /// The last [n] days, oldest first: (day, minutes).
  List<(DateTime, int)> lastDays(int n) => [
        for (var i = n - 1; i >= 0; i--)
          (
            DateTime(today.year, today.month, today.day - i),
            minutesOn(DateTime(today.year, today.month, today.day - i))
          ),
      ];
}

/// "1 h 05 min", "35 min".
String formatMinutes(int m) => m < 60 ? '$m min' : '${m ~/ 60} h ${(m % 60).toString().padLeft(2, '0')} min';
