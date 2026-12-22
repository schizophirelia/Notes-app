import 'dart:convert';
import 'dart:ui';

import 'package:uuid/uuid.dart';

const _uuid = Uuid();
String newId() => _uuid.v4();

/// Default page size in logical points (roughly A4 ratio).
const double kPageWidth = 1000;
const double kPageHeight = 1414;

/// pen = ballpoint. fountain and pencil are the extra pen types; they are
/// ink like the ballpoint (searchable, recolourable), only drawn differently.
enum StrokeTool { pen, highlighter, fountain, pencil }

extension StrokeToolX on StrokeTool {
  bool get isInk => this != StrokeTool.highlighter;
}

class InkPoint {
  final double x, y, pressure;
  const InkPoint(this.x, this.y, this.pressure);

  Offset get offset => Offset(x, y);

  /// JSON has no way to write "not a number": one bad reading must never
  /// stop a whole notebook from saving.
  List<double> toJson() => [_finite(x), _finite(y), _finite(pressure)];
  static double _finite(double v) => v.isFinite ? v : 0;
  factory InkPoint.fromJson(List<dynamic> j) =>
      InkPoint((j[0] as num).toDouble(), (j[1] as num).toDouble(), (j[2] as num).toDouble());
}

class Stroke {
  final String id;
  List<InkPoint> points;
  int color; // ARGB
  double width;
  StrokeTool tool;

  /// Set when the stroke was written during an audio recording: which
  /// recording and how far into it, so tapping the ink plays that moment.
  String? audioId;
  int? audioMs;

  Stroke({
    String? id,
    required this.points,
    required this.color,
    required this.width,
    this.tool = StrokeTool.pen,
    this.audioId,
    this.audioMs,
  }) : id = id ?? newId();

  /// Remembered, since hit tests ask for it constantly; worked out again
  /// whenever the points or width change.
  Rect? _bounds;
  int _boundsKey = 0;

  Rect get bounds {
    if (points.isEmpty) return Rect.zero;
    final k = Object.hash(identityHashCode(points), points.length, points.last.x, points.last.y, width);
    if (_bounds != null && _boundsKey == k) return _bounds!;
    double l = points.first.x, t = points.first.y, r = l, b = t;
    for (final p in points) {
      if (p.x < l) l = p.x;
      if (p.x > r) r = p.x;
      if (p.y < t) t = p.y;
      if (p.y > b) b = p.y;
    }
    _boundsKey = k;
    return _bounds = Rect.fromLTRB(l, t, r, b).inflate(width / 2);
  }

  void translate(double dx, double dy) {
    points = [for (final p in points) InkPoint(p.x + dx, p.y + dy, p.pressure)];
  }

  /// What the saved form depends on. The points list is replaced (never
  /// edited) once a stroke is finished, so its identity stands for its
  /// contents; the ends are included for safety.
  int get _contentKey => Object.hash(identityHashCode(points), points.length, points.isEmpty ? 0 : points.first.x,
      points.isEmpty ? 0 : points.last.y, color, width, tool, audioId, audioMs);

  int _jsonKey = 0;
  Map<String, dynamic>? _json;

  /// The saved form. Cached, because a page can hold thousands of strokes and
  /// is copied for every undo step and save: treat the map as read-only.
  Map<String, dynamic> toJson() {
    final k = _contentKey;
    if (_json != null && _jsonKey == k) return _json!;
    _jsonKey = k;
    return _json = _toMap();
  }

  Map<String, dynamic> _toMap() => {
        'id': id,
        'points': [for (final p in points) p.toJson()],
        'color': color,
        'width': width,
        'tool': tool.name,
        if (audioId != null) 'audioId': audioId,
        if (audioMs != null) 'audioMs': audioMs,
      };

  (List<InkPoint>, int, int, double, StrokeTool, String?, int?)? _textOf;
  String? _text;

  /// [toJson] as JSON text, cached the same way, for fast saving.
  String toJsonText() {
    final of = (points, points.length, color, width, tool, audioId, audioMs);
    if (_text != null && _textOf == of) return _text!;
    _textOf = of;
    return _text = jsonEncode(_toMap());
  }

  factory Stroke.fromJson(Map<String, dynamic> j) => Stroke(
        id: j['id'] as String,
        points: [for (final p in j['points'] as List) InkPoint.fromJson(p as List)],
        color: j['color'] as int,
        width: (j['width'] as num).toDouble(),
        tool: StrokeTool.values.asNameMap()[j['tool']] ?? StrokeTool.pen,
        audioId: j['audioId'] as String?,
        audioMs: j['audioMs'] as int?,
      );

  /// Scales the stroke about [anchor] (used to resize a lasso selection).
  void scaleAbout(Offset anchor, double f) {
    points = [
      for (final p in points) InkPoint(anchor.dx + (p.x - anchor.dx) * f, anchor.dy + (p.y - anchor.dy) * f, p.pressure)
    ];
    width = (width * f).clamp(0.5, 120).toDouble();
  }
}

/// Part of a typed text box (characters [start] up to [end]) typed [ms] into
/// the recording [audioId], so tapping those words plays that moment.
class AudioSpan {
  final int start, end, ms;
  final String audioId;
  const AudioSpan(this.start, this.end, this.audioId, this.ms);

