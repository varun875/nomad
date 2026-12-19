import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// System bars for Android gesture navigation and the three-button bar.
///
/// The bars stay transparent so the app background shows through the gesture
/// pill and the buttons. Icon brightness follows the theme, and the contrast
/// scrim stays off so Android does not paint a gray plate over that peek.
SystemUiOverlayStyle nomadSystemOverlay(Brightness brightness) {
  final darkIcons = brightness == Brightness.light;
  final iconBrightness = darkIcons ? Brightness.dark : Brightness.light;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: iconBrightness,
    // iOS reads this inverted from the Android status-bar icon brightness.
    statusBarBrightness: darkIcons ? Brightness.light : Brightness.dark,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarDividerColor: Colors.transparent,
    systemNavigationBarIconBrightness: iconBrightness,
    systemStatusBarContrastEnforced: false,
    systemNavigationBarContrastEnforced: false,
  );
}

/// Space the gesture pill or the three-button bar occupies.
///
/// This is zero while the keyboard is open. The inset moves into
/// [MediaQueryData.viewInsets] then, and callers that already lift for the
/// keyboard should not add it twice.
double nomadNavigationInset(BuildContext context) {
  return MediaQuery.paddingOf(context).bottom;
}
