import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

class RymeshTheme {
  static ThemeData get light => _make(Brightness.light);
  static ThemeData get dark => _make(Brightness.dark);
  static const cardRadius = 16.0;
  static const bubbleRadius = 18.0;
  static const composerRadius = 22.0;
  static const groupRadius = 14.0;
  static const motion = Duration(milliseconds: 200);

  static Color outgoing(ColorScheme colors) =>
      colors.brightness == Brightness.dark
      ? const Color(0xfff4f4f3)
      : const Color(0xff1d1d1e);

  static Color onOutgoing(ColorScheme colors) =>
      colors.brightness == Brightness.dark
      ? const Color(0xff151515)
      : Colors.white;

  /// Soft tint of the user's own bubble (the accent-soft slot of the reference palette).
  static Color userBubble(ColorScheme colors) =>
      colors.brightness == Brightness.dark
      ? const Color(0xff1f2c4a)
      : const Color(0xffe3ebff);

  static const warning = Color(0xffd9791c);
  static const success = Color(0xff178a6a);

  static bool _dark(BuildContext c) =>
      Theme.of(c).brightness == Brightness.dark;

  /// Chat canvas: a faint lavender-blue wash.
  static List<Color> chatGradient(BuildContext c) => _dark(c)
      ? const [Color(0xff15171f), Color(0xff191720)]
      : const [Color(0xffe8ecfb), Color(0xfff3eefb)];
  static Color chatBubble(BuildContext c) =>
      _dark(c) ? const Color(0xff262830) : Colors.white;
  static Color chatDoodle(BuildContext c) =>
      _dark(c) ? const Color(0x0dffffff) : const Color(0x14586bb8);
  static Color userSolid(BuildContext c) =>
      _dark(c) ? const Color(0xff3b64d8) : const Color(0xff3d6bf0);
  static const status = Color(0xff3d6bf0);

