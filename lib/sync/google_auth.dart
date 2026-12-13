import 'package:google_sign_in/google_sign_in.dart';

import 'drive_api.dart';

/// Google sign-in for Drive on the tablet. Sync asks only for drive.file, so
/// it sees the files the app made. Read access to the rest of Drive is asked
/// for separately, the first time PDFs from Claude are opened in the app.
class GoogleAuth {
  GoogleAuth._();
  static final GoogleAuth instance = GoogleAuth._();

  bool _ready = false;
  GoogleSignInAccount? _account;
  String? _token;

  bool get configured => kGoogleClientId.isNotEmpty;
  String? get email => _account?.email;

  Future<void> _init() async {
    if (_ready) return;
    if (!configured) throw DriveError('Drive sync is not set up yet (no Google client id in this build).');
    await GoogleSignIn.instance.initialize(serverClientId: kGoogleClientId);
    _ready = true;
  }

  static DriveError _explain(GoogleSignInException e) {
    final detail = e.description == null || e.description!.isEmpty ? e.code.name : '${e.code.name}: ${e.description}';
    return DriveError(switch (e.code) {
      GoogleSignInExceptionCode.canceled =>
        'Sign-in didn\'t finish. If Google said "Google hasn\'t verified this app", '
            'tap Continue (it\'s your own app, still in testing), then allow Drive access and tick every box. '
            'If it was something else, send Claude this: $detail',
      GoogleSignInExceptionCode.clientConfigurationError =>
        'Google sign-in is not set up correctly for this app (check the Android client and SHA-1). Details: $detail',
      _ => 'Google sign-in failed ($detail).',
    });
  }

  /// Interactive sign-in from a button press. Returns the account email.
  Future<String> signIn() async {
    await _init();
    try {
      final acc = await GoogleSignIn.instance.authenticate(scopeHint: const [kDriveScope]);
      _account = acc;
      final authz = await acc.authorizationClient.authorizeScopes(const [kDriveScope]);
      _token = authz.accessToken;
      return acc.email;
    } on GoogleSignInException catch (e) {
      throw _explain(e);
    }
  }

  static const _inboxScopes = [kDriveScope, kDriveReadScope];
  String? _readToken;

  /// A token that can read the PDFs Claude puts in "Notes Inbox".
  /// With [interactive], Google's sign-in and "allow" screens show when needed
  /// (only from a button press); otherwise it fails quietly.
  Future<String> inboxToken({bool refresh = false, bool interactive = false}) async {
    await _init();
    if (refresh && _readToken != null) {
      await GoogleSignIn.instance.authorizationClient.clearAuthorizationToken(accessToken: _readToken!);
      _readToken = null;
    }
    if (_readToken != null) return _readToken!;
    try {
      _account ??= await GoogleSignIn.instance.attemptLightweightAuthentication();
      if (_account == null && interactive) {
        _account = await GoogleSignIn.instance.authenticate(scopeHint: _inboxScopes);
      }
      final client = _account?.authorizationClient ?? GoogleSignIn.instance.authorizationClient;
      var authz = await client.authorizationForScopes(_inboxScopes);
      if (authz == null && interactive) authz = await client.authorizeScopes(_inboxScopes);
      if (authz == null) throw DriveError('Connect Google Drive to see PDFs from Claude.', status: 401);
      return _readToken = authz.accessToken;
    } on GoogleSignInException catch (e) {
      throw _explain(e);
    }
  }

  /// A token without showing anything, for background syncs.
  Future<String> token({bool refresh = false}) async {
    await _init();
    if (refresh && _token != null) {
      await GoogleSignIn.instance.authorizationClient.clearAuthorizationToken(accessToken: _token!);
      _token = null;
    }
    if (_token != null) return _token!;
    _account ??= await GoogleSignIn.instance.attemptLightweightAuthentication();
    final client = _account?.authorizationClient ?? GoogleSignIn.instance.authorizationClient;
    final authz = await client.authorizationForScopes(const [kDriveScope]);
    if (authz == null) throw DriveError('Google sign-in expired. Sign in again.', status: 401);
    return _token = authz.accessToken;
  }

  Future<void> signOut() async {
    _token = null;
    _readToken = null;
    _account = null;
    if (_ready) await GoogleSignIn.instance.disconnect();
  }
}
