import 'package:flutter/material.dart';

/// ============================================================================
/// AppThemeVariant
/// ============================================================================
/// Defines the two visual design systems ("skins") supported by MultiDO:
/// 1. [obsidianPulse] — Technical, terminal-inspired aesthetic with sharp
///    hairline borders, square-ish corners, deep matrix greens, and JetBrains
///    Mono typography for all text and numbers.
/// 2. [obsidianApplePrecision] — Fluid, Cupertino/Material-inspired aesthetic
///    with softer rounded corners, subtle surface contrast, mint/teal accents,
///    and Inter typography.
///
/// Used by:
/// - `theme_controller.dart` (`AppPrefsState.variant`, `PrefsController.setVariant`)
/// - `app_theme.dart` (`AppTheme.build`)
/// - `settings_screen.dart` (theme variant picker UI)
enum AppThemeVariant {
  /// Technical terminal-style theme using JetBrains Mono and sharp radii.
  obsidianPulse('Obsidian Pulse', 'Technical · Monospaced'),

  /// Fluid precision theme using Inter and softer, rounded radii.
  obsidianApplePrecision('Obsidian Apple Precision', 'Fluid · Glass');

  const AppThemeVariant(this.label, this.subtitle);

  /// Human-readable name displayed in Settings and theme selectors.
  final String label;

  /// Short descriptor shown beneath [label] in Settings cards.
  final String subtitle;
}

/// ============================================================================
/// AppPalette (ThemeExtension)
/// ============================================================================
/// Stores all custom design tokens (colors, border radii, typography hints,
/// and surface behavior flags) that do not map cleanly to Flutter's built-in
/// Material [ColorScheme].
///
/// Access anywhere inside a widget tree with:
/// ```dart
/// final p = context.palette;
/// ```
///
/// Also passed directly into [AppDecor] (`app_theme.dart`) to keep card and
/// modal sheet styling consistent across both themes and light/dark modes.
@immutable
class AppPalette extends ThemeExtension<AppPalette> {
  const AppPalette({
    required this.variant,
    this.isDark = true,
    required this.base,
    required this.surface1,
    required this.surface2,
    required this.surface3,
    required this.border,
    required this.accent,
    required this.onAccent,
    required this.accentGlow,
    required this.warning,
    required this.warningBg,
    required this.warningBorder,
    required this.textPrimary,
    required this.textMuted,
    required this.cardRadius,
    required this.controlRadius,
    required this.sheetRadius,
    required this.pillRadius,
    required this.checkboxRadius,
    required this.checkboxIsCircle,
    required this.usesGlass,
    required this.fontFamily,
    required this.monoNumerics,
  });

  /// Active visual theme variant ([obsidianPulse] or [obsidianApplePrecision]).
  final AppThemeVariant variant;

  /// `true` for dark palettes, `false` for light palettes.
  /// Used throughout `app_theme.dart` and widgets to pick dark vs. light
  /// shadows, gradients, overlays, and contrast foregrounds.
  final bool isDark;

  /// Scaffold / page canvas background color.
  /// Used by: `AppTheme._base` (`scaffoldBackgroundColor`, `canvasColor`,
  /// semi-transparent `AppBarTheme`, `NavigationBarTheme`), `AppDecor.card`
  /// when `dimmed: true`, and screen backgrounds across `today_screen.dart`,
  /// `workspace_screen.dart`, `focus_screen.dart`, `analytics_screen.dart`,
  /// `settings_screen.dart`, and `login_screen.dart`.
  final Color base;

  /// Primary elevated surface color for cards, list rows, and input fields.
  /// Used by: `AppTheme._base` (`cardTheme`, `inputDecorationTheme`),
  /// `AppDecor.card`, `task_row.dart`, `group_task_row.dart`, `async_states.dart`
  /// (shimmer base), and `login_screen.dart`.
  final Color surface1;

  /// Secondary elevated surface color for modals, bottom sheets, dialogs,
  /// and swipe action backgrounds.
  /// Used by: `AppTheme._base` (`bottomSheetTheme`, `dialogTheme`),
  /// `AppDecor.sheet`, and editor/member sheets.
  final Color surface2;

