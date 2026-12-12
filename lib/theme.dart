import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoPageTransitionsBuilder;
import 'package:material_ui/material_ui.dart';

/// Light, dark or follow the system. Loaded from prefs in main() and changed
/// from the library sidebar.
final themeMode = ValueNotifier<ThemeMode>(ThemeMode.system);

ThemeMode themeModeFromName(Object? name) =>
    ThemeMode.values.firstWhere((m) => m.name == name, orElse: () => ThemeMode.system);

/// The app's own colours, on top of the Material colour scheme, so every
/// screen looks right in light and dark mode. Read with `context.pal`.
@immutable
class Palette extends ThemeExtension<Palette> {
  const Palette({
    required this.bg,
    required this.desk,
    required this.panel,
    required this.panelAlt,
    required this.border,
    required this.strongBorder,
    required this.text,
    required this.body,
    required this.muted,
    required this.faint,
    required this.shadow,
    required this.danger,
    required this.success,
    required this.warning,
    required this.info,
    required this.accent2,
  });

  /// Library background.
  final Color bg;

  /// Behind notebook pages.
  final Color desk;

  /// Cards, bars, sheets.
  final Color panel;

  /// Quiet fills: chips, wells, hovered rows.
  final Color panelAlt;
  final Color border;
  final Color strongBorder;

  /// Headings.
  final Color text;

  /// Normal text and icons.
  final Color body;

  /// Secondary text.
  final Color muted;

  /// Hints and disabled glyphs.
  final Color faint;
  final Color shadow;
  final Color danger;
  final Color success;
  final Color warning;
  final Color info;

  /// Second brand colour, used with the primary in gradients.
  final Color accent2;

  bool get isDark => bg.computeLuminance() < 0.2;

  /// Soft two-layer elevation used for floating things.
  List<BoxShadow> shadowFor(double lift) => [
        BoxShadow(
            color: shadow.withValues(alpha: isDark ? 0.45 : 0.10 + lift * 0.01),
            blurRadius: 10 + lift * 1.4,
            offset: Offset(0, 2 + lift * 0.5)),
        BoxShadow(color: shadow.withValues(alpha: isDark ? 0.3 : 0.05), blurRadius: 2, offset: const Offset(0, 1)),
      ];

  static const light = Palette(
    bg: Color(0xFFF7F6F3),
    desk: Color(0xFFE9EBEF),
    panel: Color(0xFFFFFFFF),
    panelAlt: Color(0xFFF1F0EC),
    border: Color(0xFFE7E5E0),
    strongBorder: Color(0xFFC6CAD5),
    text: Color(0xFF161A24),
    body: Color(0xFF363C4B),
    muted: Color(0xFF6B7385),
    faint: Color(0xFF9CA2B0),
    shadow: Color(0xFF1F2430),
    danger: Color(0xFFD93A3A),
    success: Color(0xFF2E8B57),
    warning: Color(0xFFE07B00),
    info: Color(0xFF2F7FE0),
    accent2: Color(0xFF9A5CD6),
  );

  static const dark = Palette(
    bg: Color(0xFF131519),
    desk: Color(0xFF0C0D10),
    panel: Color(0xFF1C1F26),
    panelAlt: Color(0xFF252932),
    border: Color(0xFF2B2F39),
    strongBorder: Color(0xFF454B5A),
    text: Color(0xFFF2F3F6),
    body: Color(0xFFD2D5DE),
    muted: Color(0xFF9AA1B2),
    faint: Color(0xFF6C7384),
    shadow: Color(0xFF000000),
    danger: Color(0xFFFF6B66),
    success: Color(0xFF5AC98A),
    warning: Color(0xFFFFA94D),
    info: Color(0xFF6AA8FF),
    accent2: Color(0xFFB98AF0),
  );

  @override
  Palette copyWith() => this;

  @override
  Palette lerp(Palette? other, double t) {
    if (other == null) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return Palette(
      bg: l(bg, other.bg),
      desk: l(desk, other.desk),
      panel: l(panel, other.panel),
      panelAlt: l(panelAlt, other.panelAlt),
      border: l(border, other.border),
      strongBorder: l(strongBorder, other.strongBorder),
      text: l(text, other.text),
      body: l(body, other.body),
      muted: l(muted, other.muted),
      faint: l(faint, other.faint),
      shadow: l(shadow, other.shadow),
      danger: l(danger, other.danger),
      success: l(success, other.success),
      warning: l(warning, other.warning),
      info: l(info, other.info),
      accent2: l(accent2, other.accent2),
    );
  }
}

extension PaletteX on BuildContext {
  Palette get pal => Theme.of(this).extension<Palette>() ?? Palette.light;
}

/// App look: warm paper-like surfaces, an indigo accent, Plus Jakarta Sans,
/// soft rounded shapes. Same structure in light and dark.
class AppTheme {
  static const seed = Color(0xFF4C5FD5);
  static const font = 'Jakarta';

