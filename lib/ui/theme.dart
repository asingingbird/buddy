import 'package:cupertino_ui/cupertino_ui.dart'
    show
        CupertinoFullscreenDialogTransition,
        CupertinoPageTransition,
        CupertinoPageTransitionsBuilder,
        CupertinoRouteTransitionMixin;
import 'package:material_ui/material_ui.dart';

import 'app_font.dart';
import 'tokens.dart';

abstract final class AppTheme {
  // Keep the existing temperature handle as the one app-wide slider geometry.
  static const sliderTheme = SliderThemeData(
    trackHeight: 4,
    trackShape: RoundedRectSliderTrackShape(),
    thumbShape: RoundSliderThumbShape(enabledThumbRadius: 10),
    overlayShape: RoundSliderOverlayShape(overlayRadius: 16),
  );

  /// [font] draws every text role (Settings → General → Font), the system
  /// CJK list after it ([AppFont.fallback]).
  static ThemeData light({
    double themeSize = 14,
    AppFont font = AppFont.system,
  }) => _build(Brightness.light, themeSize, font);
  static ThemeData dark({
    double themeSize = 14,
    AppFont font = AppFont.system,
  }) => _build(Brightness.dark, themeSize, font);

  static ThemeData _build(
    Brightness brightness,
    double themeSize,
    AppFont font,
  ) {
    final baseScheme = ColorScheme.fromSeed(
      seedColor: AppColors.seed,
      brightness: brightness,
      surface: AppColors.canvas(brightness),
    );
    final accent = AppColors.accent(brightness);
    final scheme = baseScheme.copyWith(
      primary: accent,
      onPrimary: AppColors.filledForeground(brightness),
      primaryContainer: accent.withValues(alpha: 0.15),
      onPrimaryContainer: AppColors.ink(brightness),
      onSurfaceVariant: AppColors.secondaryText(brightness),
      outlineVariant: AppColors.hairline(brightness),
      error: AppColors.error(brightness),
      onError: AppColors.filledForeground(brightness),
    );
    // One base size drives every text role. Launcher labels opt out locally.
    final ink = AppColors.ink(brightness);
    final fallback = font.fallback;
    TextStyle role(double factor, FontWeight w) => TextStyle(
      fontSize: themeSize * factor,
      fontWeight: w,
      color: ink,
      fontFamily: font.family,
      fontFamilyFallback: fallback,
    );
    final textTheme = TextTheme(
      displayLarge: role(1.4, FontWeight.w600),
      displayMedium: role(1.35, FontWeight.w600),
      displaySmall: role(1.3, FontWeight.w600),
      headlineLarge: role(1.3, FontWeight.w600),
      headlineMedium: role(1.2, FontWeight.w600),
      headlineSmall: role(1.15, FontWeight.w600),
      titleLarge: role(1.1, FontWeight.w600),
      titleMedium: role(1.0, FontWeight.w600),
      titleSmall: role(1.0, FontWeight.w500),
      bodyLarge: role(1.0, FontWeight.w400),
      bodyMedium: role(1.0, FontWeight.w400),
      bodySmall: role(0.9, FontWeight.w400),
      labelLarge: role(1.0, FontWeight.w500),
      labelMedium: role(0.95, FontWeight.w500),
      labelSmall: role(0.85, FontWeight.w500),
    );
    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      // The chosen font for the text themes Buddy doesn't build itself
      // (primaryTextTheme); null keeps the platform's.
      fontFamily: font.family,
      // Padded targets add invisible hit space, not larger painted controls.
      visualDensity: VisualDensity.standard,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      sliderTheme: sliderTheme,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: _VisiblePredictiveBackTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.macOS: _MacPageTransitionsBuilder(),
          TargetPlatform.linux: ZoomPageTransitionsBuilder(),
          TargetPlatform.windows: ZoomPageTransitionsBuilder(),
        },
      ),
      textTheme: textTheme,
      iconTheme: IconThemeData(size: 24, color: scheme.onSurfaceVariant),
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(AppRadius.sm)),
        ),
      ),
      scaffoldBackgroundColor: AppColors.canvas(brightness),
      appBarTheme: AppBarTheme(
        centerTitle: true,
        titleTextStyle: textTheme.titleMedium,
        backgroundColor: AppColors.canvas(brightness),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      navigationBarTheme: NavigationBarThemeData(
        labelTextStyle: WidgetStateProperty.all(textTheme.labelSmall),
      ),
      cardTheme: const CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(AppRadius.md)),
        ),
      ),
      // Panels raised over content share a 16px corner radius; Material's 28px
      // default reads too round against the app's cards and controls. Setting
      // it here keeps every panel consistent instead of per-call-site.
      dialogTheme: DialogThemeData(
        backgroundColor: brightness == Brightness.light
            ? AppColors.canvas(brightness)
            : AppColors.surface(brightness),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(16)),
        ),
      ),
      // TOP corners only: a bottom sheet is flush against the screen edge, so
      // rounding its bottom would leave visible notches there.
      bottomSheetTheme: const BottomSheetThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        ),
      ),
      // Tooltips share the app text scale rather than Flutter's fixed default,
      // on the inverse surface so the ink stays readable in both themes.
      tooltipTheme: TooltipThemeData(
        textStyle: textTheme.bodySmall?.copyWith(
          color: scheme.onInverseSurface,
        ),
        decoration: BoxDecoration(
          color: scheme.inverseSurface,
          borderRadius: BorderRadius.circular(AppRadius.xs),
        ),
      ),
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: 0,
        ),
        // The compact branch is reached whenever a subtitle wraps to two
        // lines, not only when text outgrows the fixed height. It sizes the
        // tile as text plus this padding; MinRowHeight centres library and
        // Settings tiles in a 72 px slot (FilledMinRow on Settings' list and
        // in About's cards, its highlight filling the slot). Unwrapped tiles
        // keep their fixed height.
        minVerticalPadding: AppSpacing.sm,
        // Rounded hover/selection highlight (instead of a full-bleed rectangle)
        // so list rows — including the capability checkboxes in the model
        // dialogs — read as rounded pills.
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(AppRadius.md)),
        ),
        titleTextStyle: textTheme.bodyLarge,
        subtitleTextStyle: textTheme.bodySmall?.copyWith(
          color: AppColors.secondaryText(brightness),
        ),
      ),
      // Menus float over the canvas; dark menus need a visibly raised surface.
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(
            brightness == Brightness.dark
                ? scheme.surfaceContainerHigh
                : scheme.surface,
          ),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          // The Language list's 10 px panel (`MenuPickerField`), its items
          // (menuButtonTheme) inset 4 px so their 10 px highlights sit
          // inside it (owner, 2026-11-15, R4 A; 10 px, owner, 2026-11-19,
          // MENU-2 A). A menu that sets its own shape keeps it.
          shape: const WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(AppRadius.sm)),
            ),
          ),
          padding: const WidgetStatePropertyAll(EdgeInsets.all(AppSpacing.xs)),
          // The dropdowns' lift, as `MenuPickerField`'s open list (owner,
          // 2026-11-16, UNC-349 A). The options panels keep their own 0.
          elevation: const WidgetStatePropertyAll(8),
        ),
      ),
      // Rounded dropdown menu + rounded highlight on its options, matching the
      // rest of the controls.
      dropdownMenuTheme: DropdownMenuThemeData(
        menuStyle: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(
            brightness == Brightness.dark
                ? scheme.surfaceContainerHigh
                : scheme.surface,
          ),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(AppRadius.md)),
            ),
          ),
        ),
      ),
      // The Language list's 10 px row highlight (owner, 2026-11-19, MENU-2 A).
      menuButtonTheme: MenuButtonThemeData(
        style: MenuItemButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(AppRadius.sm)),
          ),
        ),
      ),
      // A compact highlight that just holds the icon; the 48 px tap target is
      // unchanged, so buttons keep their spacing and accessibility.
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size.square(kIconButtonHighlight),
          padding: const EdgeInsets.all((kIconButtonHighlight - 24) / 2),
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.padded,
          shape: const CircleBorder(),
        ),
      ),
      // AppSwitch owns the invisible 48px target around this compact visual.
      switchTheme: SwitchThemeData(
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        thumbColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? scheme.onPrimary : null,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? accent : null,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: accent,
          // Keep token blue; dark-mode labels and icons need black for AA.
          foregroundColor: scheme.onPrimary,
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.padded,
          textStyle: textTheme.labelMedium,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
        ),
      ),
      // Every tab row highlights the selected tab with a rounded-rect fill
      // instead of Material's underline, so a new TabBar matches the rest
      // without restating the style. A call site only sets its layout
      // (padding, tab height). The radius is the controls radius, as on
      // segmented buttons: at the card radius a 32px tab became a capsule
      // while a 38px one stayed a rounded rect.
      tabBarTheme: TabBarThemeData(
        indicatorSize: TabBarIndicatorSize.tab,
        dividerColor: Colors.transparent,
        splashBorderRadius: BorderRadius.circular(AppRadius.sm),
        overlayColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.hovered) ||
                  states.contains(WidgetState.pressed) ||
                  states.contains(WidgetState.focused)
              ? ink.withValues(alpha: 0.06)
              : null,
        ),
        indicator: BoxDecoration(
          color: AppColors.accent(brightness).withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(AppRadius.sm),
        ),
        labelColor: ink,
        unselectedLabelColor: AppColors.secondaryText(brightness),
      ),
      dividerTheme: DividerThemeData(
        color: AppColors.hairline(brightness),
        thickness: 1,
        space: 1,
      ),
      // Android's 4 px scroll thumb is square by default; 8 px (the desktop
      // default) makes it a pill there and changes nothing elsewhere (R9).
      scrollbarTheme: const ScrollbarThemeData(
        radius: Radius.circular(AppRadius.xs),
      ),
    );
  }
}