  /// Tertiary elevated surface color for snackbars, unselected switch tracks,
  /// shimmer highlights, and subtle interactive chips.
  /// Used by: `AppTheme._base` (`switchTheme.trackColor`, `snackBarTheme`),
  /// and `async_states.dart`.
  final Color surface3;

  /// Hairline divider and outline border color for cards, inputs, dialogs,
  /// sheets, and horizontal rules.
  /// Used by: `AppTheme._base` (`dividerTheme`, `cardShape`, `inputBorder`,
  /// `outlinedButtonTheme`, `dialogTheme`), `AppDecor.card`, and `AppDecor.sheet`.
  final Color border;

  /// Primary brand / interactive highlight color (neon green in Pulse Dark,
  /// forest green in Pulse Light, mint teal in Apple Dark, deep teal in Apple Light).
  /// Used by: focused input borders, `FilledButton`, `TextButton`, `FAB`,
  /// active `Switch` track, active `NavigationBar` icon/label, progress bars,
  /// `Role.owner` badge in `members_sheet.dart`, glowing card borders in
  /// `AppDecor.card`, and primary CTAs across all screens.
  final Color accent;

  /// High-contrast foreground color rendered on top of [accent] fills.
  /// Used by: `FilledButton`, `FAB`, active `Switch` thumb, and Cupertino
  /// primary contrasting color in `AppTheme._base`.
  final Color onAccent;

  /// Low-opacity translucent version of [accent] used for subtle glow halos,
  /// focus rings, and soft tinted highlights behind accent icons/chips.
  final Color accentGlow;

  /// Warning / destructive / error accent color (amber in Pulse, soft coral
  /// or crimson in Apple).
  /// Used by: `inputDecorationTheme.errorBorder`, destructive SnackBars in
  /// `invitations_inbox_screen.dart` and `group_workspace_screen.dart`, and
  /// medium priority badges in `priority_badge.dart` (when terminal theme).
  final Color warning;

  /// Translucent or deep container background paired with [warning] text/icons.
  /// Used for warning banners, destructive pills, and error callouts.
  final Color warningBg;

  /// Border color paired with [warningBg] to outline warning/error containers.
  final Color warningBorder;

  /// Primary body and headline text/icon color with highest contrast on [base]
  /// and [surface1].
  /// Used by: `AppTheme._pulse`/`_apple` typography, `AppBarTheme`,
  /// `iconTheme`, `outlinedButtonTheme`, and `snackBarTheme`.
  final Color textPrimary;

  /// Secondary / subdued text and icon color for timestamps, subtitles, hints,
  /// inactive navigation items, and `Role.member` badges (`members_sheet.dart`).
  /// Used by: `bodySmall`, `inputDecorationTheme.hintStyle`, inactive
  /// `Switch` thumb, inactive `NavigationBar` items, and `analytics_screen.dart`.
  final Color textMuted;

  /// Corner radius (logical pixels) for cards (`AppDecor.card`, `cardTheme`).
  final double cardRadius;

  /// Corner radius for controls such as buttons, text inputs, and snackbars.
  final double controlRadius;

  /// Top corner radius for bottom sheets (`bottomSheetTheme`, `AppDecor.sheet`).
  final double sheetRadius;

  /// Corner radius for pill badges and fully rounded chips.
  final double pillRadius;

  /// Corner radius for task completion checkboxes (square in Pulse, circular in Apple).
  final double checkboxRadius;

  /// If `true`, checkboxes render as circles; if `false`, rounded squares.
  final bool checkboxIsCircle;

  /// Flag enabling translucent/glass-style fills, rims, and drop shadows on
  /// buttons, dialogs, sheets, and inputs in `app_theme.dart` and widgets.
  final bool usesGlass;

  /// Primary font family name (`JetBrains Mono` for Pulse, `Inter` for Apple).
  final String? fontFamily;

  /// When `true`, numeric labels (timers, stats, dates) use monospaced glyphs
  /// so digits align cleanly without jitter during countdowns.
  final bool monoNumerics;

