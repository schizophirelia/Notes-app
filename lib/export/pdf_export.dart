import 'dart:io';
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/models.dart';
import 'page_renderer.dart';

/// Builds a PDF of a notebook: one PDF page per notebook page, drawn as a
/// sharp image so handwriting, highlighter and imported pages look exactly
/// as they do in the app.
class PdfExporter {
  /// Page points to PDF points: 1000 page points = A4 width (595 pt).
  static const double _pt = 595.0 / kPageWidth;

  static Future<Uint8List> build(
    Notebook nb, {
    required String assetsDir,
    List<int>? pageIndexes,
    bool withTapes = false,
    double scale = 1.6,
    void Function(int done, int total)? onProgress,
  }) async {
    final doc = pw.Document(title: nb.title, creator: 'Notes');
    final renderer = PageRenderer(assetsDir);
    final indexes = pageIndexes ?? [for (var i = 0; i < nb.pages.length; i++) i];
    try {
      for (final (n, i) in indexes.indexed) {
        final page = nb.pages[i];
        final img = await renderer.render(page, scale: scale, withTapes: withTapes);
        final bytes = await PageRenderer.rgba(img);
        final image = pw.RawImage(bytes: bytes, width: img.width, height: img.height);
        img.dispose();
        doc.addPage(pw.Page(
          pageFormat: PdfPageFormat(page.width * _pt, page.height * _pt, marginAll: 0),
          build: (_) => pw.Image(image, fit: pw.BoxFit.fill),
        ));
        onProgress?.call(n + 1, indexes.length);
      }
    } finally {
      renderer.dispose();
    }
    return doc.save();
  }

  /// A file name made from the notebook title.
  static String fileName(String title) {
    final clean = title.replaceAll(RegExp(r'[^\w\- ]+'), '').trim();
    return '${clean.isEmpty ? 'Notes' : clean}.pdf';
  }

  /// Writes [bytes] to a temporary file for sharing.
  static Future<File> writeTemp(Uint8List bytes, String name) async {
    final dir = await Directory.systemTemp.createTemp('notes_export');
    final f = File('${dir.path}/$name');
    await f.writeAsBytes(bytes);
    return f;
  }
}