  static ThemeData light() => _build(Brightness.light, Palette.light);
  static ThemeData dark() => _build(Brightness.dark, Palette.dark);

  static ThemeData _build(Brightness b, Palette p) {
    final dark = b == Brightness.dark;
    final scheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: b,
      surface: p.panel,
      onSurface: p.text,
      primary: dark ? const Color(0xFF9AA8FF) : const Color(0xFF4556CF),
      onPrimary: dark ? const Color(0xFF151C55) : Colors.white,
      primaryContainer: dark ? const Color(0xFF2E3570) : const Color(0xFFE3E6FC),
      onPrimaryContainer: dark ? const Color(0xFFDDE1FF) : const Color(0xFF1E2770),
      secondaryContainer: dark ? const Color(0xFF2A2F45) : const Color(0xFFE6E8F6),
      onSecondaryContainer: dark ? const Color(0xFFDDE1F6) : const Color(0xFF283062),
      outline: p.strongBorder,
      outlineVariant: p.border,
      error: p.danger,
      surfaceContainerLowest: p.panel,
      surfaceContainerLow: p.panel,
      surfaceContainer: p.panel,
      surfaceContainerHigh: p.panel,
      surfaceContainerHighest: p.panelAlt,
    );
    final base = ThemeData(colorScheme: scheme, useMaterial3: true, fontFamily: font, brightness: b);
    final t = base.textTheme;
    TextStyle? h(TextStyle? s, FontWeight w, double ls) =>
        s?.copyWith(fontWeight: w, letterSpacing: ls, color: p.text, fontFamily: font);
    final text = t.copyWith(
      displaySmall: h(t.displaySmall, FontWeight.w800, -0.8),
      headlineLarge: h(t.headlineLarge, FontWeight.w800, -0.6),
      headlineMedium: h(t.headlineMedium, FontWeight.w800, -0.4),
      headlineSmall: h(t.headlineSmall, FontWeight.w800, -0.4),
      titleLarge: h(t.titleLarge, FontWeight.w700, -0.2),
      titleMedium: h(t.titleMedium, FontWeight.w700, -0.1),
      titleSmall: h(t.titleSmall, FontWeight.w700, 0),
      bodyLarge: t.bodyLarge?.copyWith(color: p.body, letterSpacing: 0),
      bodyMedium: t.bodyMedium?.copyWith(color: p.body, letterSpacing: 0),
      bodySmall: t.bodySmall?.copyWith(color: p.muted, letterSpacing: 0),
      labelLarge: t.labelLarge?.copyWith(fontWeight: FontWeight.w700, letterSpacing: 0),
      labelMedium: t.labelMedium?.copyWith(fontWeight: FontWeight.w600, letterSpacing: 0.1),
      labelSmall: t.labelSmall?.copyWith(fontWeight: FontWeight.w700, letterSpacing: 0.6),
    );
    final r12 = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
    final r16 = RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));
    const buttonPad = EdgeInsets.symmetric(horizontal: 18, vertical: 12);
    final buttonText = text.labelLarge?.copyWith(fontSize: 14.5);
    OutlineInputBorder field(Color c, [double w = 1]) =>
        OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: c, width: w));

    return base.copyWith(
      textTheme: text,
      extensions: [p],
      scaffoldBackgroundColor: p.bg,
      canvasColor: p.panel,
      dividerColor: p.border,
      dividerTheme: DividerThemeData(color: p.border, thickness: 1, space: 1),
      iconTheme: IconThemeData(color: p.body),
      pageTransitionsTheme: const PageTransitionsTheme(builders: {
        TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
      }),
      appBarTheme: AppBarTheme(
        backgroundColor: p.bg,
        foregroundColor: p.text,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        iconTheme: IconThemeData(color: p.body),
        actionsIconTheme: IconThemeData(color: p.body),
        titleTextStyle: text.titleLarge?.copyWith(fontSize: 19),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: p.panel,
        surfaceTintColor: Colors.transparent,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18), side: BorderSide(color: p.border)),
      ),
      listTileTheme: ListTileThemeData(
        shape: r12,
        iconColor: p.body,
        textColor: p.text,
        subtitleTextStyle: text.bodySmall,
        titleTextStyle: text.bodyLarge?.copyWith(fontWeight: FontWeight.w600, color: p.text),
      ),
      popupMenuTheme: PopupMenuThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: p.border)),
        color: p.panel,
        surfaceTintColor: Colors.transparent,
        elevation: 6,
        shadowColor: p.shadow.withValues(alpha: 0.4),
        textStyle: text.bodyMedium?.copyWith(color: p.text, fontWeight: FontWeight.w500),
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(p.panel),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          shape: WidgetStatePropertyAll(r16),
          side: WidgetStatePropertyAll(BorderSide(color: p.border)),
          elevation: const WidgetStatePropertyAll(6),
          shadowColor: WidgetStatePropertyAll(p.shadow.withValues(alpha: 0.4)),
        ),
      ),
      dialogTheme: DialogThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
        backgroundColor: p.panel,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: text.titleLarge,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: p.panel,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        dragHandleColor: p.strongBorder,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      ),
      drawerTheme: DrawerThemeData(backgroundColor: p.panel, surfaceTintColor: Colors.transparent),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: dark ? p.panelAlt : const Color(0xFF22262F),
        contentTextStyle: text.bodyMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.w500),
        shape: r16,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
            color: dark ? const Color(0xFFE9EBF0) : const Color(0xFF22262F), borderRadius: BorderRadius.circular(8)),
        textStyle:
            TextStyle(fontFamily: font, fontSize: 12, fontWeight: FontWeight.w600, color: dark ? p.desk : Colors.white),
        waitDuration: const Duration(milliseconds: 450),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(padding: buttonPad, textStyle: buttonText, shape: r12),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
            padding: buttonPad,
            textStyle: buttonText,
            shape: r12,
            foregroundColor: p.text,
            side: BorderSide(color: p.strongBorder)),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(textStyle: buttonText, shape: r12),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          textStyle: text.labelMedium,
          side: BorderSide(color: p.border),
          selectedBackgroundColor: scheme.primaryContainer,
          selectedForegroundColor: scheme.onPrimaryContainer,
          foregroundColor: p.muted,
          visualDensity: VisualDensity.compact,
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: p.panelAlt,
        side: BorderSide(color: p.border),
        shape: r12,
        labelStyle: text.labelMedium?.copyWith(color: p.body),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.panel,
        hintStyle: TextStyle(color: p.faint),
        labelStyle: TextStyle(color: p.muted),
        border: field(p.border),
        enabledBorder: field(p.border),
        focusedBorder: field(scheme.primary, 2),
      ),
      sliderTheme: SliderThemeData(
        trackHeight: 4,
        inactiveTrackColor: p.border,
        thumbColor: scheme.primary,
        activeTrackColor: scheme.primary,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: scheme.primary, linearTrackColor: p.border),
      switchTheme: SwitchThemeData(
        trackOutlineColor: WidgetStatePropertyAll(p.border),
      ),
    );
  }
}

