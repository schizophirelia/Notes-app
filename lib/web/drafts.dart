import 'dart:typed_data';

/// Edits that aren't in Drive yet, kept where they survive closing the tab.
/// Keys: `nb:ID` the notebook, `base:ID` what it was edited from,
/// `asset:ID/NAME` new pictures, `prefs` pens and colours.
abstract class Drafts {
  Future<Map<String, Uint8List>> all();
  Future<void> put(String key, Uint8List bytes);
  Future<void> remove(String key);
}

/// Drafts that only last as long as the page, for tests.
class MemoryDrafts implements Drafts {
  final items = <String, Uint8List>{};
  @override
  Future<Map<String, Uint8List>> all() async => {...items};
  @override
  Future<void> put(String key, Uint8List bytes) async => items[key] = bytes;
  @override
  Future<void> remove(String key) async => items.remove(key);
}
