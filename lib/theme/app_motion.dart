import 'package:flutter/material.dart';

/// Restrained, consistent motion policy honoring reduced-motion accessibility.
abstract final class AppMotion {
  static const Duration pressFeedback = Duration(milliseconds: 120);
  static const Duration componentChange = Duration(milliseconds: 180);
  static const Duration navigation = Duration(milliseconds: 220);
  static const Duration chartTransition = Duration(milliseconds: 240);

  static const Curve easeOut = Curves.easeOutCubic;
  static const Curve easeInOut = Curves.easeInOutCubic;

  /// Returns [Duration.zero] when system or MediaQuery disables animations.
  static Duration of(BuildContext context, Duration base) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : base;
}