/// Rounded floating bar used for the editor's tools and page controls.
class FloatingBar extends StatelessWidget {
  const FloatingBar(
      {super.key, required this.child, this.padding = const EdgeInsets.symmetric(horizontal: 8, vertical: 4)});
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: p.panel,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: p.border),
        boxShadow: p.shadowFor(10),
      ),
      // Switching tools grows or shrinks the bar smoothly instead of jumping.
      child: AnimatedSize(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        alignment: Alignment.centerLeft,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// Opening a notebook: a quick fade with a slight zoom, like lifting the
/// cover, instead of a full-screen slide.
class NotebookRoute<T> extends PageRouteBuilder<T> {
  NotebookRoute({required WidgetBuilder builder})
      : super(
          transitionDuration: const Duration(milliseconds: 260),
          reverseTransitionDuration: const Duration(milliseconds: 200),
          pageBuilder: (context, _, __) => builder(context),
          transitionsBuilder: (context, a, _, child) {
            final t = CurvedAnimation(parent: a, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);
            return FadeTransition(
              opacity: t,
              child: ScaleTransition(scale: Tween(begin: 0.965, end: 1.0).animate(t), child: child),
            );
          },
        );
}

/// Fades and lifts its child in, [delay] after it first appears. Used for
/// staggered entrances in lists and grids.
class FadeIn extends StatelessWidget {
  const FadeIn({super.key, required this.child, this.delay = Duration.zero, this.offset = 14});
  final Widget child;
  final Duration delay;
  final double offset;

  @override
  Widget build(BuildContext context) {
    final total = delay + const Duration(milliseconds: 320);
    final start = total.inMilliseconds == 0 ? 0.0 : delay.inMilliseconds / total.inMilliseconds;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: total,
      curve: Interval(start, 1, curve: Curves.easeOutCubic),
      builder: (context, v, child) => Opacity(
        opacity: v,
        child: Transform.translate(offset: Offset(0, (1 - v) * offset), child: child),
      ),
      child: child,
    );
  }
}

/// Gives a tappable child a gentle press-down and hover lift.
class Pressable extends StatefulWidget {
  const Pressable({super.key, required this.child, this.scale = 0.97});
  final Widget child;
  final double scale;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Listener(
        onPointerDown: (_) => setState(() => _down = true),
        onPointerUp: (_) => setState(() => _down = false),
        onPointerCancel: (_) => setState(() => _down = false),
        child: AnimatedScale(
          scale: _down ? widget.scale : (_hover ? 1.02 : 1),
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          child: widget.child,
        ),
      ),
    );
  }
}