  List<Object> toJson() => [start, end, audioId, ms];
  static AudioSpan? fromJson(Object? j) => switch (j) {
        [final int start, final int end, final String id, final int ms] when end > start =>
          AudioSpan(start, end, id, ms),
        _ => null,
      };
}

/// A typed (keyboard) text box on the page.
class TextBlock {
  final String id;
  double x, y, width;
  String text;
  double fontSize;
  int color;
  bool bold;

  /// Shown in the person's own handwriting (see lib/hand/).
  bool hand;

  /// Turned by this many degrees around its centre.
  double rotation;

  /// When each part was typed, for text typed during a recording: in order,
  /// never overlapping. Text typed at other times has no span.
  List<AudioSpan> audio;

  TextBlock({
    String? id,
    required this.x,
    required this.y,
    this.width = 500,
    this.text = '',
    this.fontSize = 22,
    this.color = 0xFF111111,
    this.bold = false,
    this.hand = false,
    this.rotation = 0,
    List<AudioSpan>? audio,
  })  : id = id ?? newId(),
        audio = audio ?? [];

  /// The recorded moment of the character at [offset], if it has one.
  AudioSpan? audioAt(int offset) => audio.where((a) => a.start <= offset && offset < a.end).firstOrNull;

  /// Changes the text and keeps [audio] on the characters it belongs to. New
  /// characters get [ms] of recording [audioId] when one is running;
  /// replacing a word (a corrected typo) keeps the moment it was first typed.
  void retext(String next, {String? audioId, int? ms}) {
    final old = text;
    text = next;
    if (old == next || (audio.isEmpty && audioId == null)) return;
    final most = old.length < next.length ? old.length : next.length;
    var from = 0;
    while (from < most && old.codeUnitAt(from) == next.codeUnitAt(from)) {
      from++;
    }
    var tail = 0;
    while (tail < most - from && old.codeUnitAt(old.length - 1 - tail) == next.codeUnitAt(next.length - 1 - tail)) {
      tail++;
    }
    final oldEnd = old.length - tail, newEnd = next.length - tail, shift = next.length - old.length;
    final before = <AudioSpan>[], after = <AudioSpan>[];
    AudioSpan? replaced;
    for (final a in audio) {
      if (a.start < from) before.add(AudioSpan(a.start, a.end < from ? a.end : from, a.audioId, a.ms));
      if (a.end > oldEnd) {
        after.add(AudioSpan((a.start > oldEnd ? a.start : oldEnd) + shift, a.end + shift, a.audioId, a.ms));
      }
      if (a.start < oldEnd && a.end > from) replaced ??= a;
    }
    if (newEnd > from) {
      final id = replaced?.audioId ?? audioId, at = replaced?.ms ?? ms;
      if (id != null && at != null) {
        final last = before.lastOrNull;
        // Letters join the word they are typed onto.
        final joins = last != null &&
            last.end == from &&
            last.audioId == id &&
            (replaced != null ? last.ms == at : next.substring(from - 1, from).trim().isNotEmpty);
        if (joins) {
          before.last = AudioSpan(last.start, newEnd, id, last.ms);
        } else {
          before.add(AudioSpan(from, newEnd, id, at));
        }
      }
    }
    // Typing inside a span split it: join the halves up again.
    audio = [];
    for (final a in before.followedBy(after)) {
      final last = audio.lastOrNull;
      if (last != null && last.end == a.start && last.audioId == a.audioId && last.ms == a.ms) {
        audio.last = AudioSpan(last.start, a.end, a.audioId, a.ms);
      } else {
        audio.add(a);
      }
    }
  }

  static const bullet = '• ';
  bool get bullets => text.isNotEmpty && text.split('\n').every((l) => l.isEmpty || l.startsWith(bullet));

  /// How wide small letters are on average in the handwriting font, in ems.
  static double handCharWidth = 0.5;

  /// Rough height estimate used for layout decisions.
  double get estHeight {
    final charsPerLine = (width / (fontSize * (hand ? handCharWidth : 0.5))).clamp(1, 10000);
    var lines = 0;
    for (final l in text.split('\n')) {
      lines += (l.length / charsPerLine).ceil().clamp(1, 100000);
    }
    return lines * fontSize * 1.35 + 8;
  }

  Rect get bounds => Rect.fromLTWH(x, y, width, estHeight);

  Map<String, dynamic> toJson() => {
        'id': id,
        'x': x,
        'y': y,
        'width': width,
        'text': text,
        'fontSize': fontSize,
        'color': color,
        if (bold) 'bold': true,
        if (hand) 'hand': true,
        if (rotation != 0) 'rotation': rotation,
        if (audio.isNotEmpty) 'audio': [for (final a in audio) a.toJson()],
      };

  factory TextBlock.fromJson(Map<String, dynamic> j) => TextBlock(
        id: j['id'] as String,
        x: (j['x'] as num).toDouble(),
        y: (j['y'] as num).toDouble(),
        width: (j['width'] as num).toDouble(),
        text: j['text'] as String,
        fontSize: (j['fontSize'] as num).toDouble(),
        color: j['color'] as int? ?? 0xFF111111,
        bold: j['bold'] as bool? ?? false,
        hand: j['hand'] as bool? ?? false,
        rotation: (j['rotation'] as num?)?.toDouble() ?? 0,
        audio: [
          for (final a in j['audio'] as List? ?? const [])
            if (AudioSpan.fromJson(a) case final span?) span
        ],
      );
}

