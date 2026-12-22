import 'dart:js_interop';
import 'dart:typed_data';

import 'drafts.dart';

// The other half of these is in web/index.html.

@JS('notesPage.unsaved')
external set _unsaved(bool v);

@JS('notesPage.fileUrl')
external JSString _fileUrl(JSUint8Array bytes, JSString type);

@JS('notesDrafts.all')
external JSPromise<JSArray<JSArray<JSAny>>> _all();

@JS('notesDrafts.put')
external JSPromise<JSAny?> _put(JSString key, JSUint8Array bytes);

@JS('notesDrafts.remove')
external JSPromise<JSAny?> _remove(JSString key);

/// While true, closing the tab asks first.
void setUnsaved(bool v) => _unsaved = v;

/// An address the browser can play [bytes] from.
String fileUrl(Uint8List bytes, String type) => _fileUrl(bytes.toJS, type.toJS).toDart;

/// Drafts in the browser's IndexedDB: they survive closing the tab, a crash
/// and being offline.
class BrowserDrafts implements Drafts {
  @override
  Future<Map<String, Uint8List>> all() async => {
        for (final e in (await _all().toDart).toDart)
          (e.toDart[0] as JSString).toDart: (e.toDart[1] as JSUint8Array).toDart,
      };

  @override
  Future<void> put(String key, Uint8List bytes) async => _put(key.toJS, bytes.toJS).toDart;

  @override
  Future<void> remove(String key) async => _remove(key.toJS).toDart;
}
