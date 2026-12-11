// Makes sure every plugin compiles on this Flutter version.
import 'package:archive/archive.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_digital_ink_recognition/google_mlkit_digital_ink_recognition.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:record/record.dart';
import 'package:share_plus/share_plus.dart';

void main() {
  test('plugins compile', () {
    expect(Archive, isNotNull);
    expect(AudioPlayer, isNotNull);
    expect(DigitalInkRecognizer, isNotNull);
    expect(pw.Document, isNotNull);
    expect(AudioRecorder, isNotNull);
    expect(SharePlus, isNotNull);
  });
}