/// macOS: Cupertino's slide without its back-swipe detector. A mouse drag
/// from a pushed page's left edge pulled the page away and closed it, where
/// on a computer content drags never act as an edge-back gesture; the slide
/// itself stays (owner, 2026-11-27, APP-32.4 B). A full-screen dialog keeps
/// Cupertino's rise from the bottom, which has no swipe.
class _MacPageTransitionsBuilder extends PageTransitionsBuilder {
  const _MacPageTransitionsBuilder();

  @override
  Duration get transitionDuration =>
      CupertinoRouteTransitionMixin.kTransitionDuration;

  @override
  DelegatedTransitionBuilder? get delegatedTransition =>
      CupertinoPageTransition.delegatedTransition;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => route.fullscreenDialog
      ? CupertinoFullscreenDialogTransition(
          primaryRouteAnimation: animation,
          secondaryRouteAnimation: secondaryAnimation,
          linearTransition: false,
          child: child,
        )
      : CupertinoPageTransition(
          primaryRouteAnimation: animation,
          secondaryRouteAnimation: secondaryAnimation,
          linearTransition: false,
          child: child,
        );
}

/// Retained offstage navigators must not subscribe to the visible tab's Back.
/// Otherwise Android's own transition, its length too: a page opens and
/// closes in its 450 ms, not the 300 ms of a builder that doesn't say
/// (owner, 2026-11-28, REG-315.6 A).
class _VisiblePredictiveBackTransitionsBuilder extends PageTransitionsBuilder {
  const _VisiblePredictiveBackTransitionsBuilder();

  static const _android = PredictiveBackPageTransitionsBuilder();

  @override
  Duration get transitionDuration => _android.transitionDuration;

  @override
  Duration get reverseTransitionDuration => _android.reverseTransitionDuration;

  @override
  DelegatedTransitionBuilder? get delegatedTransition =>
      _android.delegatedTransition;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => PopScope<T>(
    canPop: TickerMode.valuesOf(context).enabled,
    child: _android.buildTransitions(
      route,
      context,
      animation,
      secondaryAnimation,
      child,
    ),
  );
}
