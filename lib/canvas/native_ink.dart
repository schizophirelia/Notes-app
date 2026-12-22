import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Fast ink: on Android 10+ the stroke being written is drawn by Android
/// straight to the screen, skipping Flutter's frame pipeline, so the line
/// keeps up with the pen tip (android/app/.../NativeInk.kt). The page then
/// draws the finished stroke as usual, and the fast copy is cleared once the
/// page shows it.
class NativeInk {
  NativeInk._();
  static final instance = NativeInk._();
  static const _ch = MethodChannel('notes/ink');

  /// The tablet can draw fast ink.
  bool available = false;
  Future<void>? _ready;

  /// Sets the fast-ink layer up (once). Safe to call anywhere.
  Future<void> init() => _ready ??= _init();

  Future<void> _init() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      available = await _ch.invokeMethod<bool>('available') ?? false;
    } catch (_) {
      available = false;
    }
  }

  /// The pen stroke that just started is ink: draw it. [widthPx] and
  /// [unitPx] are in screen pixels (unitPx: pixels per page unit, for the
  /// smoothing). Returns whether fast ink is drawing it.
  bool begin({
    required int color,
    required double widthPx,
    required bool fountain,
    required bool pressure,
    required int feel,
    required int smoothing,
    required double unitPx,
  }) {
    if (!available) return false;
    _send('begin', {
      'color': color,
      'widthPx': widthPx,
      'style': fountain ? 1 : 0,
      'pressure': pressure,
      'feel': feel,
      'smoothing': smoothing,
      'unitPx': unitPx,
    });
    return true;
  }

  /// Stop drawing the current stroke and clear it (it became a clean shape,
  /// or was cancelled).
  void drop() {
    if (available) _send('drop');
  }

  /// The page now shows every finished stroke: the fast copies can go.
  void done() {
    if (available) _send('done');
  }

  void _send(String method, [Object? args]) {
    _ch.invokeMethod<void>(method, args).catchError((Object _) {});
  }

  /// For tests on the emulator: what the layer has done.
  Future<Map<String, Object?>> stats() async => (await _ch.invokeMapMethod<String, Object?>('stats')) ?? const {};

  /// For tests on the emulator: a pen event (MotionEvent action 0 down, 2
  /// move, 1 up) at [x], [y] in screen pixels, sent through the app as if
  /// it came from the pen.
  Future<void> testEvent(int action, double x, double y, {double pressure = 0.5}) =>
      _ch.invokeMethod<void>('testEvent', {'action': action, 'x': x, 'y': y, 'pressure': pressure});
}
