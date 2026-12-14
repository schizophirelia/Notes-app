import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/ai/claude.dart';
import 'package:study_app/errors.dart';
import 'package:study_app/sync/drive_api.dart';

void main() {
  test('errors read as one plain sentence, with no codes', () {
    expect(plainError(const SocketException('Failed host lookup: www.googleapis.com')),
        'No internet connection. Check the Wi-Fi and try again.');
    expect(plainError(TimeoutException('x')), 'That took too long. Check the internet and try again.');
    expect(plainError(const FileSystemException('Cannot open file', '/x', OSError('No space left on device', 28))),
        'The tablet is out of storage. Free up some space and try again.');
    expect(plainError(const FormatException('Invalid PDF header')),
        'That file looks damaged, or isn\'t the kind of file it says it is.');
    expect(plainError(AiError('Claude is busy right now. Try again in a minute.')),
        'Claude is busy right now. Try again in a minute.');
    expect(plainError(DriveError('Your Google sign-in ran out. Sign in again.', status: 401)),
        'Your Google sign-in ran out. Sign in again.');
    expect(plainError(const HttpException('The download didn\'t work.')), 'The download didn\'t work.');
    expect(plainError(StateError('Bad state: _Element@123')), 'Something went wrong. Please try again.');
    expect(couldnt('save', const SocketException('x')),
        'Couldn\'t save. No internet connection. Check the Wi-Fi and try again.');
  });
}
