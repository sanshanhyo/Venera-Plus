import 'package:flutter/material.dart';
import 'package:venera_plus/foundation/eink_theme.dart';
import 'package:venera_plus/foundation/volume_navigation.dart';

/// Keeps E-Ink motion and volume input active in captured popup themes.
class AnimationPolicy extends InheritedTheme {
  AnimationPolicy({
    super.key,
    required this.listenable,
    required this.animationsDisabled,
    this.applyGrayscale = true,
    required Widget child,
  }) : super(
         child: ListenableBuilder(
           listenable: listenable,
           builder: (context, _) {
             final disabled = animationsDisabled();
             final mediaQuery = MediaQuery.of(context);
             final theme = Theme.of(context);
             final baseTheme = _PolicyBaseTheme.maybeOf(context) ?? theme;
             final content = applyGrayscale
                 ? _PolicyCaptureTheme(
                     listenable: listenable,
                     animationsDisabled: animationsDisabled,
                     child: child,
                   )
                 : child;
             return _PolicyBaseTheme(
               theme: baseTheme,
               child: _AnimationPolicyData(
                 disabled: disabled,
                 child: MediaQuery(
                   data: mediaQuery.copyWith(
                     disableAnimations:
                         disabled || mediaQuery.disableAnimations,
                   ),
                   child: Theme(
                     data: disabled
                         ? applyGrayscale
                               ? eInkTheme(theme)
                               : theme.copyWith(
                                   splashFactory: NoSplash.splashFactory,
                                   splashColor: Colors.transparent,
                                   highlightColor: Colors.transparent,
                                   hoverColor: Colors.transparent,
                                 )
                         : theme,
                     child: VolumeKeyScrollScope(
                       enabled: disabled,
                       child: content,
                     ),
                   ),
                 ),
               ),
             );
           },
         ),
       );

  final Listenable listenable;
  final bool Function() animationsDisabled;
  final bool applyGrayscale;

  static AnimationPolicy? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AnimationPolicy>();

  static bool disabledOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_AnimationPolicyData>()
          ?.disabled ??
      false;

  static Duration durationOf(BuildContext context, Duration duration) =>
      disabledOf(context) ? Duration.zero : duration;

  @override
  bool updateShouldNotify(AnimationPolicy oldWidget) =>
      listenable != oldWidget.listenable ||
      animationsDisabled != oldWidget.animationsDisabled ||
      applyGrayscale != oldWidget.applyGrayscale;

  @override
  Widget wrap(BuildContext context, Widget child) => AnimationPolicy(
    listenable: listenable,
    animationsDisabled: animationsDisabled,
    applyGrayscale: applyGrayscale,
    child: child,
  );

  /// Full-page destinations inherit the app palette from their Navigator.
  Widget wrapNavigation(BuildContext context, Widget child) => AnimationPolicy(
    listenable: listenable,
    animationsDisabled: animationsDisabled,
    applyGrayscale: false,
    child: child,
  );
}

class _AnimationPolicyData extends InheritedWidget {
  const _AnimationPolicyData({required this.disabled, required super.child});

  final bool disabled;

  @override
  bool updateShouldNotify(_AnimationPolicyData oldWidget) =>
      disabled != oldWidget.disabled;
}

/// Carries the live application palette through captured popup themes.
class _PolicyBaseTheme extends InheritedWidget {
  const _PolicyBaseTheme({required this.theme, required super.child});

  final ThemeData theme;

  static ThemeData? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PolicyBaseTheme>()?.theme;

  @override
  bool updateShouldNotify(_PolicyBaseTheme oldWidget) =>
      theme != oldWidget.theme;
}

/// Overrides the frozen Material Theme that InheritedTheme.captureAll records.
class _PolicyCaptureTheme extends InheritedTheme {
  const _PolicyCaptureTheme({
    required this.listenable,
    required this.animationsDisabled,
    required super.child,
  });

  final Listenable listenable;
  final bool Function() animationsDisabled;

  @override
  Widget wrap(BuildContext context, Widget child) => Theme(
    data: _PolicyBaseTheme.maybeOf(context) ?? Theme.of(context),
    child: AnimationPolicy(
      listenable: listenable,
      animationsDisabled: animationsDisabled,
      child: child,
    ),
  );

  @override
  bool updateShouldNotify(_PolicyCaptureTheme oldWidget) =>
      listenable != oldWidget.listenable ||
      animationsDisabled != oldWidget.animationsDisabled;
}
