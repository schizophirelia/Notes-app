import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/models.dart';

String dayKey(DateTime t) =>
    '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

/// A Pomodoro timer: focus blocks (25 min) and breaks (5 min). Every full
/// minute of focus is logged on the notebook, by day.
class StudyTimer extends ChangeNotifier {
  StudyTimer(this.notebook, {this.onLogged, this.focusMinutes = 25, this.breakMinutes = 5});

  final Notebook notebook;

  /// Called after a minute is logged, so the notebook gets saved.
  final VoidCallback? onLogged;
  int focusMinutes, breakMinutes;

  bool onBreak = false;
  bool running = false;
  late int remaining = focusMinutes * 60; // seconds
  int _secondsThisMinute = 0;
  int sessionsDone = 0;
  Timer? _tick;

  int get todayMinutes => notebook.studyLog[dayKey(DateTime.now())] ?? 0;
  int get totalMinutes => notebook.studyLog.values.fold(0, (a, b) => a + b);

  String get label {
    final m = remaining ~/ 60, s = remaining % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  void start() {
    if (running) return;
    running = true;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => tick());
    notifyListeners();
  }

  void pause() {
    running = false;
    _tick?.cancel();
    notifyListeners();
  }

  void reset() {
    pause();
    onBreak = false;
    remaining = focusMinutes * 60;
    _secondsThisMinute = 0;
    notifyListeners();
  }

  void setFocus(int minutes) {
    focusMinutes = minutes;
    if (!onBreak) remaining = minutes * 60;
    notifyListeners();
  }

  /// One second passes. Public so tests can drive it.
  void tick() {
    if (remaining > 0) remaining--;
    if (!onBreak && ++_secondsThisMinute >= 60) {
      _secondsThisMinute = 0;
      final k = dayKey(DateTime.now());
      notebook.studyLog[k] = (notebook.studyLog[k] ?? 0) + 1;
      onLogged?.call();
    }
    if (remaining == 0) {
      if (!onBreak) sessionsDone++;
      onBreak = !onBreak;
      remaining = (onBreak ? breakMinutes : focusMinutes) * 60;
      _secondsThisMinute = 0;
      onPhaseEnd?.call(onBreak);
    }
    notifyListeners();
  }

  /// Called when a focus block or break ends (true = a break starts now).
  void Function(bool breakStarts)? onPhaseEnd;

  static String hours(int minutes) =>
      minutes < 60 ? '$minutes min' : '${minutes ~/ 60} h ${minutes % 60 == 0 ? '' : '${minutes % 60} min'}'.trim();

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }
}
