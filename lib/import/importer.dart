import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:google_mlkit_document_scanner/google_mlkit_document_scanner.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pdfx/pdfx.dart';

import '../data/local_store.dart';
import '../models/models.dart';

/// Turns PDFs and photos into pages: each page gets the picture as an image
/// item filling the page width, with blank paper so ink sits on top.
class Importer {
  Importer(this.store);
  final LocalStore store;

  /// Render width in pixels for PDF pages (sharp on tablets when zoomed in).
  static const double _renderWidth = 2048; // crisp text on 2K tablet panels

  /// Lets the user choose a PDF. Returns its path and a title from the file name.
  static Future<({String path, String title})?> pickPdfFile() async {
    final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
    final f = files.isEmpty ? null : files.first;
    if (f == null) return null;
    final title = f.name.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
    if (!kIsWeb) return f.path == null ? null : (path: f.path!, title: title);
    // A browser hands over the content, not a path.
    final copy = File('/picked/${newId()}.pdf');
    await copy.parent.create(recursive: true);
    await copy.writeAsBytes(await f.readAsBytes());
    return (path: copy.path, title: title);
  }

  static Future<PdfDocument> _open(String path) async =>
      kIsWeb ? PdfDocument.openData(await File(path).readAsBytes()) : PdfDocument.openFile(path);

  /// Stands in for the PDF renderer in tests (pdfx needs a real device).
  static Future<List<NotePage>> Function(Importer importer, String notebookId, String path)? testRenderer;

  /// Renders every page of the PDF into the notebook's assets and returns
  /// one writable page per PDF page.
  Future<List<NotePage>> renderPdf(String notebookId, String path,
      {void Function(int done, int total)? onProgress}) async {
    if (testRenderer != null) return testRenderer!(this, notebookId, path);
    final doc = await _open(path);
    final pages = <NotePage>[];
    try {
      for (var i = 1; i <= doc.pagesCount; i++) {
        final p = await doc.getPage(i);
        try {
          final h = _renderWidth * p.height / p.width;
          final img = await p.render(
              width: _renderWidth, height: h, format: PdfPageImageFormat.jpeg, quality: 86, backgroundColor: '#FFFFFF');
          if (img == null) continue;
          final name = await store.addAsset(notebookId, img.bytes, 'jpg');
          pages.add(pageFor(name, p.width, p.height));
        } finally {
          await p.close();
        }
        onProgress?.call(i, doc.pagesCount);
      }
    } finally {
      await doc.close();
    }
    return pages;
  }

  /// Stands in for the answer-key renderer in tests.
  static Future<List<String>> Function(Importer importer, String notebookId, String path)? testAnswerRenderer;

  /// Renders an answer-key PDF to see-through pictures (only the answers
  /// show) and returns their asset names, one per page.
  Future<List<String>> renderAnswers(String notebookId, String path) async {
    if (testAnswerRenderer != null) return testAnswerRenderer!(this, notebookId, path);
    final doc = await _open(path);
    final out = <String>[];
    try {
      for (var i = 1; i <= doc.pagesCount; i++) {
        final p = await doc.getPage(i);
        try {
          final h = _renderWidth * p.height / p.width;
          final img = await p.render(
              width: _renderWidth, height: h, format: PdfPageImageFormat.png, backgroundColor: '#00FFFFFF');
          if (img != null) out.add(await store.addAsset(notebookId, img.bytes, 'png'));
        } finally {
          await p.close();
        }
      }
    } finally {
      await doc.close();
    }
    return out;
  }

  Future<NotePage?> pickPhoto(String notebookId, {required bool camera}) async {
    final x = await ImagePicker().pickImage(
      source: camera ? ImageSource.camera : ImageSource.gallery,
      maxWidth: 2400,
      imageQuality: 88,
    );
    if (x == null) return null;
    final bytes = await x.readAsBytes();
    final size = await imageSize(bytes);
    final ext = x.path.toLowerCase().endsWith('.png') ? 'png' : 'jpg';
    final name = await store.addAsset(notebookId, bytes, ext);
    return pageFor(name, size.width, size.height);
  }

  /// Scans paper with the camera: Google's on-device scanner finds the edges,
  /// straightens and cleans up each page. Returns one note page per scan.
  Future<List<NotePage>> scanDocument(String notebookId) async {
    final scanner = DocumentScanner(
      options: DocumentScannerOptions(
          documentFormats: const {DocumentFormat.jpeg}, pageLimit: 30, mode: ScannerMode.full, isGalleryImport: true),
    );
    try {
      final result = await scanner.scanDocument();
      final pages = <NotePage>[];
      for (final path in result.images ?? const <String>[]) {
        final bytes = await File(path.replaceFirst('file://', '')).readAsBytes();
        final size = await imageSize(bytes);
        final name = await store.addAsset(notebookId, bytes, 'jpg');
        pages.add(pageFor(name, size.width, size.height));
      }
      return pages;
    } finally {
      await scanner.close();
    }
  }

  NotePage pageFor(String asset, double srcW, double srcH) {
    final h = kPageWidth * srcH / srcW;
    return NotePage(
      width: kPageWidth,
      height: h,
      paper: PaperStyle.blank,
      images: [ImageItem(file: asset, x: 0, y: 0, width: kPageWidth, height: h)],
    );
  }

  /// Reads an image's size from its header, without decoding the pixels.
  static Future<ui.Size> imageSize(Uint8List bytes) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final d = await ui.ImageDescriptor.encoded(buffer);
    final s = ui.Size(d.width.toDouble(), d.height.toDouble());
    d.dispose();
    buffer.dispose();
    return s;
  }
}