enum PaperStyle {
  blank,
  lined,
  narrow,
  grid,
  dots,
  graph,
  cornell,
  music,
  twoColumn,
  todo,
  daily,
  weekly,
  study,
  flashcards,
  storyboard,
  mindmap,
}

enum PaperGroup { paper, notes, planners, creative }

extension PaperStyleLabel on PaperStyle {
  String get label => switch (this) {
        PaperStyle.blank => 'Blank',
        PaperStyle.lined => 'Lined',
        PaperStyle.narrow => 'Narrow lined',
        PaperStyle.grid => 'Grid',
        PaperStyle.dots => 'Dot grid',
        PaperStyle.graph => 'Graph with axes',
        PaperStyle.cornell => 'Cornell notes',
        PaperStyle.music => 'Music staff',
        PaperStyle.twoColumn => 'Two columns',
        PaperStyle.todo => 'To-do list',
        PaperStyle.daily => 'Daily planner',
        PaperStyle.weekly => 'Weekly planner',
        PaperStyle.study => 'Revision sheet',
        PaperStyle.flashcards => 'Flashcards',
        PaperStyle.storyboard => 'Storyboard',
        PaperStyle.mindmap => 'Mind map',
      };

  PaperGroup get group => switch (this) {
        PaperStyle.blank ||
        PaperStyle.lined ||
        PaperStyle.narrow ||
        PaperStyle.grid ||
        PaperStyle.dots ||
        PaperStyle.graph =>
          PaperGroup.paper,
        PaperStyle.cornell || PaperStyle.twoColumn || PaperStyle.study || PaperStyle.flashcards => PaperGroup.notes,
        PaperStyle.todo || PaperStyle.daily || PaperStyle.weekly => PaperGroup.planners,
        PaperStyle.storyboard || PaperStyle.mindmap || PaperStyle.music => PaperGroup.creative,
      };
}

extension PaperGroupLabel on PaperGroup {
  String get label => switch (this) {
        PaperGroup.paper => 'Paper',
        PaperGroup.notes => 'Note layouts',
        PaperGroup.planners => 'Planners',
        PaperGroup.creative => 'Creative',
      };
}

const List<int> kPaperColors = [0xFFFFFFFF, 0xFFFBF6E9, 0xFFF1F4F8, 0xFFEFF6EC, 0xFF23262D, 0xFF1C2A3A];

/// Charcoal and navy paper: dark ink shows light on them.
bool isDarkPaper(int color) => Color(color).computeLuminance() < 0.2;

/// How an ink colour is drawn on [paper]: near-black ink turns near-white on
/// dark paper, so writing stays readable whichever paper you pick.
int inkOn(int paper, int ink) {
  if (!isDarkPaper(paper)) return ink;
  final c = Color(ink);
  if (c.computeLuminance() > 0.08) return ink;
  return (ink & 0xFF000000) | 0x00EEF0F4;
}

/// The look of a notebook: its cover and the default paper for new pages.
class NotebookDesign {
  int coverColor;
  String coverPattern; // plain, stripe, dots, linen, grid, image
  String? coverImage; // asset name when coverPattern == image (e.g. a PDF's first page)
  PaperStyle paper;
  int paperColor;
  bool landscape;

  NotebookDesign({
    this.coverColor = 0xFF3F51B5,
    this.coverPattern = 'plain',
    this.coverImage,
    this.paper = PaperStyle.lined,
    this.paperColor = 0xFFFFFFFF,
    this.landscape = false,
  });

  Map<String, dynamic> toJson() => {
        'coverColor': coverColor,
        'coverPattern': coverPattern,
        'coverImage': coverImage,
        'paper': paper.name,
        'paperColor': paperColor,
        'landscape': landscape,
      };

  factory NotebookDesign.fromJson(Map<String, dynamic>? j) {
    if (j == null) return NotebookDesign();
    return NotebookDesign(
      coverColor: j['coverColor'] as int? ?? 0xFF3F51B5,
      coverPattern: j['coverPattern'] as String? ?? 'plain',
      coverImage: j['coverImage'] as String?,
      paper: PaperStyle.values.asNameMap()[j['paper']] ?? PaperStyle.lined,
      paperColor: j['paperColor'] as int? ?? 0xFFFFFFFF,
      landscape: j['landscape'] as bool? ?? false,
    );
  }

  NotebookDesign copy() => NotebookDesign.fromJson(toJson());

  NotePage newPage() => NotePage(
        width: landscape ? kPageHeight : kPageWidth,
        height: landscape ? kPageWidth : kPageHeight,
        paper: paper,
        paperColor: paperColor,
      );
}

class Folder {
  final String id;
  String name;
  String? parentId;
  int color;

  Folder({String? id, required this.name, this.parentId, this.color = 0xFF90A4AE}) : id = id ?? newId();

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'parentId': parentId, 'color': color};
  factory Folder.fromJson(Map<String, dynamic> j) => Folder(
        id: j['id'] as String,
        name: j['name'] as String,
        parentId: j['parentId'] as String?,
        color: j['color'] as int? ?? 0xFF90A4AE,
      );
}

