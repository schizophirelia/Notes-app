import 'dart:async';

import 'package:flutter/services.dart';

/// Things Android can open the app for: the Quick note widget, or a PDF
/// shared to Notes / opened with Notes from Google Drive, Files or Gmail.
sealed class LaunchAction {
  const LaunchAction();
  static LaunchAction? parse(String? raw) {
    if (raw == null) return null;
    if (raw == 'quickNote') return const QuickNote();
    if (raw.startsWith('pdf:')) return IncomingPdf(raw.substring(4));
    return null;
  }
}

class QuickNote extends LaunchAction {
  const QuickNote();
}

class IncomingPdf extends LaunchAction {
  const IncomingPdf(this.path);
  final String path;
}

class LaunchActions {
  LaunchActions._();
  static final instance = LaunchActions._();

  static const _channel = MethodChannel('notes/launch');
  final _events = StreamController<LaunchAction>.broadcast();
  bool _listening = false;

  /// New launches while the app is open.
  Stream<LaunchAction> get stream {
    if (!_listening) {
      _listening = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'launch') {
          final a = LaunchAction.parse(call.arguments as String?);
          if (a != null) _events.add(a);
        }
      });
    }
    return _events.stream;
  }

  /// What the app was started for, if anything (asked once at start).
  Future<LaunchAction?> takePending() async {
    try {
      return LaunchAction.parse(await _channel.invokeMethod<String>('takePending'));
    } on MissingPluginException {
      return null; // not on Android (tests, iPad)
    } on PlatformException {
      return null;
    }
  }

  /// For tests.
}
