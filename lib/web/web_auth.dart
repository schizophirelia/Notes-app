import 'dart:js_interop';

@JS('notesAuth.token')
external JSPromise<JSString> _token(JSString clientId, JSString prompt);

@JS('notesAuth.cached')
external JSString _cached();

@JS('notesAuth.forget')
external void _forget();

/// Google sign-in in the browser, through the helper in web/index.html.
class WebAuth {
  WebAuth(this.clientId);
  final String clientId;

  /// A token saved earlier in this tab, if it hasn't expired.
  String? cached() {
    final t = _cached().toDart;
    return t.isEmpty ? null : t;
  }

  /// Opens Google's sign-in window. Call from a button press.
  Future<String> signIn({bool chooseAccount = false}) async {
    try {
      return (await _token(clientId.toJS, (chooseAccount ? 'select_account' : '').toJS).toDart).toDart;
    } catch (e) {
      // The page rejects with a plain message string.
      final msg = '$e';
      throw Exception(msg.isEmpty || msg.startsWith('Instance of') ? 'Sign-in failed.' : msg);
    }
  }

  void signOut() => _forget();
}
