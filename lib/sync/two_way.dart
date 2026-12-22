import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../models/models.dart';
import 'drive_api.dart';
import 'merge.dart';

/// Which kind of document is being merged.
enum DocKind { notebook, library }

/// Where a document stands after a sync.
class Synced {
  Synced(this.file, this.bytes, {required this.uploaded, required this.changedHere});

  /// The file in Drive, as this device now knows it.
  final DriveFile file;

  /// What Drive holds. The local copy should become this (or have this merged
  /// in, if it was edited in the meantime), and it is the base for next time.
  final Uint8List bytes;
  final bool uploaded;

  /// Whether [bytes] has something the local copy didn't.
  final bool changedHere;
}

/// Syncs one saved document at a time with its file in Drive, merging when
/// both sides changed. The tablet and the website both use this.
class TwoWay {
  TwoWay(this.api, this.folder, this.device);
  final DriveApi api;
  final String folder;

  /// This device's name in the documents' save counters.
  final String device;

  /// Brings [local] and the file in Drive together.
  ///
  /// [base] is the content both had after this device's last sync, and
  /// [knownMd5] the fingerprint Drive's file had then. [changed] says whether
  /// the local copy was edited since.
  Future<Synced?> sync({
    required String key,
    required String name,
    required Map<String, String> props,
    required DriveFile? remote,
    required String? knownMd5,
    required Uint8List? base,
    required Uint8List local,
    required bool changed,
    DocKind kind = DocKind.notebook,
  }) async {
    final merged = <String?>{knownMd5}..remove(null); // versions of the file already in [mine]
    var mine = await _prepare(_Job(base, local, null, device, kind));
    var changedHere = mine.changedHere;
    var send = remote == null || mine.changedHere || (changed && !mine.sameAsBase);

    if (remote != null && (remote.md5 == null || remote.md5 != knownMd5 || mine.unsure)) {
      final theirs = await api.download(remote.id);
      merged.addAll([remote.md5, md5.convert(theirs).toString()]);
      mine = await _merge(_Job(base, mine.bytes, theirs, device, kind));
      changedHere |= mine.changedHere;
      send = mine.newToDrive;
      if (!send) return Synced(remote, theirs, uploaded: false, changedHere: changedHere);
    }
    if (!send) return null;

    var file = remote;
    for (var attempt = 0;; attempt++) {
      final up = await _count(_Job(null, mine.bytes, null, device, kind));
      final sent = await api.put(
          id: file?.id, name: name, parent: folder, bytes: up, mime: 'application/json', props: {'key': key, ...props});
      merged.addAll([sent.md5, md5.convert(up).toString()]);
      final before = file;
      file = sent;
      // Drive has no "only if nobody else saved" for uploads. It does keep
      // every version, so look for one that slipped in between and merge it.
      final missed = before == null ? const <Uint8List>[] : await _missed(sent, before, merged);
      mine = _Out(up, changedHere: false, newToDrive: false);
      for (final theirs in missed) {
        final m = await _merge(_Job(base, mine.bytes, theirs, device, kind));
        changedHere |= m.changedHere;
        mine = _Out(m.bytes, changedHere: m.changedHere, newToDrive: mine.newToDrive || m.changedHere);
      }
      if (!mine.newToDrive || attempt >= 4) return Synced(sent, up, uploaded: true, changedHere: changedHere);
    }
  }

  /// Versions saved after [before] by someone else, oldest first.
  Future<List<Uint8List>> _missed(DriveFile sent, DriveFile before, Set<String?> merged) async {
    final since = <DriveRevision>[];
    for (final r in await api.revisions(sent.id)) {
      if (r.id == sent.head) continue;
      if (r.id == before.head || (r.md5 != null && merged.contains(r.md5))) break;
      if (before.modified != null && r.modified.isBefore(before.modified!)) break;
      since.add(r);
    }
    final out = <Uint8List>[];
    for (final r in since.reversed) {
      final bytes = await api.downloadRevision(sent.id, r.id);
      if (merged.contains(md5.convert(bytes).toString())) continue;
      merged.addAll([r.md5, md5.convert(bytes).toString()]);
      out.add(bytes);
    }
    return out;
  }
}

class _Job {
  _Job(this.base, this.local, this.remote, this.device, this.kind);
  final Uint8List? base, remote;
  final Uint8List local;
  final String device;
  final DocKind kind;
}

class _Out {
  _Out(this.bytes, {required this.changedHere, required this.newToDrive, this.unsure = false, this.sameAsBase = false});
  final Uint8List bytes;
  final bool changedHere, newToDrive;

  /// The local copy was synced before, but what it was synced with is gone,
  /// so Drive has to be read again even if it looks unchanged.
  final bool unsure;

  /// Only opened and saved again, with nothing changed.
  final bool sameAsBase;
}

// Big notebooks take a moment to read and write, so on the tablet this work
// happens off the screen's thread (compute runs it in place on the web).

Json _read(Uint8List b) => jsonDecode(utf8.decode(b)) as Json;
Uint8List _write(Json j) => utf8.encode(jsonEncode(j));

Future<_Out> _prepare(_Job j) => compute(_prepareNow, j);
Future<_Out> _merge(_Job j) => compute(_mergeNow, j);
Future<Uint8List> _count(_Job j) => compute(_countNow, j);

_Out _prepareNow(_Job j) {
  final local = _read(j.local);
  if (j.base == null) return _Out(j.local, changedHere: false, newToDrive: false, unsure: versionOf(local).isNotEmpty);
  final base = _read(j.base!);
  var mine = local;
  // Fields this version of the app doesn't know were dropped when the
  // notebook was opened here: put them back from the last synced copy.
  if (j.kind == DocKind.notebook) {
    final asRead = Notebook.fromJson(_read(j.base!)).toJson();
    if (!sameDocument(asRead, base)) mine = applyEdits(asRead, local, base)..[kSyncField] = local[kSyncField];
  }
  // Something saved an old copy over the synced one (a notebook opened just
  // before a sync finished, a restored backup): add back what it lacks.
  final stale = !includes(versionOf(local), versionOf(base));
  if (stale) mine = mergeDocuments(null, mine, base);
  final asBase = sameDocument(mine, base);
  return identical(mine, local)
      ? _Out(j.local, changedHere: false, newToDrive: false, sameAsBase: asBase)
      : _Out(_write(mine), changedHere: stale, newToDrive: false, sameAsBase: asBase);
}

_Out _mergeNow(_Job j) {
  final local = _read(j.local), remote = _read(j.remote!);
  final base = j.base == null ? null : _read(j.base!);
  final out = mergeDocuments(base, local, remote);
  return _Out(_write(out), changedHere: !sameDocument(out, local), newToDrive: !sameDocument(out, remote));
}

Uint8List _countNow(_Job j) {
  final doc = _read(j.local);
  doc[kSyncField] = nextVersion(versionOf(doc), j.device);
  return _write(doc);
}
