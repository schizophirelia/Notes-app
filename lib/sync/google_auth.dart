import 'package:google_sign_in/google_sign_in.dart';

import 'drive_api.dart';

/// Google sign-in for Drive sync on the tablet. Asks only for drive.file,
/// so the app can see the files it made and nothing else in Drive.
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
      throw DriveError(switch (e.code) {
        GoogleSignInExceptionCode.canceled =>
          'Sign-in was cancelled. If you did pick an account, the Google Cloud setup may not match this app yet.',
        GoogleSignInExceptionCode.clientConfigurationError =>
          'Google sign-in is not set up correctly for this app (check the Android client and SHA-1).',
        _ => 'Google sign-in failed: ${e.description ?? e.code.name}',
      });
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
    _account = null;
    if (_ready) await GoogleSignIn.instance.disconnect();
  }
}
