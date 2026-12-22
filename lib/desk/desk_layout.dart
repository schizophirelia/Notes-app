import 'dart:math' as math;
import 'dart:ui';

import '../models/models.dart';

/// Size of a notebook on the desk, in desk units.
const kBookSize = Size(150, 212);

/// Room for the title under a notebook.
const kBookLabel = 44.0;

const _cell = Size(186, 286);
const _matPad = 30.0;

/// Room for the folder's name along the top of its mat.
const kMatHeader = 56.0;
const _gap = 80.0;

/// A notebook lying on the desk.
class DeskItem {
  DeskItem(this.id, this.pos, this.folderId);
  final String id;

  /// Top left corner.
  Offset pos;

  /// The folder it was laid out with. When the notebook moves to another
  /// folder in the library, it moves to that folder's mat here.
  String? folderId;

  Rect get rect => pos & kBookSize;

  /// Including the title.
  Rect get fullRect => pos & Size(kBookSize.width, kBookSize.height + kBookLabel);
}

/// The coloured mat a folder's notebooks lie on.
class DeskMat {
  DeskMat(this.folderId, this.rect);
  final String folderId;
  Rect rect;
}

/// Where everything lies on the desk. It only says where things are: moving a
/// notebook here never changes its folder, or the notebook itself.
class DeskLayout {
  DeskLayout();

  /// Bottom to top.
  final List<DeskItem> items = [];
  final List<DeskMat> mats = [];

  /// Where the desk was last looked at: the middle of the screen, and the zoom.
  Offset? cameraCentre;
  double cameraScale = 1;

  factory DeskLayout.fromJson(Map<String, dynamic>? j) {
    final d = DeskLayout();
    if (j == null) return d;
    double n(Object? v) => (v as num).toDouble();
    try {
      for (final e in j['items'] as List) {
        final [id, x, y, folder] = e as List;
        d.items.add(DeskItem(id as String, Offset(n(x), n(y)), folder as String?));
      }
      for (final e in j['mats'] as List) {
        final [id, x, y, w, h] = e as List;
        d.mats.add(DeskMat(id as String, Rect.fromLTWH(n(x), n(y), n(w), n(h))));
      }
      if (j['camera'] case [final x, final y, final s]) {
        d.cameraCentre = Offset(n(x), n(y));
        d.cameraScale = n(s);
      }
    } catch (_) {
      return DeskLayout(); // damaged: lay everything out afresh
    }
    return d;
  }

  Map<String, dynamic> toJson() {
    double r(double v) => (v * 10).roundToDouble() / 10;
    return {
      'v': 1,
      'items': [
        for (final i in items) [i.id, r(i.pos.dx), r(i.pos.dy), i.folderId]
      ],
      'mats': [
        for (final m in mats) [m.folderId, r(m.rect.left), r(m.rect.top), r(m.rect.width), r(m.rect.height)]
      ],
      if (cameraCentre case final c?) 'camera': [r(c.dx), r(c.dy), cameraScale],
    };
  }

  /// Everything on the desk, or null when it is empty.
  Rect? get bounds {
    Rect? b;
    for (final r in [for (final m in mats) m.rect, for (final i in items) i.fullRect]) {
      b = b?.expandToInclude(r) ?? r;
    }
    return b;
  }

  /// The notebooks lying on [mat], whichever folder they are in.
  List<DeskItem> on(DeskMat mat) => items.where((i) => mat.rect.contains(i.rect.center)).toList();

  /// Brings the desk up to date with the library: new notebooks get a free
  /// spot, deleted ones go, and everything else stays exactly where it is.
  /// [books] are those not in the trash. Returns whether anything changed.
  bool update(List<NotebookMeta> books, List<Folder> folders) {
    final known = {for (final f in folders) f.id};
    String? folderOf(NotebookMeta m) => known.contains(m.folderId) ? m.folderId : null;
    if (items.isEmpty) {
      mats.clear();
      _arrange(books, folders, folderOf);
      return items.isNotEmpty;
    }
    final wanted = {for (final m in books) m.id: folderOf(m)};
    final had = items.length;
    final placed = <String>{};
    // Also drops the ones whose folder changed; they are placed again below.
    items.removeWhere((i) => !wanted.containsKey(i.id) || wanted[i.id] != i.folderId || !placed.add(i.id));
    var changed = items.length != had;
    final used = wanted.values.toSet();
    final hadMats = mats.length;
    mats.removeWhere((m) => !used.contains(m.folderId));
    changed |= mats.length != hadMats;
    final fresh = books.where((m) => !placed.contains(m.id)).toList()..sort(_byTitle);
    for (final m in fresh) {
      final folder = folderOf(m);
      items.add(DeskItem(m.id, folder == null ? _looseSpot() : _spotOnMat(folder), folder));
    }
    return changed || fresh.isNotEmpty;
  }

  /// Lays everything out again in neat rows, folder by folder.
  void tidy(List<NotebookMeta> books, List<Folder> folders) {
    items.clear();
    mats.clear();
    update(books, folders);
  }

