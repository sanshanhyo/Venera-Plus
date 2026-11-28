import 'animation_policy.dart';
import 'package:flutter/material.dart';
import 'package:venera_plus/foundation/app.dart';
import 'package:venera_plus/foundation/context.dart';
import 'package:venera_plus/foundation/widget_utils.dart';

import 'effects.dart';
import 'gesture.dart';

void showMenuX(BuildContext context, Offset location, List<MenuEntry> entries) {
  Navigator.of(context, rootNavigator: true).push(
    _MenuRoute(
      entries,
      location,
      themes: InheritedTheme.capture(
        from: context,
        to: Navigator.of(context, rootNavigator: true).context,
      ),
      animationPolicy: AnimationPolicy.maybeOf(context),
    ),
  );
}

class _MenuRoute<T> extends PopupRoute<T> {
  final List<MenuEntry> entries;

  final Offset location;

  _MenuRoute(
    this.entries,
    this.location, {
    required this.themes,
    this.animationPolicy,
  });

  final CapturedThemes themes;
  final AnimationPolicy? animationPolicy;

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => "menu";

  double get entryHeight => App.isMobile ? 42 : 36;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => themes.wrap(Builder(builder: _buildMenu));

  Widget _buildMenu(BuildContext context) {
    final eInk = AnimationPolicy.disabledOf(context);
    var width = entries.first.icon == null ? 216.0 : 242.0;
    final size = MediaQuery.of(context).size;
    var left = location.dx;
    if (left < 10) {
      left = 10;
    }
    if (left + width > size.width - 10) {
      left = size.width - width - 10;
    }
    var top = location.dy;
    var height = 16 + entryHeight * entries.length;
    if (top + height > size.height - 15) {
      top = size.height - height - 15;
    }
    return Stack(
      children: [
        Positioned(
          left: left,
          top: top,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(4),
              border: eInk || context.brightness == Brightness.dark
                  ? Border.all(color: context.colorScheme.outlineVariant)
                  : null,
              boxShadow: eInk
                  ? null
                  : [
                      BoxShadow(
                        color: context.colorScheme.shadow.toOpacity(0.2),
                        blurRadius: 8,
                        blurStyle: BlurStyle.outer,
                      ),
                    ],
            ),
            child: BlurEffect(
              borderRadius: BorderRadius.circular(4),
              child: Material(
                color: eInk
                    ? context.colorScheme.surface.withValues(alpha: 1)
                    : context.colorScheme.surface.toOpacity(0.92),
                shadowColor: eInk ? Colors.transparent : null,
                surfaceTintColor: eInk ? Colors.transparent : null,
                borderRadius: BorderRadius.circular(4),
                child: Container(
                  width: width,
                  padding: const EdgeInsets.symmetric(
                    vertical: 12,
                    horizontal: 6,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: entries
                        .map((e) => buildEntry(e, context))
                        .toList(),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget buildEntry(MenuEntry entry, BuildContext context) {
    final color = AnimationPolicy.disabledOf(context)
        ? context.colorScheme.onSurface
        : entry.color;
    return ClickInkWell(
      borderRadius: BorderRadius.circular(4),
      onTap: () {
        Navigator.of(context).pop();
        entry.onClick();
      },
      child: SizedBox(
        height: entryHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              if (entry.icon != null) Icon(entry.icon, size: 18, color: color),
              const SizedBox(width: 12),
              Expanded(
                child: Tooltip(
                  message: entry.text,
                  child: Text(
                    entry.text,
                    style: TextStyle(color: color),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Duration get transitionDuration =>
      animationPolicy?.animationsDisabled() == true
      ? Duration.zero
      : const Duration(milliseconds: 200);

  @override
  bool didPop(T? result) {
    controller?.reverseDuration = transitionDuration;
    return super.didPop(result);
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (animationPolicy?.animationsDisabled() == true) return child;
    return FadeTransition(
      opacity: animation.drive(
        Tween<double>(begin: 0, end: 1).chain(CurveTween(curve: Curves.ease)),
      ),
      child: child,
    );
  }
}

class MenuEntry {
  final String text;
  final IconData? icon;
  final Color? color;
  final void Function() onClick;

  MenuEntry({required this.text, this.icon, this.color, required this.onClick});
}
