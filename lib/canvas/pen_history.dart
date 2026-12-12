import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// A pen sample that Flutter would otherwise drop: where the pen was between
/// two move events. [delta] is relative to the move event it came with, in
/// logical pixels, so it can be mapped like that event's own position.
class PenSample {
  const PenSample(this.delta, this.pressure, this.timeMs);
  final Offset delta;
  final double pressure;
  final double timeMs;
}

/// Collects the in-between pen samples that Android sends over
/// "notes/pen-history" (see MainActivity.dispatchTouchEvent), keyed by the
/// time of the move event they belong to.
class PenHistory {
  PenHistory._();
  static final instance = PenHistory._();

  static const _channel = BasicMessageChannel<Object?>('notes/pen-history', StandardMessageCodec());
  bool _listening = false;
  final _batches = <_Batch>[];

  /// Starts listening (Android only; elsewhere nothing ever arrives).
  void start() {
    if (_listening || kIsWeb) return;
    _listening = true;
    _channel.setMessageHandler((msg) async {
      if (msg is Float64List) add(msg);
      return null;
    });
  }

  /// Takes one message: [event ms, event x, event y, (x, y, pressure, ms)…],
  /// in screen pixels.
  @visibleForTesting
  void add(Float64List m) {
    if (m.length < 7) return;
    _batches.add(_Batch(m));
    if (_batches.length > 8) _batches.removeAt(0);
  }

  /// The samples that came just before the move event at [timeStamp], oldest
  /// first, converted with [devicePixelRatio]. Empty when there were none.
  List<PenSample> takeFor(Duration timeStamp, double devicePixelRatio) {
    final ms = timeStamp.inMicroseconds / 1000.0;
    for (var i = _batches.length - 1; i >= 0; i--) {
      final b = _batches[i];
      if ((b.m[0] - ms).abs() > 1.0) continue;
      _batches.removeRange(0, i + 1); // older ones belong to events already drawn
      final m = b.m;
      final ex = m[1], ey = m[2];
      return [
        for (var k = 3; k + 3 < m.length; k += 4)
          PenSample(Offset((m[k] - ex) / devicePixelRatio, (m[k + 1] - ey) / devicePixelRatio), m[k + 2], m[k + 3]),
      ];
    }
    // Nothing for this event: drop batches older than it.
    _batches.removeWhere((b) => b.m[0] < ms);
    return const [];
  }

  @visibleForTesting
  void clear() => _batches.clear();
}

class _Batch {
  _Batch(this.m);
  final Float64List m;
}