  static int _byTitle(NotebookMeta a, NotebookMeta b) => a.title.toLowerCase().compareTo(b.title.toLowerCase());

  static int _columns(int n) => math.max(math.min(n, 2), math.sqrt(n * 1.8).ceil());

  static Size _matSize(int n) {
    final cols = _columns(n), rows = (n / cols).ceil();
    return Size(cols * _cell.width - (_cell.width - kBookSize.width) + 2 * _matPad,
        kMatHeader + rows * _cell.height + _matPad / 2);
  }

  void _arrange(List<NotebookMeta> books, List<Folder> folders, String? Function(NotebookMeta) folderOf) {
    final inFolder = <String?, List<NotebookMeta>>{};
    for (final m in books) {
      (inFolder[folderOf(m)] ??= []).add(m);
    }
    // Loose notebooks first, then folder by folder with subfolders after
    // the folder they are in.
    final order = <String?>[null];
    void walk(String? parent) {
      final here = folders.where((f) => f.parentId == parent && !order.contains(f.id)).toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      for (final f in here) {
        order.add(f.id);
        walk(f.id);
      }
    }

    walk(null);
    order.addAll([
      for (final f in folders)
        if (!order.contains(f.id)) f.id
    ]);
    final blocks = [
      for (final f in order)
        if (inFolder[f] case final list?) (f, list..sort(_byTitle), _matSize(list.length))
    ];
    // Rows of blocks, about as wide as a landscape screen.
    var area = 0.0, widest = 0.0;
    for (final (_, _, s) in blocks) {
      area += (s.width + _gap) * (s.height + _gap);
      widest = math.max(widest, s.width);
    }
    final rowWidth = math.max(widest, math.sqrt(area * 1.7));
    var x = 0.0, y = 0.0, tallest = 0.0;
    for (final (folder, list, size) in blocks) {
      if (x > 0 && x + size.width > rowWidth) {
        x = 0;
        y += tallest + _gap;
        tallest = 0;
      }
      if (folder != null) mats.add(DeskMat(folder, Offset(x, y) & size));
      final cols = _columns(list.length);
      for (final (i, m) in list.indexed) {
        items.add(DeskItem(
            m.id, Offset(x + _matPad + i % cols * _cell.width, y + kMatHeader + i ~/ cols * _cell.height), folder));
      }
      x += size.width + _gap;
      tallest = math.max(tallest, size.height);
    }
  }

  bool _free(Offset pos) {
    final r = (pos & Size(kBookSize.width, kBookSize.height + kBookLabel)).deflate(4);
    return !items.any((i) => i.fullRect.overlaps(r));
  }

  /// The first gap on the folder's mat, which grows when it is full. A folder
  /// without a mat gets one below everything else.
  Offset _spotOnMat(String folder) {
    var mat = mats.where((m) => m.folderId == folder).firstOrNull;
    if (mat == null) {
      final b = bounds;
      mat = DeskMat(folder, (b == null ? Offset.zero : Offset(b.left, b.bottom + _gap)) & _matSize(2));
      mats.add(mat);
    }
    final cols = math.max(1, ((mat.rect.width - 2 * _matPad + 40) / _cell.width).floor());
    for (var i = 0;; i++) {
      final row = i ~/ cols;
      final pos = mat.rect.topLeft + Offset(_matPad + i % cols * _cell.width, kMatHeader + row * _cell.height);
      final bottom = pos.dy + _cell.height + _matPad / 2;
      if (bottom > mat.rect.bottom + 1) {
        final r = mat.rect;
        mat.rect = Rect.fromLTRB(r.left, r.top, r.right, bottom);
        _pushAway(mat);
      }
      if (_free(pos)) return pos;
    }
  }

  /// Moves mats that [grown] now covers further down, with what lies on them.
  void _pushAway(DeskMat grown) {
    for (final other in mats) {
      if (identical(other, grown) || !other.rect.overlaps(grown.rect) || other.rect.top < grown.rect.top) continue;
      moveMat(other, Offset(0, grown.rect.bottom + _gap - other.rect.top));
      _pushAway(other);
    }
  }

  /// Moves a mat together with the notebooks lying on it.
  void moveMat(DeskMat mat, Offset by) {
    for (final i in on(mat)) {
      i.pos += by;
    }
    mat.rect = mat.rect.shift(by);
  }

  /// A free spot off the mats, near the other loose notebooks.
  Offset _looseSpot() {
    final loose = items.where((i) => i.folderId == null).toList();
    final b = bounds;
    final start = loose.isNotEmpty
        ? Offset(loose.map((i) => i.pos.dx).reduce(math.min), loose.map((i) => i.pos.dy).reduce(math.min))
        : b == null
            ? Offset.zero
            : Offset(b.left, b.bottom + _gap);
    final cols = math.max(4, _columns(loose.length + 1));
    for (var i = 0;; i++) {
      final pos = start + Offset(i % cols * _cell.width, i ~/ cols * _cell.height);
      final r = pos & Size(kBookSize.width, kBookSize.height + kBookLabel);
      if (_free(pos) && !mats.any((m) => m.rect.overlaps(r))) return pos;
    }
  }
}
