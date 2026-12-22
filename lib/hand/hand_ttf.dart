import 'dart:math' as math;
import 'dart:typed_data';

import 'hand_doc.dart';

const _unitsPerEm = 2048;

/// Above and below the baseline, like the app's normal font, so lines of
/// text keep their distance when a text box changes font.
const _ascent = 2048, _descent = 540;

/// Makes a TrueType font of [shapes] (keys are single characters). A real
/// font rather than drawings, so wrapping, the cursor, selecting text and
/// the website all work with it as with any other text.
Uint8List buildHandTtf(Map<String, HandShape> shapes, {required String family, bool bold = false}) {
  final chars = shapes.keys.where((c) => c.length == 1).toList()
    ..sort((a, b) => a.codeUnitAt(0).compareTo(b.codeUnitAt(0)));
  int units(double em) => (em * _unitsPerEm).round().clamp(-16000, 16000);

  final glyf = _Bytes(), loca = _Bytes(), hmtx = _Bytes();
  var maxPoints = 0, maxContours = 0, widest = 0, total = 0;
  var fontL = 0, fontB = 0, fontR = 0, fontT = 0;
  void glyph(HandShape? s) {
    loca.u32(glyf.length);
    final advance = units(s?.advance ?? 0.6);
    widest = math.max(widest, advance);
    total += advance;
    final outlines = s?.outlines(extra: bold ? 0.016 : 0) ?? const [];
    if (outlines.isEmpty) {
      hmtx
        ..u16(advance)
        ..i16(0);
      return;
    }
    // Fonts measure upwards.
    final points = [
      for (final o in outlines) [for (final p in o) (units(p.dx), units(-p.dy))]
    ];
    final flat = points.expand((o) => o).toList();
    final xs = flat.map((p) => p.$1), ys = flat.map((p) => p.$2);
    final l = xs.reduce(math.min), r = xs.reduce(math.max), b = ys.reduce(math.min), t = ys.reduce(math.max);
    (fontL, fontB, fontR, fontT) = (math.min(fontL, l), math.min(fontB, b), math.max(fontR, r), math.max(fontT, t));
    maxPoints = math.max(maxPoints, flat.length);
    maxContours = math.max(maxContours, points.length);
    hmtx
      ..u16(advance)
      ..i16(l);
    glyf
      ..i16(points.length)
      ..i16(l)
      ..i16(b)
      ..i16(r)
      ..i16(t);
    var end = -1;
    for (final o in points) {
      glyf.u16(end += o.length);
    }
    glyf.u16(0); // no hinting instructions
    for (var i = 0; i < flat.length; i++) {
      glyf.u8(0x01); // a corner, not a curve
    }
    var x = 0, y = 0;
    for (final p in flat) {
      glyf.i16(p.$1 - x);
      x = p.$1;
    }
    for (final p in flat) {
      glyf.i16(p.$2 - y);
      y = p.$2;
    }
    glyf.pad();
  }

  glyph(null); // what a font shows for characters it doesn't have
  for (final c in chars) {
    glyph(shapes[c]);
  }
  loca.u32(glyf.length);
  final count = chars.length + 1;

  final head = _Bytes()
    ..u32(0x00010000)
    ..u32(0x00010000)
    ..u32(0) // checksum, filled in at the end
    ..u32(0x5F0F3CF5)
    ..u16(0x0003)
    ..u16(_unitsPerEm)
    ..u32(0)
    ..u32(0)
    ..u32(0)
    ..u32(0)
    ..i16(fontL)
    ..i16(fontB)
    ..i16(fontR)
    ..i16(fontT)
    ..u16(bold ? 1 : 0)
    ..u16(8)
    ..i16(2)
    ..i16(1) // 32-bit offsets in loca
    ..i16(0);
  final hhea = _Bytes()
    ..u32(0x00010000)
    ..i16(_ascent)
    ..i16(-_descent)
    ..i16(0)
    ..u16(widest)
    ..i16(fontL)
    ..i16(0)
    ..i16(fontR)
    ..i16(1)
    ..zeros(14)
    ..u16(count);
  final maxp = _Bytes()
    ..u32(0x00010000)
    ..u16(count)
    ..u16(maxPoints)
    ..u16(maxContours)
    ..u16(0)
    ..u16(0)
    ..u16(2)
    ..zeros(16);
  final os2 = _Bytes()
    ..u16(4)
    ..i16(total ~/ count)
    ..u16(bold ? 700 : 400)
    ..u16(5)
    ..u16(0)
    ..i16(1434)
    ..i16(1331)
    ..i16(0)
    ..i16(287) // subscripts
    ..i16(1434)
    ..i16(1331)
    ..i16(0)
    ..i16(977) // superscripts
    ..i16(102)
    ..i16(530) // strikethrough
    ..i16(0)
    ..zeros(10 + 16) // panose, unicode ranges
    ..tag('NOTE')
    ..u16(bold ? 0x20 : 0x40)
    ..u16(chars.isEmpty ? 0 : chars.first.codeUnitAt(0))
    ..u16(chars.isEmpty ? 0 : chars.last.codeUnitAt(0))
    ..i16(_ascent)
    ..i16(-_descent)
    ..i16(0)
    ..u16(_ascent)
    ..u16(_descent)
    ..u32(1)
    ..u32(0)
    ..i16((HandDoc.xHeight * _unitsPerEm).round())
    ..i16((0.72 * _unitsPerEm).round())
    ..u16(0)
    ..u16(32)
    ..u16(0);
  final post = _Bytes()
    ..u32(0x00030000)
    ..u32(0)
    ..i16(-200)
    ..i16(100)
    ..zeros(20);

  final tables = {
    'OS/2': os2,
    'cmap': _cmap([for (final c in chars) c.codeUnitAt(0)]),
    'glyf': glyf,
    'head': head,
    'hhea': hhea,
    'hmtx': hmtx,
    'loca': loca,
    'maxp': maxp,
    'name': _name(family, bold ? 'Bold' : 'Regular'),
    'post': post,
  };
  return _file(tables);
}

