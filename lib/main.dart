import 'package:material_ui/material_ui.dart';

import 'data/local_store.dart';
import 'screens/library_screen.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // PDF pages are big pictures. Keep about a dozen decoded pages around (enough
  // for smooth scrolling back and forth) without crowding a 4 GB tablet.
  PaintingBinding.instance.imageCache
    ..maximumSize = 300
    ..maximumSizeBytes = 140 << 20;
  final store = await LocalStore.open();
  themeMode.value = themeModeFromName((await store.loadPrefs())['themeMode']);
  runApp(StudyApp(store: store));
}

class StudyApp extends StatelessWidget {
  const StudyApp({super.key, required this.store});
  final LocalStore store;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeMode,
      builder: (context, mode, _) => MaterialApp(
        title: 'Notes',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: mode,
        themeAnimationDuration: const Duration(milliseconds: 350),
        home: LibraryScreen(store: store),
      ),
    );
  }
}
