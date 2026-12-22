import 'dart:io';

import 'package:file/memory.dart';

/// Files for the website. A browser has none, so everything the app would
/// put in its folders is kept in memory: the same notebook screen and store
/// then work unchanged. What has to last goes to Drive, and until it is there
/// to the browser's own storage (see [Drafts]).
base class WebFiles extends IOOverrides {
  final _fs = MemoryFileSystem();

  @override
  File createFile(String path) => _fs.file(path);
  @override
  Directory createDirectory(String path) => _fs.directory(path);
  @override
  Directory getSystemTempDirectory() => _fs.systemTempDirectory;
}