  /// Convenience getter: `true` when the active theme is [AppThemeVariant.obsidianPulse].
  /// Used in `task_row.dart`, `group_task_row.dart`, `confirm_dialog.dart`,
  /// `priority_badge.dart`, `settings_screen.dart`, and `AppDecor.card`.
  bool get isTerminal => variant == AppThemeVariant.obsidianPulse;

  // ── Obsidian Pulse Dark (Terminal, hairline borders, deep matrix green)
  // Default dark palette for the technical terminal aesthetic.
  static const pulse = AppPalette(
    variant: AppThemeVariant.obsidianPulse,
    isDark: true,
    base: Color(0xFF0D150E), // Deep obsidian green-black scaffold background
    surface1: Color(0xFF151E16), // Slightly lifted dark green for cards/rows
    surface2: Color(0xFF19221A), // Modal sheets, dialogs, swipe backdrops
    surface3: Color(0xFF232C24), // Snackbars, inactive tracks, raised chips
    border: Color(0xFF3B4A3E), // Muted olive-gray hairline border
    accent: Color(0xFF0CED84), // Neon matrix green primary interactive accent
    onAccent: Color(0xFF00391B), // Deep forest green text/icons on neon green
    accentGlow: Color(0x1F0CED84), // rgba(12,237,132,0.12) soft neon halo
    warning: Color(0xFFFFDD78), // Warm terminal amber for warnings/medium priority
    warningBg: Color(0x1FFFDD78), // 12% amber tint for warning backgrounds
    warningBorder: Color(0xFFFFDD78), // Solid amber outline for warning callouts
    textPrimary: Color(0xFFDBE5D9), // Soft off-white sage for readable dark-mode text
    textMuted: Color(0xFF849586), // Desaturated sage-gray for secondary text/hints
    cardRadius: 4, // Crisp terminal card corners
    controlRadius: 4, // Crisp button/input corners
    sheetRadius: 8, // Slightly softer bottom sheet top corners
    pillRadius: 4, // Boxy terminal-style pills
    checkboxRadius: 2, // Near-square checkboxes
    checkboxIsCircle: false,
    usesGlass: false,
    fontFamily: 'JetBrains Mono',
    monoNumerics: true,
  );

  // ── Obsidian Pulse Light (Technical light terminal paper)
  // Light-mode counterpart to [pulse] preserving monospace + sharp corners.
  static const pulseLight = AppPalette(
    variant: AppThemeVariant.obsidianPulse,
    isDark: false,
    base: Color(0xFFF2F5F2), // Soft sage-tinted paper canvas background
    surface1: Color(0xFFFFFFFF), // Pure white card/row surface
    surface2: Color(0xFFFAFCFA), // Off-white modal/sheet surface
    surface3: Color(0xFFE5EBE5), // Light sage-gray for snackbars/tracks
    border: Color(0xFFC7D3C7), // Crisp light sage hairline border
    accent: Color(0xFF008744), // Accessible deep emerald green accent
    onAccent: Color(0xFFFFFFFF), // Pure white foreground on emerald accent
    accentGlow: Color(0x20008744), // 12.5% emerald tint for subtle glows
    warning: Color(0xFFB45309), // High-contrast burnt amber warning text/icon
    warningBg: Color(0x1AB45309), // 10% amber wash for warning containers
    warningBorder: Color(0x40B45309), // 25% amber border for warning containers
    textPrimary: Color(0xFF151E16), // Near-black forest ink for primary text
    textMuted: Color(0xFF526354), // Muted slate-green for secondary labels
    cardRadius: 4,
    controlRadius: 4,
    sheetRadius: 8,
    pillRadius: 4,
    checkboxRadius: 2,
    checkboxIsCircle: false,
    usesGlass: false,
    fontFamily: 'JetBrains Mono',
    monoNumerics: true,
  );

