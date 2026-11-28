import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_plus/app_shell/home_page.dart';
import 'package:venera_plus/app_shell/main_page.dart';
import 'package:venera_plus/components/navigation_bar.dart';
import 'package:venera_plus/features/cloud_home/cloud_home_controller.dart';
import 'package:venera_plus/features/cloud_home/cloud_home_view.dart';
import 'package:venera_plus/features/favorites/favorites_manager.dart';
import 'package:venera_plus/features/favorites/reading_favorites_view.dart';
import 'package:venera_plus/features/sync/data_sync.dart';
import 'package:venera_plus/foundation/app.dart';
import 'package:venera_plus/foundation/appdata.dart';

class _IdleCloudHomeController extends CloudHomeController {
  @override
  Future<void> initialize() async {}
}

void main() {
  late Map<String, dynamic> previousSettings;
  late String previousDataPath;
  late String previousCachePath;
  late Directory directory;
  late Directory fallbackDirectory;
  late LocalFavoritesManager? previousFavorites;
  late LocalFavoritesManager favorites;

  setUpAll(() async {
    fallbackDirectory = await Directory.systemTemp.createTemp(
      'home-visibility-fallback-',
    );
    App.dataPath = fallbackDirectory.path;
    App.cachePath = fallbackDirectory.path;
  });

  tearDownAll(() async {
    await fallbackDirectory.delete(recursive: true);
  });

  setUp(() async {
    previousSettings =
        jsonDecode(jsonEncode(appdata.toJson()['settings']))
            as Map<String, dynamic>;
    previousDataPath = App.dataPath;
    previousCachePath = App.cachePath;
    directory = Directory.systemTemp.createTempSync('home-visibility-');
    App.dataPath = directory.path;
    App.cachePath = directory.path;
    previousFavorites = LocalFavoritesManager.cache;
    favorites = LocalFavoritesManager();
    await favorites.init(reconcileReadingBinding: false);
    appdata.settings.replaceAll({
      ...previousSettings,
      'deviceId': '',
      'deviceSpecificSettings': <String, dynamic>{},
      'navigationVisibility': <String, dynamic>{
        'homeFavorites': true,
        'homeCloud': false,
      },
      'homeView': 'cloud',
    });
  });

  tearDown(() async {
    appdata.settings.replaceAll(previousSettings);
    favorites.close();
    LocalFavoritesManager.cache = previousFavorites;
    App.dataPath = previousDataPath;
    App.cachePath = previousCachePath;
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  testWidgets('hidden selected Home child falls back and all-hidden is empty', (
    tester,
  ) async {
    final controller = _IdleCloudHomeController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: HomePage(cloudController: controller)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SegmentedButton<bool>), findsNothing);
    expect(find.byType(ReadingFavoritesView), findsOneWidget);
    expect(find.byType(CloudHomeView), findsNothing);

    appdata.settings['navigationVisibility'] = <String, dynamic>{
      'homeFavorites': false,
      'homeCloud': false,
    };
    await tester.pumpAndSettle();

    expect(find.byType(SegmentedButton<bool>), findsNothing);
    expect(find.byType(ReadingFavoritesView), findsNothing);
    expect(find.byType(CloudHomeView), findsNothing);
    expect(
      find.text('All navigation entries in this section are hidden'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Cloud Home action visibility updates independently', (
    tester,
  ) async {
    appdata.settings['homeView'] = 'cloud';
    appdata.settings['navigationVisibility'] = <String, dynamic>{
      'homeFavorites': false,
      'homeCloud': true,
      'homeCloudSettings': false,
    };
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: HomeMenuButton())),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('Cloud Home Settings'), findsNothing);

    appdata.settings['navigationVisibility'] = <String, dynamic>{
      'homeFavorites': false,
      'homeCloud': true,
      'homeCloudSettings': true,
    };
    await tester.pumpAndSettle();
    expect(find.byTooltip('Cloud Home Settings'), findsOneWidget);

    appdata.settings['navigationVisibility'] = <String, dynamic>{
      'homeFavorites': false,
      'homeCloud': true,
      'homeCloudSettings': false,
    };
    await tester.pumpAndSettle();
    expect(find.byTooltip('Cloud Home Settings'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Home actions follow their visibility flags and tab reindexing', (
    tester,
  ) async {
    DataSync.resetForTesting();
    addTearDown(DataSync.resetForTesting);
    final previousWindowCloseHandler = DataSync.debugDisableWindowCloseHandler;
    DataSync.debugDisableWindowCloseHandler = true;
    addTearDown(
      () =>
          DataSync.debugDisableWindowCloseHandler = previousWindowCloseHandler,
    );
    final previousImplicitData = Map<String, dynamic>.from(
      appdata.implicitData,
    );
    addTearDown(() => appdata.implicitData = previousImplicitData);
    appdata.implicitData['webdavSyncMode'] = 'manual';
    appdata.implicitData['webdavAutoSync'] = false;
    expect(DataSync.debugDisableWindowCloseHandler, isTrue);
    expect(DataSync.mode, DataSyncMode.manual);
    appdata.settings['initialPage'] = 'home';
    appdata.settings['navigationVisibility'] = <String, dynamic>{
      'home': true,
      'library': false,
      'explore': false,
      'homeFavorites': false,
      'homeCloud': false,
      'homeDataSync': false,
      'homeSearch': false,
    };
    await tester.pumpWidget(const MaterialApp(home: MainPage()));
    await tester.pumpAndSettle();

    final pane = tester.state<NaviPaneState>(find.byType(NaviPane));
    expect(pane.currentPage, 0);
    expect(tester.widget<NaviPane>(find.byType(NaviPane)).pageIds, [0, 3]);
    expect(find.byKey(const Key('data-sync-action')), findsNothing);
    expect(find.byTooltip('Search'), findsNothing);
    expect(
      find.text('All navigation entries in this section are hidden'),
      findsOneWidget,
    );

    appdata.settings['navigationVisibility'] = <String, dynamic>{
      'home': true,
      'library': false,
      'explore': false,
      'homeFavorites': false,
      'homeCloud': false,
      'homeDataSync': true,
      'homeSearch': true,
    };
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('data-sync-action')), findsOneWidget);
    expect(find.byTooltip('Search'), findsOneWidget);

    appdata.settings['navigationVisibility'] = <String, dynamic>{
      'home': false,
      'library': false,
      'explore': false,
      'homeFavorites': false,
      'homeCloud': false,
      'homeDataSync': true,
      'homeSearch': true,
    };
    await tester.pumpAndSettle();
    expect(pane.currentPage, 3);
    expect(tester.widget<NaviPane>(find.byType(NaviPane)).pageIds, [3]);

    appdata.settings['navigationVisibility'] = <String, dynamic>{
      'home': true,
      'library': false,
      'explore': false,
      'homeFavorites': false,
      'homeCloud': false,
      'homeDataSync': true,
      'homeSearch': true,
    };
    await tester.pumpAndSettle();
    expect(pane.currentPage, 3);
    expect(tester.widget<NaviPane>(find.byType(NaviPane)).pageIds, [0, 3]);
    pane.updatePage(0);
    await tester.pumpAndSettle();
    expect(pane.currentPage, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    DataSync.resetForTesting();
  });
}
