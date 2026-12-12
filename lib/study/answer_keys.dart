import '../data/local_store.dart';
import '../import/importer.dart';
import '../models/models.dart';

/// Attaching, swapping and removing answer keys on a worksheet. A key is a
/// PDF of the answers rendered see-through, one picture per page, matched
/// to the notebook's pages in order.
class AnswerKeys {
  AnswerKeys(this.store);
  final LocalStore store;

  /// Renders the answer PDF at [pdfPath] onto [nb]. With [replace] the key
  /// keeps its name and place and just gets the new pictures (a newer
  /// version); otherwise a new key is added and, with [activate], becomes
  /// the one the answers button shows. [kind] is AnswerKey.kAnswers or
  /// AnswerKey.kPrinciples (a principle explainer). Returns the key.
  Future<AnswerKey> attachPdf(Notebook nb, String pdfPath,
      {required String name,
      String? driveId,
      DateTime? sourceModified,
      AnswerKey? replace,
      String kind = AnswerKey.kAnswers,
      bool? activate}) async {
    final shots = await Importer(store).renderAnswers(nb.id, pdfPath);
    if (shots.isEmpty) throw StateError('The answer key has no pages');
    final pages = <String, String>{
      for (var i = 0; i < shots.length && i < nb.pages.length; i++) nb.pages[i].id: shots[i],
    };
    final now = DateTime.now();
    if (replace != null) {
      final old = replace.pages.values.toSet();
      replace
        ..pages = pages
        ..updatedAt = now
        ..sourceModified = sourceModified ?? replace.sourceModified
        ..driveId = driveId ?? replace.driveId;
      await _dropPictures(nb, old);
      return replace;
    }
    final key =
        AnswerKey(name: name, pages: pages, kind: kind, driveId: driveId, sourceModified: sourceModified, addedAt: now);
    nb.answerKeys.add(key);
    // A package's answers come first; its principles don't take over from them.
    if (activate ?? (kind == AnswerKey.kAnswers || nb.currentKey == null)) nb.activeKey = key.id;
    return key;
  }

  /// Takes [key] off the notebook and deletes its pictures.
  Future<void> remove(Notebook nb, AnswerKey key) async {
    nb.answerKeys.remove(key);
    if (nb.activeKey == key.id) nb.activeKey = nb.answerKeys.firstOrNull?.id;
    await _dropPictures(nb, key.pages.values.toSet());
  }

  /// The key that came from Drive file [driveId], if any.
  static AnswerKey? fromDriveFile(Notebook nb, String driveId) =>
      nb.answerKeys.where((k) => k.driveId == driveId).firstOrNull;

  /// True when the Drive file was changed after the key was brought in.
  static bool isOutdated(AnswerKey key, DateTime? driveModified) =>
      driveModified != null &&
      (key.sourceModified == null || driveModified.isAfter(key.sourceModified!.add(const Duration(seconds: 1))));

  Future<void> _dropPictures(Notebook nb, Set<String> names) async {
    final still = {for (final k in nb.answerKeys) ...k.pages.values};
    for (final n in names.difference(still)) {
      final f = store.assetFile(nb.id, n);
      if (await f.exists()) await f.delete();
    }
  }
}
