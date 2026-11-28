import 'dart:async';

import 'package:flutter/material.dart';
import 'package:venera_plus/components/scroll.dart';
import 'package:venera_plus/features/cloud_home/cloud_home_controller.dart';
import 'package:venera_plus/features/cloud_home/cloud_home_settings_view.dart';
import 'package:venera_plus/features/cloud_home/cloud_home_view.dart';
import 'package:venera_plus/features/favorites/favorites.dart';
import 'package:venera_plus/foundation/appdata.dart';
import 'package:venera_plus/foundation/navigation_visibility.dart';
import 'package:venera_plus/foundation/translations.dart';

NavigationEntry? _selectedHomeEntry() {
  final favoritesVisible = isNavigationEntryVisible(
    NavigationEntry.homeFavorites,
  );
  final cloudVisible = isNavigationEntryVisible(NavigationEntry.homeCloud);
  if (appdata.settings['homeView'] == 'cloud' && cloudVisible) {
    return NavigationEntry.homeCloud;
  }
  if (appdata.settings['homeView'] != 'cloud' && favoritesVisible) {
    return NavigationEntry.homeFavorites;
  }
  if (favoritesVisible) return NavigationEntry.homeFavorites;
  if (cloudVisible) return NavigationEntry.homeCloud;
  return null;
}

class HomePage extends StatefulWidget {
  const HomePage({super.key, this.isActive = true, this.cloudController});

  final bool isActive;
  final CloudHomeController? cloudController;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late final CloudHomeController _cloud;
  late bool _visitedFavorites;
  late bool _visitedCloud;

  @override
  void initState() {
    super.initState();
    _cloud = widget.cloudController ?? CloudHomeController();
    final selected = _selectedHomeEntry();
    _visitedCloud = selected == NavigationEntry.homeCloud;
    _visitedFavorites = selected == NavigationEntry.homeFavorites;
    appdata.settings.addListener(_onSettingsChanged);
    unawaited(_cloud.initialize());
  }

  void _onSettingsChanged() {
    if (!mounted) return;
    setState(() {
      final selected = _selectedHomeEntry();
      _visitedCloud |= selected == NavigationEntry.homeCloud;
      _visitedFavorites |= selected == NavigationEntry.homeFavorites;
    });
  }

  void _select(bool cloud) {
    final entry = cloud
        ? NavigationEntry.homeCloud
        : NavigationEntry.homeFavorites;
    if (!isNavigationEntryVisible(entry)) return;
    appdata.settings['homeView'] = cloud ? 'cloud' : 'favorites';
    unawaited(appdata.saveData(false));
  }

  @override
  void dispose() {
    appdata.settings.removeListener(_onSettingsChanged);
    if (widget.cloudController == null) _cloud.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selectedHomeEntry();
    final cloud = selected == NavigationEntry.homeCloud;
    final favorites = selected == NavigationEntry.homeFavorites;
    final showViewSwitch =
        isNavigationEntryVisible(NavigationEntry.homeFavorites) &&
        isNavigationEntryVisible(NavigationEntry.homeCloud);
    return Column(
      children: [
        if (showViewSwitch)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: SizedBox(
              width: double.infinity,
              child: SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: [
                  if (isNavigationEntryVisible(NavigationEntry.homeFavorites))
                    ButtonSegment(
                      value: false,
                      icon: const Icon(Icons.bookmarks_outlined),
                      label: Text('Favorites'.tl),
                    ),
                  if (isNavigationEntryVisible(NavigationEntry.homeCloud))
                    ButtonSegment(
                      value: true,
                      icon: const Icon(Icons.cloud_outlined),
                      label: Text('Cloud'.tl),
                    ),
                ],
                selected: {cloud},
                onSelectionChanged: (values) => _select(values.single),
              ),
            ),
          ),
        Expanded(
          child: Stack(
            children: [
              if (_visitedFavorites)
                Positioned.fill(
                  key: const ValueKey('home_favorites'),
                  child: Offstage(
                    offstage: !favorites,
                    child: TickerMode(
                      enabled: favorites && widget.isActive,
                      child: const MouseDragScrollRegion(
                        child: ReadingFavoritesView(),
                      ),
                    ),
                  ),
                ),
              if (selected == null)
                Center(
                  child: Text(
                    'All navigation entries in this section are hidden'.tl,
                  ),
                ),
              if (_visitedCloud)
                Positioned.fill(
                  key: const ValueKey('home_cloud'),
                  child: Offstage(
                    offstage: !cloud,
                    child: TickerMode(
                      enabled: cloud && widget.isActive,
                      child: CloudHomeView(
                        controller: _cloud,
                        isActive: cloud && widget.isActive,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Keeps the shell action in sync with the selected home view.
class HomeMenuButton extends StatelessWidget {
  const HomeMenuButton({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: appdata.settings,
    builder: (context, _) => switch (_selectedHomeEntry()) {
      NavigationEntry.homeCloud
          when isNavigationEntryVisible(NavigationEntry.homeCloudSettings) =>
        IconButton(
          tooltip: 'Cloud Home Settings'.tl,
          icon: const Icon(Icons.cloud_outlined),
          onPressed: () => showCloudHomeSettings(context),
        ),
      NavigationEntry.homeFavorites => const ReadingFavoritesMenuButton(),
      _ => const SizedBox.shrink(),
    },
  );
}
