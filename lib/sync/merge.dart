/// Merges two edited copies of the same saved document (a notebook, or the
/// library list) that started from a common copy, so editing on the tablet
/// and on the website never loses either side's work.
///
/// Everything works on the saved JSON, not on the app's own classes, so
/// fields a newer version of the app added are carried along untouched.
///
/// The rules:
///   * something only one side changed: that change wins;
///   * something added on either side: kept;
///   * something deleted on one side and edited on the other: kept;
///   * the same text box typed in on both sides: both texts are kept;
///   * the same setting changed on both sides: the newer copy wins.
library;

typedef Json = Map<String, dynamic>;

/// Where the version counters live in a saved document. Each device that
/// saves to Drive counts its own saves: {'tablet': 12, 'web-1': 3}. Comparing
/// the counters tells whether one copy already contains another.
const kSyncField = 'sync';

Map<String, int> versionOf(Json? doc) => {
      for (final e in ((doc?[kSyncField] as Map?) ?? const {}).entries) '${e.key}': (e.value as num).toInt(),
    };

/// Whether a copy at version [b] already has everything from version [a].
bool includes(Map<String, int> b, Map<String, int> a) => a.entries.every((e) => (b[e.key] ?? 0) >= e.value);

Map<String, int> joinVersions(Map<String, int> a, Map<String, int> b) => {
      ...a,
      for (final e in b.entries) e.key: e.value > (a[e.key] ?? 0) ? e.value : a[e.key]!,
    };

/// The most device counters kept. Website counters start with the day they
/// were made, so the oldest go first; a dropped one only means a later merge
/// is more careful.
const _maxCounters = 60;

/// [v] with [device]'s next save counted.
Map<String, int> nextVersion(Map<String, int> v, String device) {
  final out = {...v, device: (v[device] ?? 0) + 1};
  final web = out.keys.where((k) => k.startsWith('web-') && k != device).toList()..sort();
  while (out.length > _maxCounters && web.isNotEmpty) {
    out.remove(web.removeAt(0));
  }
  return out;
}

