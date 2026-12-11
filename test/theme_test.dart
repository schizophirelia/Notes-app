import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_app/data/local_store.dart';
import 'package:study_app/main.dart';
import 'package:study_app/theme.dart';

void main() {
  testWidgets('appearance switch turns on dark mode and remembers it', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = LocalStore.at(Directory.systemTemp.createTempSync('theme'));
    await tester.pumpWidget(StudyApp(store: store));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(Theme.of(tester.element(find.text('Notes').first)).brightness, Brightness.light);

    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    expect(themeMode.value, ThemeMode.dark);
    expect(Theme.of(tester.element(find.text('Notes').first)).brightness, Brightness.dark);
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
    }
    final prefs = (await tester.runAsync(store.loadPrefs))!;
    expect(prefs['themeMode'], 'dark');

    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();
    expect(themeMode.value, ThemeMode.light);
    themeMode.value = ThemeMode.system;
  });

  test('light and dark palettes are both registered', () {
    expect(AppTheme.light().extension<Palette>(), Palette.light);
    expect(AppTheme.dark().extension<Palette>(), Palette.dark);
    expect(Palette.dark.isDark, isTrue);
    expect(Palette.light.isDark, isFalse);
  });
}