/// Light summary of a notebook for the library (no ink loaded).
class NotebookMeta {
  final String id;
  String title;
  String? folderId;
  NotebookDesign design;
  DateTime updatedAt;
  int pageCount;
  bool favorite;

  /// Typed text, page titles and recognised handwriting, for library search.
  /// Pages are separated by a NUL character.
  String searchText;

  /// Labels across folders, like "Exam" or "Homework".
  List<String> tags;

  /// Set while the notebook is in the trash.
  DateTime? deletedAt;

  /// SHA-256 of the PIN when the notebook is locked.
  String? lockHash;

  /// Exam day shown as a countdown on the cover.
  DateTime? examDate;

  /// Minutes studied per day ('2026-12-12' -> 35), for streaks and stats.
  Map<String, int> studyLog;

  /// How many answer keys the notebook has, for the badge on its card.
  int answerKeys;

  bool get locked => lockHash != null;

  /// False for a summary read from a file of an older [version].
  bool current;

  /// Summaries written before [studyLog] and [answerKeys] were added get
  /// rebuilt once.
  static const version = 3;

  NotebookMeta({
    required this.id,
    required this.title,
    this.folderId,
    required this.design,
    required this.updatedAt,
    this.pageCount = 1,
    this.favorite = false,
    this.searchText = '',
    List<String>? tags,
    this.deletedAt,
    this.lockHash,
    this.examDate,
    Map<String, int>? studyLog,
    this.answerKeys = 0,
    this.current = true,
  })  : tags = tags ?? [],
        studyLog = studyLog ?? {};

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'folderId': folderId,
        ..._extrasJson(tags, deletedAt, lockHash, examDate),
        'design': design.toJson(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        'pageCount': pageCount,
        'favorite': favorite,
        'searchText': searchText,
        if (studyLog.isNotEmpty) 'studyLog': studyLog,
        if (answerKeys > 0) 'answerKeys': answerKeys,
        'v': version,
      };

  factory NotebookMeta.fromJson(Map<String, dynamic> j) => NotebookMeta(
        id: j['id'] as String,
        title: j['title'] as String,
        folderId: j['folderId'] as String?,
        design: NotebookDesign.fromJson(j['design'] as Map<String, dynamic>?),
        updatedAt: DateTime.parse(j['updatedAt'] as String),
        pageCount: j['pageCount'] as int? ?? 1,
        favorite: j['favorite'] as bool? ?? false,
        searchText: j['searchText'] as String? ?? '',
        tags: _tagsFrom(j),
        deletedAt: _dateFrom(j['deletedAt']),
        lockHash: j['lockHash'] as String?,
        examDate: _dateFrom(j['examDate']),
        studyLog: {for (final e in (j['studyLog'] as Map<String, dynamic>? ?? {}).entries) e.key: e.value as int},
        answerKeys: j['answerKeys'] as int? ?? 0,
        current: j['v'] == version,
      );
}

Map<String, dynamic> _extrasJson(List<String> tags, DateTime? deletedAt, String? lockHash, DateTime? examDate) => {
      if (tags.isNotEmpty) 'tags': tags,
      if (deletedAt != null) 'deletedAt': deletedAt.toUtc().toIso8601String(),
      if (lockHash != null) 'lockHash': lockHash,
      if (examDate != null) 'examDate': examDate.toIso8601String().substring(0, 10),
    };
List<String> _tagsFrom(Map<String, dynamic> j) => [for (final t in j['tags'] as List? ?? const []) t as String];
DateTime? _dateFrom(Object? v) => v is String ? DateTime.tryParse(v)?.toLocal() : null;

/// An imported image (PDF page render or worksheet photo) placed on the page.
class ImageItem {
  final String id;
  String file; // file name inside the notebook's assets folder
  double x, y, width, height;

  /// Visible slice of the source image, as fractions of its height. Splitting
  /// a worksheet to make room for an answer creates two items over one file.
  double cropTop, cropBottom;

  /// Locked images are page backgrounds (PDF pages, worksheet photos,
  /// templates): the lasso and eraser leave them alone.
  bool locked;

  ImageItem({
    String? id,
    required this.file,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.cropTop = 0,
    this.cropBottom = 1,
    this.locked = true,
  }) : id = id ?? newId();

  Rect get bounds => Rect.fromLTWH(x, y, width, height);

  Map<String, dynamic> toJson() => {
        'id': id,
        'file': file,
        'x': x,
        'y': y,
        'width': width,
        'height': height,
        'cropTop': cropTop,
        'cropBottom': cropBottom,
        'locked': locked,
      };

  factory ImageItem.fromJson(Map<String, dynamic> j) => ImageItem(
        id: j['id'] as String,
        file: j['file'] as String,
        x: (j['x'] as num).toDouble(),
        y: (j['y'] as num).toDouble(),
        width: (j['width'] as num).toDouble(),
        height: (j['height'] as num).toDouble(),
        cropTop: (j['cropTop'] as num? ?? 0).toDouble(),
        cropBottom: (j['cropBottom'] as num? ?? 1).toDouble(),
        locked: j['locked'] as bool? ?? true,
      );
}

