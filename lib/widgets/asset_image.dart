import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// Whether this is the website rather than the app. Things only the tablet
/// can do (Claude, recording, the camera, reading handwriting) are left out
/// of the menus there.
bool onWebsite = kIsWeb;

/// Gets a notebook's picture or recording that isn't on this device yet, by
/// its path. Set on the website, where they are read from Drive when needed;
/// null in the app, where they are always files.
Future<Uint8List?> Function(String path)? fetchAsset;

/// Goes up when pictures that couldn't be fetched are worth another try.
int assetTries = 0;

/// Bytes of a notebook file, fetched first if need be.
Future<Uint8List?> assetBytes(String path) async {
  final f = File(path);
  if (await f.exists()) return f.readAsBytes();
  return fetchAsset?.call(path);
}

/// A notebook's picture: from its file in the app, fetched on the website.
ImageProvider assetImage(File file) => fetchAsset == null ? FileImage(file) : _FetchedImage(file.path, assetTries);

class _FetchedImage extends ImageProvider<_FetchedImage> {
  const _FetchedImage(this.path, this.attempt);
  final String path;
  final int attempt;

  @override
  Future<_FetchedImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_FetchedImage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _load(key, decode), scale: 1, debugLabel: path);

  Future<ui.Codec> _load(_FetchedImage key, ImageDecoderCallback decode) async {
    try {
      final bytes = await assetBytes(path);
      if (bytes == null) throw StateError('No picture at $path');
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } catch (_) {
      // Forget the failure, so it is tried again next time it's shown.
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) => other is _FetchedImage && other.path == path && other.attempt == attempt;
  @override
  int get hashCode => Object.hash(path, attempt);
}