/// Same saved content? Numbers compare by value, so 22 equals 22.0.
bool same(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final k in a.keys) {
      if (!b.containsKey(k) || !same(a[k], b[k])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!same(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// Fields that say when or how often something was looked at, not what is in
/// it. They never count as an edit.
const _notContent = {kSyncField, 'updatedAt', 'studyLog', 'inkLines', 'inkKey', 'activeKey'};

/// Same notes, whatever their save times and counters say?
bool sameContent(Json a, Json b) => same(_content(a), _content(b));

Object? _content(Object? v) {
  if (v is! Map) return v;
  return {
    for (final e in v.entries)
      if (!_notContent.contains(e.key))
        e.key: e.key == 'pages' && e.value is List ? _contents(e.value as List) : e.value
  };
}

List<Object?> _contents(List<Object?> l) => [for (final p in l) _content(p)];

/// Same document apart from the counters and save time.
bool sameDocument(Json a, Json b) => same(_plain(a), _plain(b));
Json _plain(Json a) => {...a}
  ..remove(kSyncField)
  ..remove('updatedAt');

/// Merges [remote] into [local]. [base] is the last copy both had in common,
/// or null when that isn't known: then nothing counts as deleted, and the two
/// are simply combined.
Json mergeDocuments(Json? base, Json local, Json remote) {
  final lv = versionOf(local), rv = versionOf(remote);
  final version = joinVersions(lv, rv);
  // A base only helps when both copies really grew from it.
  final bv = versionOf(base);
  final b = base != null && bv.isNotEmpty && includes(lv, bv) && includes(rv, bv) ? base : null;
  final out = b != null && same(lv, bv) && sameDocument(b, local)
      ? {...remote} // nothing changed here: take the other copy as it is
      : _Merger(preferRemote: _time(remote).isAfter(_time(local))).document(b, local, remote);
  out[kSyncField] = version;
  return out;
}

DateTime _time(Json j) => DateTime.tryParse('${j['updatedAt'] ?? ''}') ?? DateTime.utc(0);

/// Puts the edits made between [from] and [to] on top of [onto], which grew
/// from [from] as well. Where both changed the same thing, [to] wins.
Json applyEdits(Json from, Json to, Json onto) => const _Merger(preferRemote: false).document(from, to, onto);

/// [applyEdits] for one page, and for a list of pages.
Json applyPageEdits(Json from, Json to, Json onto) => const _Merger(preferRemote: false).page(from, to, onto);
List<dynamic> applyPagesEdits(List<dynamic> from, List<dynamic> to, List<dynamic> onto) =>
    const _Merger(preferRemote: false).items('pages', from, to, onto);

/// Every picture and recording file a saved notebook uses.
Set<String> assetsIn(Json notebook) {
  final out = <String>{};
  void add(Object? v) {
    if (v is String && v.isNotEmpty) out.add(v);
  }

  add((notebook['design'] as Map?)?['coverImage']);
  for (final r in (notebook['recordings'] as List?) ?? const []) {
    add((r as Map)['file']);
  }
  for (final k in (notebook['answerKeys'] as List?) ?? const []) {
    (((k as Map)['pages'] as Map?) ?? const {}).values.forEach(add);
  }
  for (final p in (notebook['pages'] as List?) ?? const []) {
    add((p as Map)['answers']);
    for (final i in (p['images'] as List?) ?? const []) {
      add((i as Map)['file']);
    }
  }
  return out;
}

/// Marks a field that isn't there, which is not the same as null.
const _gone = Object();

class _Merger {
  const _Merger({required this.preferRemote});

  /// Which side wins when both changed the same setting.
  final bool preferRemote;

  Json document(Json? b, Json l, Json r) {
    final out = map('', b, l, r);
    out['updatedAt'] = _time(r).isAfter(_time(l)) ? r['updatedAt'] : l['updatedAt'];
    if (out['updatedAt'] == null) out.remove('updatedAt');
    // Put in the trash on one side but worked on at the other: the work wins.
    if (out['deletedAt'] != null && (l['deletedAt'] == null) != (r['deletedAt'] == null)) {
      final other = l['deletedAt'] == null ? l : r;
      if (b == null || !sameContent({...other, 'deletedAt': null}, {...b, 'deletedAt': null})) out.remove('deletedAt');
    }
    // Each side deleted the pages the other kept: a notebook needs a page.
    if ((out['pages'] as List?)?.isEmpty ?? false) out['pages'] = l['pages'];
    return out;
  }

  Json page(Json? b, Json l, Json r) {
    final out = map('pages', b, l, r);
    // Recognised handwriting belongs to one exact set of strokes.
    if (!same(l['strokes'], r['strokes'])) {
      final from = same(out['strokes'], r['strokes']) ? r : l;
      final fits = same(out['strokes'], from['strokes']);
      for (final k in const ['inkLines', 'inkKey']) {
        from.containsKey(k) && (fits || k != 'inkKey') ? out[k] = from[k] : out.remove(k);
      }
    }
    // Both sides made room on the page (or the whiteboard grew twice).
    for (final k in const ['width', 'height']) {
      if (!same(l[k], r[k]) && b != null && !same(l[k], b[k]) && !same(r[k], b[k])) {
        out[k] = (l[k] as num) > (r[k] as num) ? l[k] : r[k];
      }
    }
    return out;
  }

  Json map(String kind, Map? b, Map l, Map r) {
    final out = <String, dynamic>{};
    for (final k in {...l.keys, ...r.keys}) {
      final v = value('$k', b == null || !b.containsKey(k) ? _gone : b[k], l.containsKey(k) ? l[k] : _gone,
          r.containsKey(k) ? r[k] : _gone);
      if (!identical(v, _gone)) out['$k'] = v;
    }
    return out;
  }

  Object? value(String key, Object? b, Object? l, Object? r) {
    if (same(l, r)) return l;
    if (same(b, l)) return r;
    if (same(b, r)) return l;
    // Changed on both sides.
    if (identical(l, _gone) || l == null) return r;
    if (identical(r, _gone) || r == null) return l;
    if (key == 'studyLog') return _minutes(b is Map ? b : null, l as Map, r as Map);
    if (l is Map && r is Map) return map(key, b is Map ? b : null, l, r);
    if (l is List && r is List) {
      if (_hasIds(l) && _hasIds(r)) return items(key, b is List && _hasIds(b) ? b : null, l, r);
      if (key == 'tags' || key == 'checked') return _set(b is List ? b : null, l, r);
      if (l.isEmpty) return r;
      if (r.isEmpty) return l;
    }
    return preferRemote ? r : l;
  }

  static bool _hasIds(List l) => l.every((e) => e is Map && e['id'] is String);

  /// Study minutes add up: 10 here and 5 there is 15 more.
  static Json _minutes(Map? b, Map l, Map r) => {
        for (final k in {...l.keys, ...r.keys})
          '$k': () {
            final x = (l[k] as num? ?? 0).toInt(), y = (r[k] as num? ?? 0).toInt();
            if (b == null) return x > y ? x : y;
            final z = (b[k] as num? ?? 0).toInt();
            final sum = x + y - z;
            return sum < 0 ? 0 : sum;
          }()
      };

  static List _set(List? b, List l, List r) => [
        for (final v in l)
          if (r.contains(v) || !(b?.contains(v) ?? false)) v,
        for (final v in r)
          if (!l.contains(v) && !(b?.contains(v) ?? false)) v,
      ];

  /// Merges two lists of things with ids (pages, strokes, text boxes...).
  List<dynamic> items(String kind, List? b, List l, List r) {
    Map<String, Json> byId(List? list) => {for (final e in list ?? const []) (e as Map)['id'] as String: e as Json};
    final bs = byId(b), ls = byId(l), rs = byId(r);
    final kept = <String, Json>{};
    final extra = <String, Json>{}; // second copies, by the id they follow
    for (final id in {...ls.keys, ...rs.keys}) {
      final x = ls[id], y = rs[id], was = bs[id];
      if (x != null && y != null) {
        if (identical(x, y)) {
          kept[id] = x;
        } else if (kind == 'pages') {
          kept[id] = same(x, y) ? x : page(was, x, y);
        } else if (kind == 'texts') {
          final (one, two) = _text(was, x, y);
          kept[id] = one;
          if (two != null) extra[id] = two;
        } else {
          kept[id] = value(kind, was ?? _gone, x, y) as Json;
        }
        continue;
      }
      // Only one side has it: new there, or deleted on the other side.
      final only = (x ?? y)!;
      if (was == null || !(kind == 'pages' ? sameContent(only, was) : same(only, was))) kept[id] = only;
    }
    final out = <dynamic>[];
    for (final id in _order(bs, ls, rs)) {
      if (kept[id] case final Json e) out.add(e);
      if (extra[id] case final Json e when !ls.containsKey(e['id']) && !rs.containsKey(e['id'])) out.add(e);
    }
    return out;
  }

  /// The order of the side that rearranged things, with what only the other
  /// side has slotted in after the item it followed there.
  static List<String> _order(Map<String, Json> bs, Map<String, Json> ls, Map<String, Json> rs) {
    bool shared(String id) => bs.containsKey(id) && ls.containsKey(id) && rs.containsKey(id);
    final movedHere = bs.isNotEmpty && !same(ls.keys.where(shared).toList(), bs.keys.where(shared).toList());
    final main = movedHere || bs.isEmpty ? ls : rs, other = identical(main, ls) ? rs : ls;
    final after = <String?, List<String>>{};
    String? last;
    for (final id in other.keys) {
      if (main.containsKey(id)) {
        last = id;
      } else {
        (after[last] ??= []).add(id);
      }
    }
    return [
      ...?after[null],
      for (final id in main.keys) ...[id, ...?after[id]],
    ];
  }

  /// A text box changed on both sides. If both typed in it, one text stays in
  /// the box and the other goes in a new box just below. A text's 'audio'
  /// (which words go with which moment of a recording) counts characters, so
  /// it always travels with its own text.
  (Json, Json?) _text(Json? b, Json l, Json r) {
    Object? words(Json? t) => t == null ? _gone : [t['text'], t['audio']];
    final out = map('text', b, l, r);
    void take(Json from) {
      out['text'] = from['text'];
      from.containsKey('audio') ? out['audio'] = from['audio'] : out.remove('audio');
    }

    if (same(words(l), words(r)) || same(words(b), words(r))) {
      take(l);
      return (out, null);
    }
    if (same(words(b), words(l))) {
      take(r);
      return (out, null);
    }
    final lt = '${l['text']}', rt = '${r['text']}';
    if (lt.contains(rt) && lt != rt) {
      take(l);
      return (out, null);
    }
    if (rt.contains(lt)) {
      take(r);
      return (out, null);
    }
    take(preferRemote ? r : l);
    final other = preferRemote ? l : r;
    final size = (out['fontSize'] as num?)?.toDouble() ?? 22;
    final perLine = (((out['width'] as num?)?.toDouble() ?? 500) / (size * 0.5)).clamp(1, 10000);
    final lines = '${out['text']}'.split('\n').fold<int>(0, (n, s) => n + (s.length / perLine).ceil().clamp(1, 100000));
    return (
      out,
      {
        ...other,
        // Made from the text, so merging the same pair twice adds one box.
        'id': '${out['id']}~${_hash('${other['text']}')}',
        'x': out['x'],
        'y': (out['y'] as num) + lines * size * 1.35 + 16,
      }
    );
  }

  static String _hash(String s) {
    var h = 7;
    for (final c in s.codeUnits) {
      h = (h * 31 + c) % 0x3FFFFFFF;
    }
    return h.toRadixString(36);
  }
}
