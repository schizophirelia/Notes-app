import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// A tiny in-memory Google Drive that speaks the calls DriveApi makes.
class FakeDrive {
  final files = <String, Map<String, dynamic>>{};
  final calls = <String>[];
  var _n = 0;
  int tokenRefreshes = 0;
  bool expireOnce = false;

  Future<String> token({bool refresh = false}) async {
    if (refresh) tokenRefreshes++;
    return refresh ? 'fresh' : 'old';
  }

  bool _match(Map<String, dynamic> f, String q) {
    if (f['trashed'] == true) return false;
    final parent = RegExp(r"'([^']+)' in parents").firstMatch(q);
    if (parent != null) return (f['parents'] as List).contains(parent.group(1));
    if (q.contains("value='root'")) return (f['appProperties'] as Map)['notesApp'] == 'root';
    return false;
  }

  Map<String, dynamic> _multipart(http.Request r) {
    final boundary = r.headers['Content-Type']!.split('boundary=').last;
    final parts = latin1.decode(r.bodyBytes).split('--$boundary');
    final meta = jsonDecode(parts[1].split('\r\n\r\n')[1].trim()) as Map<String, dynamic>;
    final content = parts[2].substring(parts[2].indexOf('\r\n\r\n') + 4);
    meta['content'] = latin1.encode(content.substring(0, content.length - 2));
    return meta;
  }

  late final client = MockClient((r) async {
    final req = r;
    calls.add('${r.method} ${r.url.path}');
    if (expireOnce && r.headers['Authorization'] == 'Bearer old') {
      expireOnce = false;
      return http.Response('{"error":{"message":"expired"}}', 401);
    }
    final path = r.url.path;
    if (r.method == 'GET' && path == '/drive/v3/files') {
      final q = r.url.queryParameters['q']!;
      final hits = [
        for (final e in files.entries)
          if (_match(e.value, q)) {'id': e.key, 'name': e.value['name'], 'appProperties': e.value['appProperties']}
      ];
      return http.Response(jsonEncode({'files': hits}), 200);
    }
    if (r.method == 'POST' && path == '/drive/v3/files') {
      final id = 'f${_n++}';
      files[id] = {...jsonDecode(req.body) as Map<String, dynamic>, 'parents': <String>[]};
      return http.Response(jsonEncode({'id': id}), 200);
    }
    if (r.method == 'POST' && path == '/upload/drive/v3/files') {
      final id = 'f${_n++}';
      files[id] = _multipart(req);
      return http.Response(jsonEncode({'id': id}), 200);
    }
    if (r.method == 'PATCH' && path.startsWith('/upload/drive/v3/files/')) {
      final id = path.split('/').last;
      final m = _multipart(req);
      files[id] = {...files[id]!, ...m};
      return http.Response(jsonEncode({'id': id}), 200);
    }
    if (r.method == 'PATCH' && path.startsWith('/drive/v3/files/')) {
      final id = path.split('/').last;
      files[id]!.addAll(jsonDecode(req.body) as Map<String, dynamic>);
      return http.Response(jsonEncode({'id': id}), 200);
    }
    if (r.method == 'GET' && path.startsWith('/drive/v3/files/')) {
      return http.Response.bytes(files[path.split('/').last]!['content'] as List<int>, 200);
    }
    return http.Response('nope', 400);
  });

  Map<String, dynamic>? byKey(String key) => files.values
      .where((f) => f['trashed'] != true && (f['appProperties'] as Map?)?['key'] == key)
      .firstOrNull;
}
