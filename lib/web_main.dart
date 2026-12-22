import 'dart:io';

import 'package:audioplayers/audioplayers.dart' show UrlSource;
import 'package:material_ui/material_ui.dart';

import 'audio/audio_service.dart';
import 'screens/sync_sheet.dart' show AutoSync;
import 'sync/drive_api.dart';
import 'web/browser.dart';
import 'web/web_auth.dart';
import 'web/web_files.dart';
import 'web/web_viewer.dart';
import 'widgets/asset_image.dart';

/// The website: the notebooks from Google Drive, to read and to write in.
/// Build: flutter build web --target lib/web_main.dart
void main() {
  IOOverrides.global = WebFiles();
  AutoSync.active = false; // the tablet's sync; the website has its own
  audioSource = (path) async {
    final bytes = await assetBytes(path);
    if (bytes == null) throw Exception('That recording isn\'t in Drive yet.');
    return UrlSource(fileUrl(bytes, 'audio/mp4'));
  };
  final auth = WebAuth(kGoogleClientId);
  runApp(NotesWebApp(
    session: WebSession(
      cached: auth.cached,
      signIn: ({bool chooseAccount = false}) => auth.signIn(chooseAccount: chooseAccount),
      signOut: auth.signOut,
      drafts: BrowserDrafts(),
      setUnsaved: setUnsaved,
    ),
  ));
}