class NotePage {
  final String id;
  double width, height;
  PaperStyle paper;
  int paperColor;
  List<ImageItem> images;
  List<Stroke> strokes;
  List<TextBlock> texts;
  List<Tape> tapes;
  List<PageLink> links;
  List<Sticker> stickers;

  /// Bookmarked pages are listed in the sidebar's Bookmarks tab.
  bool bookmarked;

  /// Ticked boxes on layouts with checkboxes (to-do list), by box number.
  Set<int> checked;

  /// Optional heading; titled pages make up the notebook outline.
  String? title;

  /// Handwriting recognised on this page, one entry per line of ink, used
  /// for search. [inkKey] says which strokes it was made from.
  List<InkLine> inkLines;
  String? inkKey;

  /// Answer-key picture from before keys became [AnswerKey]s. Only read,
  /// so old notebooks move their key over; never written any more.
  String? answers;

  NotePage({
    String? id,
    this.width = kPageWidth,
    this.height = kPageHeight,
    this.paper = PaperStyle.lined,
    this.paperColor = 0xFFFFFFFF,
    List<ImageItem>? images,
    List<Stroke>? strokes,
    List<TextBlock>? texts,
    List<Tape>? tapes,
    List<PageLink>? links,
    List<Sticker>? stickers,
    this.bookmarked = false,
    this.title,
    List<InkLine>? inkLines,
    this.inkKey,
    Set<int>? checked,
    this.answers,
  })  : id = id ?? newId(),
        checked = checked ?? {},
        images = images ?? [],
        strokes = strokes ?? [],
        texts = texts ?? [],
        tapes = tapes ?? [],
        links = links ?? [],
        stickers = stickers ?? [],
        inkLines = inkLines ?? [];

  /// Key of the current ink, to tell whether [inkLines] is up to date.
  String get currentInkKey => '${strokes.length}:${strokes.isEmpty ? '' : strokes.last.id}';

  /// All words on the page: typed text, recognised handwriting and title.
  String get searchText => [
        if (title != null) title!,
        for (final t in texts) t.text,
        for (final l in inkLines) l.text,
      ].join('\n');

  /// [toJson] as JSON text, built from each stroke's cached text: saving a
  /// page full of ink only encodes the strokes that changed.
  String toJsonText() {
    final b = StringBuffer();
    writeJson(b);
    return b.toString();
  }

  /// Writes [toJsonText] piece by piece, so a big page is never copied whole.
  void writeJson(StringSink out) {
    final tag = '"@@strokes-${identityHashCode(this)}-${newId()}@@"';
    final text = jsonEncode(toJson(withStrokes: false)..['strokes'] = tag.substring(1, tag.length - 1));
    final at = text.indexOf(tag);
    out.write(text.substring(0, at));
    out.write('[');
    for (var i = 0; i < strokes.length; i++) {
      if (i > 0) out.write(',');
      out.write(strokes[i].toJsonText());
    }
    out.write(']');
    out.write(text.substring(at + tag.length));
  }

  Map<String, dynamic> toJson({bool withStrokes = true}) => {
        'id': id,
        'width': width,
        'height': height,
        'paper': paper.name,
        'paperColor': paperColor,
        'images': [for (final i in images) i.toJson()],
        if (withStrokes) 'strokes': [for (final s in strokes) s.toJson()],
        'texts': [for (final t in texts) t.toJson()],
        'tapes': [for (final t in tapes) t.toJson()],
        'links': [for (final l in links) l.toJson()],
        'stickers': [for (final s in stickers) s.toJson()],
        'bookmarked': bookmarked,
        if (checked.isNotEmpty) 'checked': checked.toList()..sort(),
        if (title != null) 'title': title,
        'inkLines': [for (final l in inkLines) l.toJson()],
        if (inkKey != null) 'inkKey': inkKey,
      };

  factory NotePage.fromJson(Map<String, dynamic> j) => NotePage(
        id: j['id'] as String,
        width: (j['width'] as num).toDouble(),
        height: (j['height'] as num).toDouble(),
        paper: PaperStyle.values.asNameMap()[j['paper']] ?? PaperStyle.lined,
        paperColor: j['paperColor'] as int? ?? 0xFFFFFFFF,
        images: [for (final i in j['images'] as List? ?? []) ImageItem.fromJson(i as Map<String, dynamic>)],
        strokes: [for (final s in j['strokes'] as List? ?? []) Stroke.fromJson(s as Map<String, dynamic>)],
        texts: [for (final t in j['texts'] as List? ?? []) TextBlock.fromJson(t as Map<String, dynamic>)],
        tapes: [for (final t in j['tapes'] as List? ?? []) Tape.fromJson(t as Map<String, dynamic>)],
        links: [for (final l in j['links'] as List? ?? []) PageLink.fromJson(l as Map<String, dynamic>)],
        stickers: [for (final s in j['stickers'] as List? ?? []) Sticker.fromJson(s as Map<String, dynamic>)],
        bookmarked: j['bookmarked'] as bool? ?? false,
        checked: {for (final i in j['checked'] as List? ?? const []) i as int},
        title: j['title'] as String?,
        inkLines: [for (final l in j['inkLines'] as List? ?? []) InkLine.fromJson(l as Map<String, dynamic>)],
        inkKey: j['inkKey'] as String?,
        answers: j['answers'] as String?,
      );

