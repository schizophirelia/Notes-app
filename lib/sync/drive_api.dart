import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import '../errors.dart';

/// Google Drive scope that only reaches files this app created.
const kDriveScope = 'https://www.googleapis.com/auth/drive.file';

/// Read-only Drive access, asked for only when PDFs from Claude are opened in
/// the app: Claude puts those files in Drive itself, so drive.file (which only
/// reaches files this app made) can't see them.
const kDriveReadScope = 'https://www.googleapis.com/auth/drive.readonly';

/// The Drive folder Claude puts PDFs in for the tablet.
const kInboxFolderName = 'Notes Inbox';
const kInboxFolderId = '1bUg8LEdPD3LP-13z5R-6qy5_77zTTL8M';

/// Name of the Drive folder that holds the synced notes.
const kSyncFolderName = 'Notes sync';

/// Where transcripts of recordings go, as Google Docs Claude can read.
const kTranscriptsFolderName = 'Notes transcripts';

/// Web OAuth client id from the Google Cloud project. Baked in at build time.
const kGoogleClientId = String.fromEnvironment('GOOGLE_CLIENT_ID', defaultValue: _clientIdFile);

/// Filled in once the Google Cloud project exists.
const _clientIdFile = '773363839376-pfp9grbh80nis6q6ifdkrons77u25iao.apps.googleusercontent.com';

/// Address of the website that shows the synced notes.
const kNotesWebUrl =
    String.fromEnvironment('NOTES_WEB_URL', defaultValue: 'https://schizophirelia.github.io/notes-web/');

class DriveError implements PlainError {
  DriveError(this.message, {this.status});
  @override
  final String message;
  final int? status;
  bool get unauthorized => status == 401;
  @override
  String toString() => message;
}

class DriveFile {
  DriveFile(this.id, this.name, this.props, this.modified,
      {this.size, this.description = '', this.md5, this.head, this.trashed = false});
  final String id;
  final String name;
  final Map<String, String> props;
  final DateTime? modified;
  final int? size;

  /// Free text set in Drive. Claude writes "folder: Anatomy/Practicals" here
  /// to say where a PDF belongs.
  final String description;

  /// Fingerprint of the content, and the id of the saved version it is.
  final String? md5, head;

  /// In Drive's trash (only known when looked up by id; lists leave them out).
  final bool trashed;

  String? get key => props['key'];

  factory DriveFile.fromJson(Map<String, dynamic> j) => DriveFile(
        j['id'] as String,
        (j['name'] as String?) ?? '',
        ((j['appProperties'] as Map?) ?? const {}).map((k, v) => MapEntry('$k', '$v')),
        DateTime.tryParse((j['modifiedTime'] as String?) ?? ''),
        size: int.tryParse('${j['size'] ?? ''}'),
        description: (j['description'] as String?) ?? '',
        md5: j['md5Checksum'] as String?,
        head: j['headRevisionId'] as String?,
        trashed: j['trashed'] == true,
      );
}

/// One saved version of a file in Drive.
class DriveRevision {
  DriveRevision(this.id, this.modified, {this.size, this.kept = false, this.md5});
  final String id;
  final DateTime modified;
  final int? size;

  /// Kept for good (Drive otherwise drops old versions after 30 days).
  final bool kept;
  final String? md5;
}

/// Returns a current access token. [refresh] asks for a new one after a 401.
typedef TokenProvider = Future<String> Function({bool refresh});

/// The few Drive REST v3 calls the app and the website need.
class DriveApi {
  DriveApi(this.token, {http.Client? client}) : _http = client ?? http.Client();
  final TokenProvider token;
  final http.Client _http;

  static const _api = 'https://www.googleapis.com/drive/v3';
  static const _upload = 'https://www.googleapis.com/upload/drive/v3';
  static const _fields = 'id,name,appProperties,modifiedTime,size,description,md5Checksum,headRevisionId,trashed';