/// Which glyph shows which character (format 4). [codes] are in order;
/// glyph 0 is "missing", so the first code is glyph 1.
_Bytes _cmap(List<int> codes) {
  final runs = <(int, int, int)>[]; // first code, last code, first glyph
  for (final (i, code) in codes.indexed) {
    if (runs.isNotEmpty && runs.last.$2 == code - 1) {
      runs.last = (runs.last.$1, code, runs.last.$3);
    } else {
      runs.add((code, code, i + 1));
    }
  }
  runs.add((0xFFFF, 0xFFFF, 0x10000)); // required last run: nothing
  final n = runs.length, power = _powerBelow(n);
  final t = _Bytes()
    ..u16(0)
    ..u16(1)
    ..u16(3)
    ..u16(1)
    ..u32(12)
    ..u16(4)
    ..u16(16 + 8 * n)
    ..u16(0)
    ..u16(2 * n)
    ..u16(2 * (1 << power))
    ..u16(power)
    ..u16(2 * n - 2 * (1 << power));
  for (final r in runs) {
    t.u16(r.$2);
  }
  t.u16(0);
  for (final r in runs) {
    t.u16(r.$1);
  }
  for (final r in runs) {
    t.u16((r.$3 - r.$1) & 0xFFFF);
  }
  return t..zeros(2 * n);
}

_Bytes _name(String family, String style) {
  final names = {1: family, 2: style, 3: '$family $style', 4: '$family $style', 6: '$family-$style'};
  final text = _Bytes(), t = _Bytes();
  t
    ..u16(0)
    ..u16(names.length)
    ..u16(6 + 12 * names.length);
  for (final MapEntry(key: id, value: s) in names.entries) {
    t
      ..u16(3)
      ..u16(1)
      ..u16(0x409)
      ..u16(id)
      ..u16(s.length * 2)
      ..u16(text.length);
    s.codeUnits.forEach(text.u16);
  }
  return t..bytes(text.done());
}

int _powerBelow(int n) => n.bitLength - 1;

Uint8List _file(Map<String, _Bytes> tables) {
  final n = tables.length, power = _powerBelow(n);
  final top = _Bytes()
    ..u32(0x00010000)
    ..u16(n)
    ..u16(16 << power)
    ..u16(power)
    ..u16(16 * n - (16 << power));
  final body = _Bytes();
  var headAt = 0;
  for (final MapEntry(key: tag, value: t) in tables.entries) {
    final at = 12 + 16 * n + body.length, length = t.length;
    if (tag == 'head') headAt = at;
    t.pad();
    final bytes = t.done();
    top
      ..tag(tag)
      ..u32(_sum(bytes))
      ..u32(at)
      ..u32(length);
    body.bytes(bytes);
  }
  final out = (top..bytes(body.done())).done();
  ByteData.sublistView(out).setUint32(headAt + 8, (0xB1B0AFBA - _sum(out)) & 0xFFFFFFFF);
  return out;
}

int _sum(Uint8List b) {
  final d = ByteData.sublistView(b);
  var s = 0;
  for (var i = 0; i + 3 < b.length; i += 4) {
    s = (s + d.getUint32(i)) & 0xFFFFFFFF;
  }
  return s;
}

/// Collects big-endian numbers.
class _Bytes {
  final _b = BytesBuilder(copy: false);
  int get length => _b.length;
  Uint8List done() => _b.toBytes();
  void u8(int v) => _b.addByte(v & 0xFF);
  void u16(int v) {
    u8(v >> 8);
    u8(v);
  }

  void i16(int v) => u16(v & 0xFFFF);
  void u32(int v) {
    u16(v >> 16);
    u16(v);
  }

  void tag(String s) => s.codeUnits.forEach(u8);
  void zeros(int n) => _b.add(Uint8List(n));
  void bytes(Uint8List v) => _b.add(v);
  void pad() => zeros(-length & 3);
}