  /// Round agent avatar: the real brand mark for Claude and Codex (Simple
  /// Icons, CC0), a soft tinted glyph for any other agent.
  static Widget agentGlyph(
    BuildContext context,
    String agent, {
    double size = 48,
  }) {
    final colors = Theme.of(context).colorScheme;
    final dark = _dark(context);
    Widget disc(Color fill, Widget child) => Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: fill,
        border: Border.all(color: colors.outline, width: .5),
      ),
      child: child,
    );
    Widget mark(String file, Color color) => SvgPicture.asset(
      'assets/agents/$file.svg',
      width: size * .52,
      height: size * .52,
      colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
    );
    switch (agent) {
      case 'claude':
        return disc(
          dark ? const Color(0xff3a2a22) : const Color(0xfffbeee8),
          mark('claude', const Color(0xffd97757)),
        );
      case 'codex':
        return Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: colors.outline, width: .5),
          ),
          clipBehavior: Clip.antiAlias,
          child: Image.asset(
            'assets/agents/codex.png',
            fit: BoxFit.cover,
            filterQuality: FilterQuality.medium,
          ),
        );
    }
    final tint = switch (agent) {
      'hermes' => const Color(0xffd6477d),
      _ => colors.onSurfaceVariant,
    };
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: colors.outline, width: .5),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            tint.withValues(alpha: dark ? .30 : .10),
            tint.withValues(alpha: dark ? .12 : .28),
          ],
        ),
      ),
      child: Icon(
        agent == 'hermes' ? Icons.flight_outlined : Icons.smart_toy_outlined,
        color: tint,
        size: size * .46,
      ),
    );
  }

  static ThemeData _make(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final surface = dark ? const Color(0xff19191a) : Colors.white;
    final grouped = dark ? const Color(0xff111112) : const Color(0xfff4f4f3);
    final control = dark ? const Color(0xff29292b) : const Color(0xfff2f2f1);
    final floating = dark ? const Color(0xff252526) : Colors.white;
    final text = dark ? const Color(0xfff7f7f6) : const Color(0xff171718);
    final muted = dark ? const Color(0xffb1b1b4) : const Color(0xff616164);
    final line = dark ? const Color(0xff39393b) : const Color(0xffdededd);
    final scheme = ColorScheme(
      brightness: brightness,
      primary: text,
      onPrimary: grouped,
      secondary: muted,
      onSecondary: surface,
      secondaryContainer: control,
      onSecondaryContainer: text,
      error: dark ? const Color(0xffe06060) : const Color(0xffd64545),
      onError: surface,
      surface: surface,
      onSurface: text,
      onSurfaceVariant: muted,
      surfaceContainerLowest: grouped,
      surfaceContainerLow: floating,
      surfaceContainer: control,
      surfaceContainerHigh: control,
      surfaceContainerHighest: control,
      outline: line,
      outlineVariant: line,
    );
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(cardRadius),
      side: BorderSide(color: line, width: .5),
    );
    final field = OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: line, width: .5),
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: surface,
      dividerColor: line,
      appBarTheme: AppBarTheme(
        backgroundColor: surface,
        foregroundColor: text,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        toolbarHeight: 60,
        titleSpacing: 0,
        leadingWidth: 56,
        titleTextStyle: TextStyle(
          color: text,
          fontSize: 17,
          height: 24 / 17,
          fontWeight: FontWeight.w600,
        ),
        systemOverlayStyle: SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarContrastEnforced: false,
          statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
          systemNavigationBarIconBrightness: dark
              ? Brightness.light
              : Brightness.dark,
        ),
      ),
      textTheme: const TextTheme(
        headlineMedium: TextStyle(
          fontSize: 28,
          height: 38 / 28,
          fontWeight: FontWeight.w600,
        ),
        titleLarge: TextStyle(
          fontSize: 20,
          height: 26 / 20,
          fontWeight: FontWeight.w600,
        ),
        titleMedium: TextStyle(
          fontSize: 17,
          height: 24 / 17,
          fontWeight: FontWeight.w600,
        ),
        bodyLarge: TextStyle(fontSize: 17, height: 24 / 17),
        bodyMedium: TextStyle(fontSize: 15, height: 20 / 15),
        bodySmall: TextStyle(fontSize: 13, height: 18 / 13),
        labelMedium: TextStyle(
          fontSize: 13,
          height: 18 / 13,
          fontWeight: FontWeight.w600,
        ),
        labelSmall: TextStyle(fontSize: 12, height: 16 / 12),
      ),
      iconTheme: IconThemeData(color: muted, size: 20),
      listTileTheme: ListTileThemeData(
        iconColor: muted,
        subtitleTextStyle: TextStyle(
          color: muted,
          fontSize: 13,
          height: 18 / 13,
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      ),
      cardTheme: CardThemeData(
        color: dark ? floating : floating,
        elevation: 0,
        margin: const EdgeInsets.symmetric(vertical: 6),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(groupRadius),
          side: BorderSide(color: line, width: .5),
        ),
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(floating),
          elevation: WidgetStatePropertyAll(dark ? 0 : 3),
          shape: WidgetStatePropertyAll(shape),
          padding: const WidgetStatePropertyAll(EdgeInsets.all(4)),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: floating,
        elevation: dark ? 0 : 3,
        shape: shape,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: floating,
        modalBackgroundColor: floating,
        modalBarrierColor: const Color(0x66000000),
        showDragHandle: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: floating,
        elevation: dark ? 0 : 5,
        shape: shape.copyWith(borderRadius: BorderRadius.circular(22)),
      ),
      expansionTileTheme: ExpansionTileThemeData(
        shape: const Border(),
        collapsedShape: const Border(),
        iconColor: muted,
        collapsedIconColor: muted,
        expansionAnimationStyle: const AnimationStyle(
          duration: motion,
          curve: Curves.easeOut,
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: control,
        side: BorderSide(color: line, width: .5),
        shape: const StadiumBorder(),
        labelStyle: TextStyle(color: muted, fontSize: 13),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          side: BorderSide(color: line, width: .5),
          shape: const StadiumBorder(),
          minimumSize: const Size(0, 40),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: const StadiumBorder(),
          minimumSize: const Size(0, 40),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          shape: const StadiumBorder(),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),
      dividerTheme: DividerThemeData(color: line, thickness: .5, space: .5),
      switchTheme: SwitchThemeData(
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? text : control,
        ),
        thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? surface : muted,
        ),
        trackOutlineColor: WidgetStatePropertyAll(line),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: control,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 12,
        ),
        border: field,
        enabledBorder: field,
        focusedBorder: field.copyWith(borderSide: BorderSide(color: muted)),
      ),
    );
  }
}