  /// A copy with fresh ids (for "Duplicate page").
  NotePage duplicate() {
    final j = toJson();
    j['id'] = newId();
    for (final k in ['images', 'strokes', 'texts', 'tapes', 'links', 'stickers']) {
      // Copies: saved forms can be shared (strokes cache theirs).
      j[k] = [
        for (final item in j[k] as List) <String, dynamic>{...item as Map<String, dynamic>, 'id': newId()}
      ];
    }
    return NotePage.fromJson(j);
  }
}

class Notebook {
  final String id;
  String title;
  String? folderId;
  bool favorite;
  NotebookDesign design;
  List<NotePage> pages;
  DateTime updatedAt;
  List<Recording> recordings;

  /// Spaced-repetition progress per flashcard, by card key.
  Map<String, CardState> cards;

  List<String> tags;
  DateTime? deletedAt;
  String? lockHash;
  DateTime? examDate;

  /// Minutes studied with the timer, by day (yyyy-mm-dd).
  Map<String, int> studyLog;

  /// A whiteboard is one big page that grows as you write near its edges.
  bool whiteboard;

  /// Answer keys attached to this worksheet. One is shown at a time.
  List<AnswerKey> answerKeys;

  /// The key the answers button shows; the first one when unset.
  String? activeKey;

  /// How many saves of each device this copy contains, for merging what the
  /// tablet and the website changed (see lib/sync/merge.dart).
  Map<String, int> sync;

  AnswerKey? get currentKey => answerKeys.where((k) => k.id == activeKey).firstOrNull ?? answerKeys.firstOrNull;

  Notebook({
    String? id,
    required this.title,
    this.folderId,
    this.favorite = false,
    NotebookDesign? design,
    List<NotePage>? pages,
    DateTime? updatedAt,
    List<Recording>? recordings,
    Map<String, CardState>? cards,
    List<String>? tags,
    this.deletedAt,
    this.lockHash,
    this.examDate,
    Map<String, int>? studyLog,
    this.whiteboard = false,
    List<AnswerKey>? answerKeys,
    this.activeKey,
    Map<String, int>? sync,
  })  : id = id ?? newId(),
        sync = sync ?? {},
        answerKeys = answerKeys ?? [],
        tags = tags ?? [],
        studyLog = studyLog ?? {},
        design = design ?? NotebookDesign(),
        pages = pages ?? [],
        updatedAt = updatedAt ?? DateTime.now(),
        recordings = recordings ?? [],
        cards = cards ?? {} {
    if (this.pages.isEmpty) this.pages.add(this.design.newPage());
  }

  NotebookMeta get meta => NotebookMeta(
        id: id,
        title: title,
        folderId: folderId,
        design: design,
        updatedAt: updatedAt,
        pageCount: pages.length,
        favorite: favorite,
        searchText: [for (final p in pages) p.searchText].join('\n\u0000'),
        tags: [...tags],
        deletedAt: deletedAt,
        lockHash: lockHash,
        examDate: examDate,
        studyLog: Map.of(studyLog),
        answerKeys: answerKeys.length,
      );

  /// [toJson] as JSON text, quickly (see [NotePage.toJsonText]).
  String toJsonText() {
    final b = StringBuffer();
    writeJson(b);
    return b.toString();
  }

  /// Writes [toJsonText] piece by piece (see [NotePage.writeJson]).
  void writeJson(StringSink out) {
    final tag = '"@@pages-${identityHashCode(this)}-${newId()}@@"';
    final text = jsonEncode(toJson(withPages: false)..['pages'] = tag.substring(1, tag.length - 1));
    final at = text.indexOf(tag);
    out.write(text.substring(0, at));
    out.write('[');
    for (var i = 0; i < pages.length; i++) {
      if (i > 0) out.write(',');
      pages[i].writeJson(out);
    }
    out.write(']');
    out.write(text.substring(at + tag.length));
  }

