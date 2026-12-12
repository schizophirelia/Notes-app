import 'dart:io';

import 'package:pdfx/pdfx.dart';

import '../models/models.dart';
import 'local_store.dart';

/// A page template made from a PDF page (a planner, a lab sheet...).
class PageTemplate {
  PageTemplate({required this.id, required this.name, required this.file, required this.width, required this.height});
  final String id;
  final String name;
  final String file; // in templates/
  final double width, height;

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'file': file, 'width': width, 'height': height};
  factory PageTemplate.fromJson(Map<String, dynamic> j) => PageTemplate(
        id: j['id'] as String,
        name: j['name'] as String,
        file: j['file'] as String,
        width: (j['width'] as num).toDouble(),
        height: (j['height'] as num).toDouble(),
      );
}

/// Your own page templates, kept for every notebook.
class TemplateStore {
  TemplateStore(this.store);
  final LocalStore store;

  Future<List<PageTemplate>> list() async {
    final p = await store.loadPrefs();
    return [for (final j in p['templates'] as List? ?? []) PageTemplate.fromJson(j as Map<String, dynamic>)];
  }

  Future<void> _save(List<PageTemplate> all) async {
    final p = await store.loadPrefs();
    p['templates'] = [for (final t in all) t.toJson()];
    await store.savePrefs(p);
  }

  File fileOf(PageTemplate t) => File('${store.templatesDir.path}/${t.file}');

  /// Saves page [pageNumber] of a PDF as a template.
  Future<PageTemplate> addFromPdf(String path, String name, {int pageNumber = 1}) async {
    final doc = await PdfDocument.openFile(path);
    try {
      final page = await doc.getPage(pageNumber.clamp(1, doc.pagesCount));
      try {
        const w = 1800.0;
        final img = await page.render(
            width: w,
            height: w * page.height / page.width,
            format: PdfPageImageFormat.jpeg,
            quality: 90,
            backgroundColor: '#FFFFFF');
        if (img == null) throw StateError('Could not read that PDF page.');
        return await _add(img.bytes, name, page.width, page.height);
      } finally {
        await page.close();
      }
    } finally {
      await doc.close();
    }
  }

  Future<PageTemplate> _add(List<int> jpg, String name, double w, double h) async {
    await store.templatesDir.create(recursive: true);
    final t = PageTemplate(id: newId(), name: name, file: '${newId()}.jpg', width: w, height: h);
    await fileOf(t).writeAsBytes(jpg);
    await _save([...await list(), t]);
    return t;
  }

  Future<void> remove(PageTemplate t) async {
    await _save([
      for (final x in await list())
        if (x.id != t.id) x
    ]);
    final f = fileOf(t);
    if (await f.exists()) await f.delete();
  }

  /// A new notebook page with the template as its locked background.
  Future<NotePage> newPage(String notebookId, PageTemplate t) async {
    final bytes = await fileOf(t).readAsBytes();
    final asset = await store.addAsset(notebookId, bytes, 'jpg');
    final h = kPageWidth * t.height / t.width;
    return NotePage(
      width: kPageWidth,
      height: h,
      paper: PaperStyle.blank,
      images: [ImageItem(file: asset, x: 0, y: 0, width: kPageWidth, height: h)],
    );
  }
}