  // ── Obsidian Apple Precision Dark (Exact Pulse / Cupertino dark tokens)
  // Default app palette: true black OLED canvas with calm mint-teal accents.
  static const apple = AppPalette(
    variant: AppThemeVariant.obsidianApplePrecision,
    isDark: true,
    base: Color(0xFF000000), // True black OLED background / scaffold surface
    surface1: Color(0xFF0B0E0F), // surface-container-low for cards and inputs
    surface2: Color(0xFF121718), // surface-container for sheets and dialogs
    surface3: Color(0xFF1A2122), // surface-container-high for snackbars/tracks
    border: Color(0xFF26302F), // outline-variant subtle teal-gray border
    accent: Color(0xFFBAF6ED), // Soft mint-cyan primary accent
    onAccent: Color(0xFF003733), // Deep teal text/icon contrast on mint accent
    accentGlow: Color(0x1FBAF6ED), // 12% mint glow for active indicators
    warning: Color(0xFFFFB4AB), // Soft coral error/destructive color
    warningBg: Color(0xFF93000A), // Deep crimson error-container background
    warningBorder: Color(0x40FFB4AB), // 25% coral outline for error containers
    textPrimary: Color(0xFFDCE4E6), // Cool off-white on-surface primary text
    textMuted: Color(0xFFBFC8C6), // Cool muted gray-teal secondary text
    cardRadius: 16, // Rounded modern card corners (lg)
    controlRadius: 10, // Standard button/input radius (DEFAULT)
    sheetRadius: 24, // Generous bottom sheet radius (xl)
    pillRadius: 999, // Fully rounded capsule pills (full)
    checkboxRadius: 10, // Matches circular checkbox shape
    checkboxIsCircle: true,
    usesGlass: false,
    fontFamily: 'Inter',
    monoNumerics: false,
  );

  // ── Obsidian Apple Precision Light (Clean light counterpart)
  // Light-mode counterpart to [apple] with cool gray-white surfaces and deep teal.
  static const appleLight = AppPalette(
    variant: AppThemeVariant.obsidianApplePrecision,
    isDark: false,
    base: Color(0xFFF6F9F9), // Cool ice-white canvas background
    surface1: Color(0xFFFFFFFF), // Pure white card and input surface
    surface2: Color(0xFFEDF2F2), // Soft gray-teal modal/sheet surface
    surface3: Color(0xFFE1E8E8), // Slightly darker gray-teal for tracks/snackbars
    border: Color(0xFFD0D9D8), // Light cool-gray outline border
    accent: Color(0xFF25605A), // Deep precision teal primary accent
    onAccent: Color(0xFFFFFFFF), // Pure white foreground on deep teal
    accentGlow: Color(0x2025605A), // 12.5% teal halo for active states
    warning: Color(0xFFBA1A1A), // High-contrast crimson error/warning color
    warningBg: Color(0x14BA1A1A), // 8% crimson wash for warning backgrounds
    warningBorder: Color(0x40BA1A1A), // 25% crimson border for warning callouts
    textPrimary: Color(0xFF121718), // Near-black cool charcoal primary text
    textMuted: Color(0xFF56615F), // Slate-teal muted secondary text
    cardRadius: 16,
    controlRadius: 10,
    sheetRadius: 24,
    pillRadius: 999,
    checkboxRadius: 10,
    checkboxIsCircle: true,
    usesGlass: false,
    fontFamily: 'Inter',
    monoNumerics: false,
  );

  /// Resolves the matching [AppPalette] instance for a given [variant] and
  /// light/dark brightness mode.
  static AppPalette of(AppThemeVariant v, {bool isDark = true}) {
    if (v == AppThemeVariant.obsidianPulse) {
      return isDark ? pulse : pulseLight;
    }
    return isDark ? apple : appleLight;
  }

  /// Required by [ThemeExtension]. Palettes are static constants, so this
  /// returns `this` unchanged.
  @override
  AppPalette copyWith() => this;

  /// Required by [ThemeExtension]. Snaps between palettes at the midpoint
  /// (`t = 0.5`) rather than interpolating individual colors.
  @override
  AppPalette lerp(ThemeExtension<AppPalette>? other, double t) =>
      t < 0.5 || other is! AppPalette ? this : other;
}

/// Convenience extension on [BuildContext] so widgets can read the active
/// [AppPalette] succinctly via `context.palette`.
extension PaletteX on BuildContext {
  AppPalette get palette => Theme.of(this).extension<AppPalette>()!;
}