  Map<String, dynamic> toJson({bool withPages = true}) => {
        'id': id,
        'title': title,
        'folderId': folderId,
        'favorite': favorite,
        'design': design.toJson(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        if (withPages) 'pages': [for (final p in pages) p.toJson()],
        'recordings': [for (final r in recordings) r.toJson()],
        'cards': {for (final e in cards.entries) e.key: e.value.toJson()},
        ..._extrasJson(tags, deletedAt, lockHash, examDate),
        if (studyLog.isNotEmpty) 'studyLog': studyLog,
        if (whiteboard) 'whiteboard': true,
        if (answerKeys.isNotEmpty) 'answerKeys': [for (final k in answerKeys) k.toJson()],
        if (activeKey != null) 'activeKey': activeKey,
        if (sync.isNotEmpty) 'sync': sync,
      };

  factory Notebook.fromJson(Map<String, dynamic> j) {
    final nb = Notebook._fromJson(j);
    // Notebooks from before answer keys were modular kept one picture per
    // page: gather those into a key of their own.
    final old = {
      for (final p in nb.pages)
        if (p.answers != null) p.id: p.answers!
    };
    if (old.isNotEmpty && nb.answerKeys.isEmpty) {
      nb.answerKeys.add(AnswerKey(name: 'Answer key', pages: old, addedAt: nb.updatedAt, updatedAt: nb.updatedAt));
    }
    for (final p in nb.pages) {
      p.answers = null;
    }
    return nb;
  }

  factory Notebook._fromJson(Map<String, dynamic> j) => Notebook(
        id: j['id'] as String,
        title: j['title'] as String,
        folderId: j['folderId'] as String?,
        favorite: j['favorite'] as bool? ?? false,
        design: NotebookDesign.fromJson(j['design'] as Map<String, dynamic>?),
        updatedAt: DateTime.parse(j['updatedAt'] as String),
        pages: [for (final p in j['pages'] as List) NotePage.fromJson(p as Map<String, dynamic>)],
        recordings: [for (final r in j['recordings'] as List? ?? []) Recording.fromJson(r as Map<String, dynamic>)],
        cards: {
          for (final e in (j['cards'] as Map<String, dynamic>? ?? {}).entries)
            e.key: CardState.fromJson(e.value as Map<String, dynamic>)
        },
        tags: _tagsFrom(j),
        deletedAt: _dateFrom(j['deletedAt']),
        lockHash: j['lockHash'] as String?,
        examDate: _dateFrom(j['examDate']),
        studyLog: {for (final e in (j['studyLog'] as Map<String, dynamic>? ?? {}).entries) e.key: e.value as int},
        whiteboard: j['whiteboard'] as bool? ?? false,
        answerKeys: [
          for (final k in j['answerKeys'] as List? ?? const []) AnswerKey.fromJson(k as Map<String, dynamic>)
        ],
        activeKey: j['activeKey'] as String?,
        sync: {for (final e in (j['sync'] as Map<String, dynamic>? ?? {}).entries) e.key: (e.value as num).toInt()},
      );
}

/// An answer key laid over a worksheet: a see-through picture per page, so
/// only the answers show on top of the questions. Keys can be attached,
/// swapped for a newer version, renamed or removed at any time.
class AnswerKey {
  final String id;
  String name;

  /// Picture (asset file name) for each page, by page id.
  Map<String, String> pages;

  /// The Drive file it came from, so a newer version can replace it.
  String? driveId;

  /// The Drive file's modified time when it was brought in.
  DateTime? sourceModified;

  DateTime addedAt;
  DateTime updatedAt;

  /// [kAnswers] (the answers) or [kPrinciples] (a principle explainer: the
  /// ideas behind the worksheet, without giving the answers away).
  String kind;

  static const kAnswers = 'answers';
  static const kPrinciples = 'principles';
  bool get isPrinciples => kind == kPrinciples;

  AnswerKey({
    String? id,
    required this.name,
    Map<String, String>? pages,
    this.kind = kAnswers,
    this.driveId,
    this.sourceModified,
    DateTime? addedAt,
    DateTime? updatedAt,
  })  : id = id ?? newId(),
        pages = pages ?? {},
        addedAt = addedAt ?? DateTime.now(),
        updatedAt = updatedAt ?? addedAt ?? DateTime.now();

  bool get fromDrive => driveId != null;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'pages': pages,
        if (kind != kAnswers) 'kind': kind,
        if (driveId != null) 'driveId': driveId,
        if (sourceModified != null) 'sourceModified': sourceModified!.toUtc().toIso8601String(),
        'addedAt': addedAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
      };

  factory AnswerKey.fromJson(Map<String, dynamic> j) => AnswerKey(
        id: j['id'] as String,
        name: j['name'] as String? ?? 'Answer key',
        pages: {for (final e in (j['pages'] as Map<String, dynamic>? ?? {}).entries) e.key: e.value as String},
        kind: j['kind'] as String? ?? kAnswers,
        driveId: j['driveId'] as String?,
        sourceModified: _dateFrom(j['sourceModified']),
        addedAt: _dateFrom(j['addedAt']),
        updatedAt: _dateFrom(j['updatedAt']),
      );
}

List<double> _rectJson(Rect r) => [r.left, r.top, r.width, r.height];
Rect _rectFrom(dynamic j) {
  final v = [for (final e in j as List) (e as num).toDouble()];
  return Rect.fromLTWH(v[0], v[1], v[2], v[3]);
}

/// Revision tape: a strip that hides what is under it until tapped.
class Tape {
  final String id;
  Rect rect;
  int color;

  /// Null for revision tape (covers an answer, becomes a flashcard). Set for
  /// decorative washi tape: 'stripes', 'dots', 'grid', 'hearts' or 'plain'.
  String? pattern;

  bool get decorative => pattern != null;

  Tape({String? id, required this.rect, this.color = 0xFFFFC94D, this.pattern}) : id = id ?? newId();

  Map<String, dynamic> toJson() =>
      {'id': id, 'rect': _rectJson(rect), 'color': color, if (pattern != null) 'pattern': pattern};
  factory Tape.fromJson(Map<String, dynamic> j) => Tape(
      id: j['id'] as String,
      rect: _rectFrom(j['rect']),
      color: j['color'] as int? ?? 0xFFFFC94D,
      pattern: j['pattern'] as String?);
}

