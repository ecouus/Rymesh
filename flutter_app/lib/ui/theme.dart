import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

class RymeshTheme {
  static ThemeData get light => _make(Brightness.light);
  static ThemeData get dark => _make(Brightness.dark);
  static const cardRadius = 16.0;
  static const bubbleRadius = 18.0;
  static const composerRadius = 22.0;
  static const groupRadius = 20.0;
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

  /// Round agent avatar calibrated to Clawket's optical PlatformDisc formula:
  /// tile artwork overscans (1.02 / fill) so its tile fills the circle edge to
  /// edge without showing corners; bare marks span 54% of the diameter.
  static Widget agentGlyph(
    BuildContext context,
    String agent, {
    double size = 56,
  }) {
    final colors = Theme.of(context).colorScheme;
    final dark = _dark(context);
    final discGround = dark ? const Color(0xff262830) : Colors.white;
    Widget photoDisc(
      String asset, {
      Color? bg,
      double boxRatio = 1.0,
      bool border = true,
    }) => Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: bg ?? discGround,
        border: border
            ? Border.all(
                color: colors.outline.withValues(alpha: dark ? 0.5 : 0.75),
                width: 0.5,
              )
            : null,
      ),
      clipBehavior: Clip.antiAlias,
      child: Center(
        child: OverflowBox(
          maxWidth: size * boxRatio,
          maxHeight: size * boxRatio,
          child: SizedBox(
            width: size * boxRatio,
            height: size * boxRatio,
            child: Image.asset(
              asset,
              fit: BoxFit.contain,
              filterQuality: FilterQuality.high,
              isAntiAlias: true,
              errorBuilder: (_, _, _) => Icon(
                Icons.smart_toy_outlined,
                size: size * .48,
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    );
    switch (agent) {
      case 'claude':
        // Bare mark (fill=0.85): 0.54 / 0.85 = 0.635
        return photoDisc(
          'assets/agents/claude.png',
          bg: discGround,
          boxRatio: 0.635,
        );
      case 'codex':
        // Tile artwork (fill=0.81): 1.02 / 0.81 = 1.26 (fills circle edge-to-edge)
        return photoDisc(
          'assets/agents/codex.png',
          bg: Colors.white,
          boxRatio: 1.26,
          border: false,
        );
      case 'hermes':
        // Tile artwork (fill=0.79): 1.02 / 0.79 = 1.29
        return photoDisc(
          'assets/agents/hermes.png',
          bg: Colors.white,
          boxRatio: 1.29,
          border: false,
        );
      case 'pi':
        // Bare mark (fill=0.59, optical=0.92): (0.54 * 0.92) / 0.59 = 0.842
        return photoDisc(
          'assets/agents/pi.png',
          bg: discGround,
          boxRatio: 0.842,
        );
      case 'dsh':
        // Tile artwork (fill=0.93): 1.02 / 0.93 = 1.10
        return photoDisc(
          'assets/agents/dsh.png',
          bg: Colors.white,
          boxRatio: 1.10,
          border: false,
        );
      case 'agy':
        // Bare mark (fill=0.80): 0.54 / 0.80 = 0.675
        return photoDisc(
          'assets/agents/agy.png',
          bg: discGround,
          boxRatio: 0.675,
        );
    }
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: colors.outline, width: .5),
        color: colors.surfaceContainerHigh,
      ),
      child: Icon(
        Icons.smart_toy_outlined,
        color: colors.onSurfaceVariant,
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
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: _SlidePageTransitionsBuilder(),
          TargetPlatform.iOS: _SlidePageTransitionsBuilder(),
          TargetPlatform.macOS: _SlidePageTransitionsBuilder(),
        },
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

class _SlidePageTransitionsBuilder extends PageTransitionsBuilder {
  const _SlidePageTransitionsBuilder();

  static final _primaryTween = Tween<Offset>(
    begin: const Offset(1, 0),
    end: Offset.zero,
  );
  static final _secondaryTween = Tween<Offset>(
    begin: Offset.zero,
    end: const Offset(-0.28, 0),
  );

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final primary = CurvedAnimation(
      parent: animation,
      curve: Curves.fastEaseInToSlowEaseOut,
      reverseCurve: Curves.fastEaseInToSlowEaseOut.flipped,
    );
    final secondary = CurvedAnimation(
      parent: secondaryAnimation,
      curve: Curves.fastEaseInToSlowEaseOut,
      reverseCurve: Curves.fastEaseInToSlowEaseOut.flipped,
    );
    return SlideTransition(
      position: secondary.drive(_secondaryTween),
      child: SlideTransition(
        position: primary.drive(_primaryTween),
        child: child,
      ),
    );
  }
}
