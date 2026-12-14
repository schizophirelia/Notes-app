/// Errors whose message is already written for people (no codes, no jargon).
abstract interface class PlainError implements Exception {
  String get message;
}

/// Turns any error into one short sentence a person can act on. No error
/// codes or technical names: those mean nothing on a tablet.
String plainError(Object e) {
  if (e is PlainError) return e.message;
  final s = e.toString();
  final low = s.toLowerCase();
  if (low.contains('no space left') || low.contains('enospc')) {
    return 'The tablet is out of storage. Free up some space and try again.';
  }
  if (low.contains('socketexception') ||
      low.contains('failed host lookup') ||
      low.contains('network is unreachable') ||
      low.contains('connection refused') ||
      low.contains('connection reset') ||
      low.contains('connection closed') ||
      low.contains('clientexception') ||
      low.contains('handshakeexception')) {
    return 'No internet connection. Check the Wi-Fi and try again.';
  }
  if (low.contains('timeoutexception') || low.contains('timed out')) {
    return 'That took too long. Check the internet and try again.';
  }
  if (low.contains('permission denied') || low.contains('permissiondenied')) {
    return 'The tablet didn\'t allow access to that file.';
  }
  if (low.contains('pathnotfound') || low.contains('no such file') || low.contains('filesystemexception')) {
    return 'The file couldn\'t be found. It may have been moved or deleted.';
  }
  if (low.contains('formatexception') || low.contains('pdf') && (low.contains('invalid') || low.contains('corrupt'))) {
    return 'That file looks damaged, or isn\'t the kind of file it says it is.';
  }
  if (s.startsWith('HttpException: ')) {
    final m = s.substring('HttpException: '.length);
    final cut = m.indexOf(', uri =');
    return cut > 0 ? m.substring(0, cut) : m;
  }
  if (low.contains('out of memory') || low.contains('outofmemory')) {
    return 'That was too big for the tablet to handle. Try a smaller file.';
  }
  return 'Something went wrong. Please try again.';
}

/// "Couldn't save it." plus the plain reason, as one message.
String couldnt(String what, Object e) => 'Couldn\'t $what. ${plainError(e)}';