/// A tappable link from an area of a page to another page, here or in
/// another notebook.
class PageLink {
  final String id;
  Rect rect;
  String? notebookId; // null: this notebook
  String pageId;
  String label;

  PageLink({String? id, required this.rect, this.notebookId, required this.pageId, required this.label})
      : id = id ?? newId();

  Map<String, dynamic> toJson() =>
      {'id': id, 'rect': _rectJson(rect), 'notebookId': notebookId, 'pageId': pageId, 'label': label};
  factory PageLink.fromJson(Map<String, dynamic> j) => PageLink(
        id: j['id'] as String,
        rect: _rectFrom(j['rect']),
        notebookId: j['notebookId'] as String?,
        pageId: j['pageId'] as String,
        label: j['label'] as String? ?? 'Link',
      );
}

/// A sticker: an emoji or a coloured label placed on the page.
class Sticker {
  final String id;
  String kind; // emoji | label
  String value;
  double x, y, size;
  int color;

  Sticker(
      {String? id,
      this.kind = 'emoji',
      required this.value,
      required this.x,
      required this.y,
      this.size = 90,
      this.color = 0xFFE53950})
      : id = id ?? newId();

  Rect get bounds => kind == 'label'
      ? Rect.fromLTWH(x, y, size * (0.62 * value.length + 1.1), size * 1.25)
      : Rect.fromLTWH(x, y, size, size);

  Map<String, dynamic> toJson() =>
      {'id': id, 'kind': kind, 'value': value, 'x': x, 'y': y, 'size': size, 'color': color};
  factory Sticker.fromJson(Map<String, dynamic> j) => Sticker(
        id: j['id'] as String,
        kind: j['kind'] as String? ?? 'emoji',
        value: j['value'] as String,
        x: (j['x'] as num).toDouble(),
        y: (j['y'] as num).toDouble(),
        size: (j['size'] as num? ?? 90).toDouble(),
        color: j['color'] as int? ?? 0xFFE53950,
      );
}

/// One recognised line of handwriting and where it is on the page.
class InkLine {
  final String text;
  final Rect rect;
  const InkLine(this.text, this.rect);

  Map<String, dynamic> toJson() => {'text': text, 'rect': _rectJson(rect)};
  factory InkLine.fromJson(Map<String, dynamic> j) => InkLine(j['text'] as String, _rectFrom(j['rect']));
}

/// An audio recording made while taking notes.
class Recording {
  final String id;
  String file; // in the notebook's assets
  DateTime createdAt;
  int durationMs;
  String name;

  /// Text of the recording, made on the tablet (no internet needed once the
  /// speech model is downloaded), one entry per spoken stretch.
  List<TranscriptLine> transcript;
  DateTime? transcribedAt;

  bool get hasTranscript => transcript.isNotEmpty;

  Recording({
    String? id,
    required this.file,
    DateTime? createdAt,
    this.durationMs = 0,
    this.name = 'Recording',
    List<TranscriptLine>? transcript,
    this.transcribedAt,
  })  : id = id ?? newId(),
        transcript = transcript ?? [],
        createdAt = createdAt ?? DateTime.now();

  Map<String, dynamic> toJson() => {
        'id': id,
        'file': file,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'durationMs': durationMs,
        'name': name,
        if (transcript.isNotEmpty) 'transcript': [for (final l in transcript) l.toJson()],
        if (transcribedAt != null) 'transcribedAt': transcribedAt!.toUtc().toIso8601String(),
      };
  factory Recording.fromJson(Map<String, dynamic> j) => Recording(
        id: j['id'] as String,
        file: j['file'] as String,
        createdAt: DateTime.tryParse(j['createdAt'] as String? ?? ''),
        durationMs: j['durationMs'] as int? ?? 0,
        name: j['name'] as String? ?? 'Recording',
        transcript: [for (final l in j['transcript'] as List? ?? const []) TranscriptLine.fromJson(l as List)],
        transcribedAt: _dateFrom(j['transcribedAt']),
      );
}

/// One stretch of speech in a transcript: when it starts and what was said.
class TranscriptLine {
  const TranscriptLine(this.ms, this.text);
  final int ms;
  final String text;

  List<Object> toJson() => [ms, text];
  factory TranscriptLine.fromJson(List<dynamic> j) => TranscriptLine((j[0] as num).toInt(), j[1] as String);
}

/// Spaced-repetition state of one flashcard (a simple SM-2 schedule).
class CardState {
  double ease;
  int intervalDays;
  int reps;
  DateTime due;

  CardState({this.ease = 2.5, this.intervalDays = 0, this.reps = 0, DateTime? due}) : due = due ?? DateTime.now();

  Map<String, dynamic> toJson() =>
      {'ease': ease, 'interval': intervalDays, 'reps': reps, 'due': due.toUtc().toIso8601String()};
  factory CardState.fromJson(Map<String, dynamic> j) => CardState(
        ease: (j['ease'] as num? ?? 2.5).toDouble(),
        intervalDays: j['interval'] as int? ?? 0,
        reps: j['reps'] as int? ?? 0,
        due: DateTime.tryParse(j['due'] as String? ?? ''),
      );
}