  Future<http.Response> _send(String method, Uri url, {Map<String, String>? headers, Object? body}) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final t = await token(refresh: attempt > 0);
      final req = http.Request(method, url)..headers['Authorization'] = 'Bearer $t';
      if (headers != null) req.headers.addAll(headers);
      if (body is String) req.body = body;
      if (body is List<int>) req.bodyBytes = body;
      // A connection that stalls must not leave a sync waiting for ever.
      final sent = await _http.send(req).timeout(const Duration(minutes: 5));
      final res = await http.Response.fromStream(sent).timeout(const Duration(minutes: 5));
      if (res.statusCode == 401 && attempt == 0) continue;
      if (res.statusCode >= 200 && res.statusCode < 300) return res;
      throw DriveError(_explain(res), status: res.statusCode);
    }
    throw DriveError('Your Google sign-in ran out. Sign in again.', status: 401);
  }

  static String _explain(http.Response r) {
    String? msg;
    try {
      msg = ((jsonDecode(r.body) as Map)['error'] as Map?)?['message'] as String?;
    } catch (_) {}
    return switch (r.statusCode) {
      401 => 'Your Google sign-in ran out. Sign in again.',
      403 when (msg ?? '').contains('has not been used') || (msg ?? '').contains('disabled') =>
        'Google Drive isn\'t switched on for this app yet. Ask Claude to fix it.',
      403 when (msg ?? '').toLowerCase().contains('quota') || (msg ?? '').toLowerCase().contains('storage') =>
        'Your Google Drive is full. Free up space in Drive and try again.',
      403 => 'Google Drive didn\'t allow that. Sign in again and allow access.',
      404 => 'That file is no longer in Drive.',
      429 => 'Google Drive is busy. Try again in a minute.',
      >= 500 => 'Google Drive is having trouble. Try again in a minute.',
      _ => 'Google Drive couldn\'t do that. Try again.',
    };
  }

  /// One file's details (name, modified time, description).
  Future<DriveFile> file(String id) async => DriveFile.fromJson(
      jsonDecode((await _send('GET', Uri.parse('$_api/files/$id').replace(queryParameters: {'fields': _fields}))).body)
          as Map<String, dynamic>);

  /// Lists files matching [q] (all pages).
  Future<List<DriveFile>> list(String q) async {
    final out = <DriveFile>[];
    String? page;
    do {
      final url = Uri.parse('$_api/files').replace(queryParameters: {
        'q': q,
        'fields': 'nextPageToken,files($_fields)',
        'pageSize': '1000',
        'spaces': 'drive',
        if (page != null) 'pageToken': page,
      });
      final j = jsonDecode((await _send('GET', url)).body) as Map<String, dynamic>;
      out.addAll(((j['files'] as List?) ?? const []).map((e) => DriveFile.fromJson(e as Map<String, dynamic>)));
      page = j['nextPageToken'] as String?;
    } while (page != null);
    return out;
  }

  /// The sync folder, or null when it doesn't exist yet.
  Future<DriveFile?> findFolder() async {
    final found = await list("mimeType='application/vnd.google-apps.folder' and trashed=false and "
        "appProperties has { key='notesApp' and value='root' }");
    return found.isEmpty ? null : found.first;
  }

  Future<String> createFolder() async {
    final res = await _send('POST', Uri.parse('$_api/files?fields=id'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'name': kSyncFolderName,
          'mimeType': 'application/vnd.google-apps.folder',
          'appProperties': {'notesApp': 'root'},
        }));
    return (jsonDecode(res.body) as Map)['id'] as String;
  }

  /// The "Notes transcripts" folder, or null before the first transcript.
  Future<DriveFile?> findTranscripts() async {
    final found = await list("mimeType='application/vnd.google-apps.folder' and trashed=false and "
        "appProperties has { key='notesApp' and value='transcripts' }");
    return found.isEmpty ? null : found.first;
  }

  Future<String> createTranscripts() async {
    final res = await _send('POST', Uri.parse('$_api/files?fields=id'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'name': kTranscriptsFolderName,
          'mimeType': 'application/vnd.google-apps.folder',
          'appProperties': {'notesApp': 'transcripts'},
        }));
    return (jsonDecode(res.body) as Map)['id'] as String;
  }

  /// The "Notes Inbox" folder Claude puts PDFs in. Needs [kDriveReadScope].
  Future<String> findInbox() async {
    final found = await list("mimeType='application/vnd.google-apps.folder' and trashed=false and "
        "name='$kInboxFolderName'");
    if (found.isEmpty) return kInboxFolderId;
    return (found.where((f) => f.id == kInboxFolderId).firstOrNull ?? found.first).id;
  }

  /// PDFs directly inside [folderId], newest first.
  Future<List<DriveFile>> pdfsIn(String folderId) async {
    final files = await list("'$folderId' in parents and mimeType='application/pdf' and trashed=false");
    files.sort((a, b) => (b.modified ?? DateTime(0)).compareTo(a.modified ?? DateTime(0)));
    return files;
  }

  /// Folders directly inside [folderId].
  Future<List<DriveFile>> foldersIn(String folderId) =>
      list("'$folderId' in parents and mimeType='application/vnd.google-apps.folder' and trashed=false");

  /// Every PDF under [folderId], with the subfolder path it sits in
  /// (["Anatomy", "Practicals"]), up to [depth] folders deep.
  Future<List<(DriveFile, List<String>)>> pdfsUnder(String folderId,
      {int depth = 3, List<String> path = const []}) async {
    final out = [for (final f in await pdfsIn(folderId)) (f, path)];
    if (depth > 0) {
      for (final sub in await foldersIn(folderId)) {
        out.addAll(await pdfsUnder(sub.id, depth: depth - 1, path: [...path, sub.name]));
      }
    }
    return out;
  }

  /// The saved versions of a file, newest first.
  Future<List<DriveRevision>> revisions(String fileId) async {
    final out = <DriveRevision>[];
    String? page;
    do {
      final url = Uri.parse('$_api/files/$fileId/revisions').replace(queryParameters: {
        'fields': 'nextPageToken,revisions(id,modifiedTime,size,keepForever,md5Checksum)',
        'pageSize': '200',
        if (page != null) 'pageToken': page,
      });
      final j = jsonDecode((await _send('GET', url)).body) as Map<String, dynamic>;
      for (final r in (j['revisions'] as List?) ?? const []) {
        out.add(DriveRevision(
          (r as Map)['id'] as String,
          DateTime.tryParse((r['modifiedTime'] as String?) ?? '') ?? DateTime(0),
          size: int.tryParse('${r['size'] ?? ''}'),
          kept: r['keepForever'] == true,
          md5: r['md5Checksum'] as String?,
        ));
      }
      page = j['nextPageToken'] as String?;
    } while (page != null);
    out.sort((a, b) => b.modified.compareTo(a.modified));
    return out;
  }

  Future<Uint8List> downloadRevision(String fileId, String revisionId) async =>
      (await _send('GET', Uri.parse('$_api/files/$fileId/revisions/$revisionId?alt=media'))).bodyBytes;

  /// Keeps the file's current version for good.
  Future<void> keepLatest(String fileId) async {
    final j = jsonDecode((await _send('GET', Uri.parse('$_api/files/$fileId?fields=headRevisionId'))).body) as Map;
    final rev = j['headRevisionId'] as String?;
    if (rev == null) return;
    await _send('PATCH', Uri.parse('$_api/files/$fileId/revisions/$rev?fields=id'),
        headers: {'Content-Type': 'application/json'}, body: jsonEncode({'keepForever': true}));
  }

  /// Files directly inside [folderId].
  Future<List<DriveFile>> children(String folderId) => list("'$folderId' in parents and trashed=false");

  /// Creates a file, or replaces the content of [id]. Returns the file id.
  Future<String> upload({
    String? id,
    required String name,
    required String parent,
    required List<int> bytes,
    required String mime,
    Map<String, String> props = const {},
    String? driveMime,
  }) async =>
      (await put(id: id, name: name, parent: parent, bytes: bytes, mime: mime, props: props, driveMime: driveMime)).id;

  /// [upload], returning the file as Drive now has it.
  Future<DriveFile> put({
    String? id,
    required String name,
    required String parent,
    required List<int> bytes,
    required String mime,
    Map<String, String> props = const {},
    String? driveMime,
  }) async {
    const boundary = 'notes_sync_boundary_7f3a';
    // [driveMime] asks Drive to convert, e.g. plain text into a Google Doc.
    final meta = <String, dynamic>{'name': name, 'appProperties': props, 'mimeType': driveMime ?? mime};
    if (id == null) meta['parents'] = [parent];
    final body = BytesBuilder(copy: false)
      ..add(utf8.encode('--$boundary\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n'
          '${jsonEncode(meta)}\r\n--$boundary\r\nContent-Type: $mime\r\n\r\n'))
      ..add(bytes)
      ..add(utf8.encode('\r\n--$boundary--'));
    final url = id == null
        ? Uri.parse('$_upload/files?uploadType=multipart&fields=$_fields')
        : Uri.parse('$_upload/files/$id?uploadType=multipart&fields=$_fields');
    final res = await _send(id == null ? 'POST' : 'PATCH', url,
        headers: {'Content-Type': 'multipart/related; boundary=$boundary'}, body: body.takeBytes());
    return DriveFile.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<Uint8List> download(String id) async => (await _send('GET', Uri.parse('$_api/files/$id?alt=media'))).bodyBytes;

  /// Moves a file to the Drive trash (it can still be restored there).
  Future<void> trash(String id) => _send('PATCH', Uri.parse('$_api/files/$id?fields=id'),
      headers: {'Content-Type': 'application/json'}, body: jsonEncode({'trashed': true}));
}
