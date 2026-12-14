import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../models/models.dart';

/// Reads handwritten maths as LaTeX with Texo (FormulaNet, AGPL-3.0,
/// github.com/alephpi/Texo), an open-source model that runs on the tablet.
/// Its files are downloaded once (about 80 MB); after that it works offline
/// and never uses the Claude budget.
abstract class MathReader {
  Future<bool> hasModel();

  /// Downloads the model files. [onProgress] gets 0..1.
  Future<void> download({void Function(double)? onProgress});

  /// The LaTeX for [ink], e.g. "\int _ { 0 } ^ { 3 } x ^ { 2 } d x".
  Future<String> read(List<Stroke> ink);
}

/// The model's input: a 384 × 384 picture.
const kMathImageSize = 384;

/// One model file: name, size in bytes.
const _files = [('encoder_model.onnx', 54168561), ('decoder_model.onnx', 25872372)];

/// Pinned to one version of the model files.
const _modelUrl = 'https://huggingface.co/alephpi/FormulaNet/resolve/b2668efe5112082846fde4d446b9bfaab3989533/onnx';

/// Download size, for telling the user.
int get kMathModelMb => (_files.fold<int>(0, (a, f) => a + f.$2) / 1e6).round();

class DeviceMathReader implements MathReader {
  static const _channel = MethodChannel('notes/math');
  List<String>? _vocab;

  Future<Directory> _dir() async => Directory('${(await getApplicationSupportDirectory()).path}/math_model');

  @override
  Future<bool> hasModel() async {
    final d = await _dir();
    for (final (name, size) in _files) {
      final f = File('${d.path}/$name');
      if (!f.existsSync() || f.lengthSync() != size) return false;
    }
    return true;
  }

  @override
  Future<void> download({void Function(double)? onProgress}) async {
    final d = await _dir();
    d.createSync(recursive: true);
    final total = _files.fold<int>(0, (a, f) => a + f.$2);
    var done = 0;
    final client = HttpClient();
    try {
      for (final (name, size) in _files) {
        final out = File('${d.path}/$name');
        if (out.existsSync() && out.lengthSync() == size) {
          done += size;
          continue;
        }
        final part = File('${out.path}.part');
        final req = await client.getUrl(Uri.parse('$_modelUrl/$name'));
        final res = await req.close();
        if (res.statusCode != 200) {
          throw const HttpException('The download didn\'t work. Check the internet and try again.');
        }
        final sink = part.openWrite();
        await for (final chunk in res) {
          sink.add(chunk);
          done += chunk.length;
          onProgress?.call((done / total).clamp(0.0, 1.0));
        }
        await sink.close();
        if (part.lengthSync() != size) {
          part.deleteSync();
          throw const HttpException('The download was cut short. Try again.');
        }
        part.renameSync(out.path);
      }
    } finally {
      client.close();
    }
  }

  Future<List<String>> _tokens() async =>
      _vocab ??= (jsonDecode(await rootBundle.loadString('assets/math/texo_vocab.json')) as List).cast<String>();

  @override
  Future<String> read(List<Stroke> ink) async {
    final pixels = await mathPixels(ink);
    final d = await _dir();
    final ids = await _channel.invokeMethod<Int32List>('read', {
      'encoder': '${d.path}/${_files[0].$1}',
      'decoder': '${d.path}/${_files[1].$1}',
      'pixels': pixels,
      'size': kMathImageSize,
      'maxTokens': 200,
    });
    final vocab = await _tokens();
    return [
      for (final id in ids ?? Int32List(0))
        if (id > 3 && id < vocab.length) vocab[id]
    ].join(' ');
  }
}

/// [ink] drawn the way the model was trained: dark writing on white,
/// cropped to the writing, scaled to fit 384 × 384, centred on black, then
/// normalised. Returns 3 × 384 × 384 floats (channels first).
Future<Float32List> mathPixels(List<Stroke> ink) async {
  const n = kMathImageSize;
  var box = ink.first.bounds;
  for (final s in ink) {
    box = box.expandToInclude(s.bounds);
  }
  final pad = ink.map((s) => s.width).reduce(math.max) / 2 + 1;
  box = box.inflate(pad);
  final k = n / math.max(box.width, box.height);
  final w = box.width * k, h = box.height * k;
  final left = (n - w) / 2, top = (n - h) / 2;

  final rec = ui.PictureRecorder();
  final canvas = ui.Canvas(rec);
  canvas.drawRect(const ui.Rect.fromLTWH(0, 0, n + 0.0, n + 0.0), ui.Paint()..color = const ui.Color(0xFF000000));
  canvas.drawRect(ui.Rect.fromLTWH(left, top, w, h), ui.Paint()..color = const ui.Color(0xFFFFFFFF));
  for (final s in ink) {
    final paint = ui.Paint()
      ..color = const ui.Color(0xFF000000)
      ..style = ui.PaintingStyle.stroke
      ..strokeCap = ui.StrokeCap.round
      ..strokeJoin = ui.StrokeJoin.round
      ..strokeWidth = (s.width * k).clamp(1.5, 4.0);
    final path = ui.Path();
    for (final (i, p) in s.points.indexed) {
      final x = left + (p.x - box.left) * k, y = top + (p.y - box.top) * k;
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    if (s.points.length == 1) {
      path.lineTo(left + (s.points[0].x - box.left) * k + 0.1, top + (s.points[0].y - box.top) * k);
    }
    canvas.drawPath(path, paint);
  }
  final img = await rec.endRecording().toImage(n, n);
  final bytes = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  img.dispose();
  const mean = 0.7931, std = 0.1738;
  final out = Float32List(3 * n * n);
  for (var i = 0; i < n * n; i++) {
    final r = bytes.getUint8(i * 4), g = bytes.getUint8(i * 4 + 1), b = bytes.getUint8(i * 4 + 2);
    final gray = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0;
    final v = (gray - mean) / std;
    out[i] = v;
    out[n * n + i] = v;
    out[2 * n * n + i] = v;
  }
  return out;
}

/// The reader the app uses; tests swap in a fake.
MathReader mathReader = DeviceMathReader();
