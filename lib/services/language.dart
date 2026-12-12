import 'package:google_mlkit_translation/google_mlkit_translation.dart' as mlkit;
import 'package:url_launcher/url_launcher.dart';

/// Translates on the device with Google ML Kit (free; each language pack
/// downloads once, about 30 MB, then works offline).
abstract class Translator {
  Future<String> translate(String text, String from, String to);
}

class MlKitTranslator implements Translator {
  @override
  Future<String> translate(String text, String from, String to) async {
    final src = _lang(from), dst = _lang(to);
    final models = mlkit.OnDeviceTranslatorModelManager();
    for (final l in [src, dst]) {
      if (!await models.isModelDownloaded(l.bcpCode)) await models.downloadModel(l.bcpCode, isWifiRequired: false);
    }
    final t = mlkit.OnDeviceTranslator(sourceLanguage: src, targetLanguage: dst);
    try {
      return await t.translateText(text);
    } finally {
      await t.close();
    }
  }

  static mlkit.TranslateLanguage _lang(String code) => mlkit.TranslateLanguage.values
      .firstWhere((l) => l.bcpCode == code, orElse: () => mlkit.TranslateLanguage.english);
}

/// Languages offered in the translate sheet (ML Kit codes).
const kLanguages = <String, String>{
  'en': 'English',
  'ar': 'Arabic',
  'fr': 'French',
  'es': 'Spanish',
  'de': 'German',
  'it': 'Italian',
  'pt': 'Portuguese',
  'tr': 'Turkish',
  'ru': 'Russian',
  'zh': 'Chinese',
  'ja': 'Japanese',
  'ko': 'Korean',
  'hi': 'Hindi',
};

/// Opens a dictionary definition in the browser (needs internet).
Future<bool> lookUpWord(String word) =>
    launchUrl(Uri.https('www.google.com', '/search', {'q': 'define $word'}), mode: LaunchMode.externalApplication);

/// The Google Calendar "new event" link, filled in: all-day, or from
/// [startMinute] (minutes after midnight) for [lengthMinutes].
Uri googleCalendarLink(
    {required String title, required DateTime day, String details = '', int? startMinute, int lengthMinutes = 120}) {
  String d(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}${t.month.toString().padLeft(2, '0')}${t.day.toString().padLeft(2, '0')}';
  String dt(DateTime t) => '${d(t)}T${t.hour.toString().padLeft(2, '0')}${t.minute.toString().padLeft(2, '0')}00';
  final String dates;
  if (startMinute == null) {
    dates = '${d(day)}/${d(DateTime(day.year, day.month, day.day + 1))}';
  } else {
    final start = DateTime(day.year, day.month, day.day, 0, startMinute);
    dates = '${dt(start)}/${dt(start.add(Duration(minutes: lengthMinutes)))}';
  }
  return Uri.https('calendar.google.com', '/calendar/render', {
    'action': 'TEMPLATE',
    'text': title,
    'dates': dates,
    'details': details,
  });
}

/// Opens Google Calendar's "new event" screen filled in, ready to save.
Future<bool> addToGoogleCalendar(
        {required String title,
        required DateTime day,
        String details = '',
        int? startMinute,
        int lengthMinutes = 120}) =>
    launchUrl(
        googleCalendarLink(
            title: title, day: day, details: details, startMinute: startMinute, lengthMinutes: lengthMinutes),
        mode: LaunchMode.externalApplication);

/// The Google Drive folder Claude puts PDFs in for this tablet.
const kDriveInboxName = 'Notes Inbox';

/// Opens that folder in the Drive app. Tap a PDF there, then
/// "Open with" > Notes, and it lands in the Inbox folder here.
Future<bool> openDriveInbox() =>
    launchUrl(Uri.https('drive.google.com', '/drive/folders/1bUg8LEdPD3LP-13z5R-6qy5_77zTTL8M'),
        mode: LaunchMode.externalApplication);
