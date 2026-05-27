import 'package:flutter/material.dart';

/// Theme-aware colour helpers. Use these instead of hardcoded AppColors.darkX
/// constants so the UI adapts automatically to light / dark mode.
extension AppThemeX on BuildContext {
  ColorScheme get cs => Theme.of(this).colorScheme;
  bool get isDark => Theme.of(this).brightness == Brightness.dark;

  Color get cardColor   => cs.surface;
  Color get borderColor => Theme.of(this).dividerColor;
  Color get textPrimary => cs.onSurface;
  Color get textSecondary => cs.onSurface.withValues(alpha: 0.55);
  Color get primaryColor => cs.primary;
}
