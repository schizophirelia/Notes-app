import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter/widgets.dart' show TextStyle;

import '../data/local_store.dart';
import '../models/models.dart' show TextBlock;
import 'hand_doc.dart';
import 'hand_ttf.dart';

/// The handwriting font used by text boxes marked [TextBlock.hand], everywhere
/// in the app and on the website.
final handwriting = Handwriting();

class Handwriting extends ChangeNotifier {
  HandDoc _doc = HandDoc();
  HandDoc get doc => _doc;

  /// The loaded font, null when there is none.
  String? _family;
  bool get ready => _family != null;

  /// Whether new typed text, and Claude's, should start in this handwriting.
  bool get forTyped => ready && _doc.typed;
  bool get forClaude => ready && _doc.claude;

  /// [base] in this handwriting. Characters that were never written show in
  /// [fallback].
  TextStyle style(TextStyle base, {String fallback = 'Jakarta'}) =>
      ready ? base.copyWith(fontFamily: _family, fontFamilyFallback: [fallback]) : base;

  int _turn = 0;

  /// Reads the saved handwriting, at the start and after it was synced.
  Future<void> load(LocalStore store) async => use(await store.loadHandwriting() ?? HandDoc());

  /// Shows [next] from now on. Text written in the old version changes along.
  Future<void> use(HandDoc next) async {
    final turn = ++_turn;
    String? family;
    if (next.glyphs.isNotEmpty) {
      final shapes = next.all();
      // A font can't be replaced once loaded, so each version has its own name.
      family = 'Hand-${md5.convert(utf8.encode(jsonEncode(next.toJson()['glyphs']))).toString().substring(0, 12)}';
      if (family != _family) {
        final loader = FontLoader(family);
        for (final bold in [false, true]) {
          loader.addFont(SynchronousFuture(ByteData.sublistView(buildHandTtf(shapes, family: family, bold: bold))));
        }
        await loader.load();
      }
      final letters = [
        for (final e in shapes.entries)
          if (HandDoc.groups['Small letters']!.contains(e.key)) e.value.advance
      ];
      if (turn == _turn) {
        TextBlock.handCharWidth = letters.isEmpty ? 0.5 : letters.reduce((a, b) => a + b) / letters.length;
      }
    }
    if (turn != _turn) return; // a newer one is on its way
    _doc = next;
    _family = family;
    notifyListeners();
  }
}
