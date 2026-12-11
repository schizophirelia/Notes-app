import 'package:material_ui/material_ui.dart';

import 'sync/drive_api.dart';
import 'web/web_auth.dart';
import 'web/web_viewer.dart';

/// The website: shows the notebooks the tablet synced to Google Drive.
/// Build: flutter build web --target lib/web_main.dart
void main() {
  final auth = WebAuth(kGoogleClientId);
  runApp(NotesWebApp(
    session: WebSession(
      cached: auth.cached,
      signIn: ({bool chooseAccount = false}) => auth.signIn(chooseAccount: chooseAccount),
      signOut: auth.signOut,
    ),
  ));
}
