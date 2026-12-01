import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_plus/app_shell/home_page.dart';
import 'package:venera_plus/features/cloud_home/cloud_home_controller.dart';
import 'package:venera_plus/features/cloud_home/cloud_home_preferences.dart';
import 'package:venera_plus/features/cloud_home/cloud_home_view.dart';
import 'package:venera_plus/features/cloud_home/cloud_home_settings_view.dart';
import 'package:venera_plus/features/settings/app.dart';
import 'package:venera_plus/features/sync/sync.dart';
import 'package:venera_plus/foundation/app.dart';
import 'package:venera_plus/foundation/image_provider/cached_image.dart';
import 'package:venera_plus/foundation/appdata.dart';
import 'package:venera_plus/foundation/volume_navigation.dart';
import 'package:venera_plus/network/remote_storage/remote_storage.dart';

void main() {
  setUp(() {
    final previous = appdata.settings['homeCloudVolumeKeys'];
    final language = appdata.settings['language'];
    final subtitleMode = appdata.settings[cloudHomeSubtitleModeSetting];
    final layoutMode = appdata.settings[cloudHomeLayoutModeSetting];
    appdata.settings['homeCloudVolumeKeys'] = false;
    appdata.settings['language'] = 'en-US';
    appdata.settings[cloudHomeSubtitleModeSetting] =
        CloudHomeSubtitleMode.fileType.name;
    appdata.settings[cloudHomeLayoutModeSetting] =
        CloudHomeLayoutMode.paged.name;
    addTearDown(() {
      appdata.settings['homeCloudVolumeKeys'] = previous;
      appdata.settings['language'] = language;
      appdata.settings[cloudHomeSubtitleModeSetting] = subtitleMode;
      appdata.settings[cloudHomeLayoutModeSetting] = layoutMode;
    });
  });

  testWidgets('one screen does not scroll and preloads the following screen', (
    tester,
  ) async {
    final controller = _BrowserController();
    await _show(tester, controller);
    final grid = tester.widget<GridView>(find.byType(GridView));
    expect(grid.physics, isA<NeverScrollableScrollPhysics>());
    expect((grid.childrenDelegate as SliverChildBuilderDelegate).childCount, 6);
    expect(controller.preloads.last, (start: 0, count: 12));
    expect(
      find.byKey(const ValueKey('cloud-entry-/Comic/Folder0/')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('cloud-home-next')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('cloud-entry-/Comic/Folder0/')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('cloud-entry-/Comic/Folder6/')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'same-page listing replacement updates the preload window without metadata loops',
    (tester) async {
      final controller = _BrowserController()
        ..customItems = List.generate(
          30,
          (index) => _testFolderItem(
            'Cached$index',
            '/Comic/Cached$index/',
            eTag: 'cached-$index',
          ),
        );
      await _show(tester, controller);

      expect(controller.preloads, [(start: 0, count: 12)]);
      expect(controller.preloadTargets.single.first, '/Comic/Cached0/');
      final initialGridRect = tester.getRect(find.byType(GridView));
      final initialChildCount =
          (tester.widget<GridView>(find.byType(GridView)).childrenDelegate
                  as SliverChildBuilderDelegate)
              .childCount;

      controller.customItems = List.generate(
        30,
        (index) => _testFolderItem(
          index == 0 ? 'Remote0' : 'Cached$index',
          index == 0 ? '/Comic/Remote0/' : '/Comic/Cached$index/',
          eTag: 'remote-$index',
        ),
      );
      controller.notifyListeners();
      await tester.pumpAndSettle();

      expect(controller.preloads, [
        (start: 0, count: 12),
        (start: 0, count: 12),
      ]);
      expect(controller.preloadTargets[1].first, '/Comic/Remote0/');
      expect(tester.getRect(find.byType(GridView)), initialGridRect);
      expect(
        (tester.widget<GridView>(find.byType(GridView)).childrenDelegate
                as SliverChildBuilderDelegate)
            .childCount,
        initialChildCount,
      );

      final completedPreloads = controller.preloads.length;
      controller.customItems = controller.items
          .map((item) => item.copyWith(displayName: 'Metadata ${item.name}'))
          .toList();
      controller.notifyListeners();
      await tester.pumpAndSettle();
      controller.notifyListeners();
      await tester.pumpAndSettle();
      expect(controller.preloads, hasLength(completedPreloads));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Leaf portrait layout keeps six cards and switches backing-folder captions',
    (tester) async {
      final previousSettings =
          jsonDecode(jsonEncode(appdata.toJson()['settings']))
              as Map<String, dynamic>;
      String? previousDataPath;
      String? previousCachePath;
      try {
        previousDataPath = App.dataPath;
        previousCachePath = App.cachePath;
      } catch (_) {
        // Flutter widget tests may not have run normal app startup.
      }
      final directory = Directory.systemTemp.createTempSync(
        'leaf-home-layout-',
      );
      App.dataPath = directory.path;
      App.cachePath = directory.path;
      appdata.settings['homeView'] = 'cloud';
      appdata.settings['deviceId'] = '';
      appdata.settings['deviceSpecificSettings'] = <String, dynamic>{};
      appdata.settings[cloudHomeSubtitleModeSetting] =
          CloudHomeSubtitleMode.folderName.name;
      addTearDown(() async {
        appdata.settings.replaceAll(previousSettings);
        App.dataPath = previousDataPath ?? Directory.systemTemp.path;
        App.cachePath = previousCachePath ?? Directory.systemTemp.path;
        if (await directory.exists()) await directory.delete(recursive: true);
      });

      final entries = <CloudHomeItem>[
        _leafItem(
          name: 'Series',
          path: '/Comic/Series/',
          kind: CloudHomeItemKind.imageComic,
          displayName:
              'A very long display title that should wrap and end with ellipsis',
        ),
        _leafItem(
          name: 'Collection',
          path: '/Comic/Collection/',
          kind: CloudHomeItemKind.pdfCollection,
          displayName: 'Collected volumes',
        ),
        _leafItem(
          name: 'volume.pdf',
          path: '/Comic/Loose/volume.pdf',
          kind: CloudHomeItemKind.comicFile,
        ),
        _leafItem(
          name: 'root.pdf',
          path: '/root.pdf',
          kind: CloudHomeItemKind.comicFile,
        ),
        for (var index = 4; index < 12; index++)
          _leafItem(
            name: 'Folder$index',
            path: '/Comic/Folder$index/',
            kind: CloudHomeItemKind.directory,
          ),
      ];

      for (final scale in [0.85, 1.0]) {
        final controller = _BrowserController()..customItems = entries;
        await _showLeafShelf(tester, controller, textScale: scale);

        final grid = tester.widget<GridView>(
          find.byKey(const Key('cloud-home-page-grid')),
        );
        final delegate =
            grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
        expect(delegate.crossAxisCount, 3);
        expect(
          (grid.childrenDelegate as SliverChildBuilderDelegate).childCount,
          6,
        );
        for (final item in entries.take(6)) {
          expect(
            find.byKey(ValueKey('cloud-entry-${item.path}')),
            findsOneWidget,
          );
        }
        expect(
          find.byKey(const ValueKey('cloud-entry-/Comic/Folder6/')),
          findsNothing,
        );

        final cover = tester.getRect(
          find.byKey(const ValueKey('cloud-cover-/Comic/Series/')),
        );
        final titleFinder = find.byKey(
          const ValueKey('cloud-title-/Comic/Series/'),
        );
        final titleRect = tester.getRect(titleFinder);
        final title = tester.widget<Text>(titleFinder);
        if (scale == 0.85) {
          expect(cover.width, closeTo(178, 1));
          expect(cover.height, closeTo(237.3, 1));
        } else {
          expect(cover.width, closeTo(174, 2));
          expect(cover.height, closeTo(232, 2));
        }
        expect(cover.width / cover.height, closeTo(0.75, 0.001));
        expect(titleRect.left, closeTo(cover.left, 0.1));
        expect(title.maxLines, 2);
        expect(title.overflow, TextOverflow.ellipsis);
        expect(title.textAlign, TextAlign.left);
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('cloud-type-/Comic/Series/')),
              )
              .data,
          'Series',
        );
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('cloud-type-/Comic/Collection/')),
              )
              .data,
          'Collection',
        );
        expect(
          tester
              .widget<Text>(
                find.byKey(
                  const ValueKey('cloud-type-/Comic/Loose/volume.pdf'),
                ),
              )
              .data,
          'Loose',
        );
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('cloud-type-/root.pdf')))
              .data,
          'Demo library',
        );

        if (scale == 1.0) {
          await tester.tap(find.byKey(const Key('open-cloud-settings-test')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('cloud-home-subtitle-mode')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('File type').last);
          await tester.pumpAndSettle();
          expect(
            appdata.settings[cloudHomeSubtitleModeSetting],
            CloudHomeSubtitleMode.fileType.name,
          );
          expect(
            tester
                .widget<Text>(
                  find.byKey(const ValueKey('cloud-type-/Comic/Series/')),
                )
                .data,
            'Images',
          );
          expect(
            tester
                .widget<Text>(
                  find.byKey(const ValueKey('cloud-type-/Comic/Collection/')),
                )
                .data,
            'PDF',
          );
          await tester.tap(find.text('Cancel').last);
          await tester.pumpAndSettle();
          appdata.settings[cloudHomeSubtitleModeSetting] =
              CloudHomeSubtitleMode.folderName.name;
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<Text>(
                  find.byKey(const ValueKey('cloud-type-/Comic/Series/')),
                )
                .data,
            'Series',
          );
        }

        await tester.tap(find.byKey(const Key('cloud-home-next')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('cloud-entry-/Comic/Folder6/')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('cloud-entry-/Comic/Series/')),
          findsNothing,
        );
        await tester.tap(find.byKey(const Key('cloud-home-previous')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('cloud-entry-/Comic/Series/')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        controller.dispose();
      }
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    },
  );

  testWidgets(
    'Storage and Sync opens the shared Cloud Home subtitle and display controls',
    (tester) async {
      final previousSettings = Map<String, dynamic>.from(
        jsonDecode(jsonEncode(appdata.toJson()['settings'])) as Map,
      );
      final previousImplicit = Map<String, dynamic>.from(appdata.implicitData);
      DataSync.resetForTesting();
      DataSync.debugDisableWindowCloseHandler = true;
      appdata.implicitData['webdavSyncMode'] = 'manual';
      appdata.settings[remoteStorageAccountsSetting] = [];
      appdata.settings[remoteLibrariesSetting] = [];
      appdata.settings[homeRemoteLibraryMountSetting] = null;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        DataSync.resetForTesting();
        appdata.settings.replaceAll(previousSettings);
        appdata.implicitData = previousImplicit;
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(674, 896);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: StorageAndSyncSettings())),
      );
      await tester.pumpAndSettle();
      expect(find.text('Cloud Storage Uses'), findsOneWidget);
      final entry = find.byKey(const Key('cloud-home-entry'));
      await tester.ensureVisible(entry);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.text('Cloud Home Settings'), findsOneWidget);
      expect(find.text('Use volume keys in Cloud Home'), findsNothing);
      expect(find.text('Reverse Cloud Home volume keys'), findsNothing);

      final subtitle = find.byKey(const Key('cloud-home-subtitle-mode'));
      await tester.ensureVisible(subtitle);
      await tester.tap(subtitle);
      await tester.pumpAndSettle();
      expect(find.text('Folder name'), findsOneWidget);
      expect(find.text('File type'), findsWidgets);
      expect(find.text('Parent folder name'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      final mode = find.byKey(const Key('cloud-home-layout-mode'));
      await tester.ensureVisible(mode);
      await tester.tap(mode);
      await tester.pumpAndSettle();
      expect(find.text('Paged'), findsWidgets);
      expect(find.text('Waterfall'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel').last);
      await tester.pumpAndSettle();
      expect(entry, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'parent captions and waterfall mode preserve the paged Leaf shelf',
    (tester) async {
      final previousSettings = Map<String, dynamic>.from(
        jsonDecode(jsonEncode(appdata.toJson()['settings'])) as Map,
      );
      String? previousDataPath;
      String? previousCachePath;
      try {
        previousDataPath = App.dataPath;
        previousCachePath = App.cachePath;
      } catch (_) {
        // This fixture can run before normal app startup initializes paths.
      }
      final directory = Directory.systemTemp.createTempSync(
        'leaf-shelf-modes-',
      );
      App.dataPath = directory.path;
      App.cachePath = directory.path;
      appdata.settings['homeView'] = 'cloud';
      appdata.settings['homeCloudReverseVolumeKeys'] = true;
      addTearDown(() async {
        appdata.settings.replaceAll(previousSettings);
        App.dataPath = previousDataPath ?? Directory.systemTemp.path;
        App.cachePath = previousCachePath ?? Directory.systemTemp.path;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      const bookPath = '/Comic/Author/Manga/';
      final controller = _BrowserController()
        ..customItems = [
          const CloudHomeItem(
            entry: RemoteEntry(
              name: 'Manga',
              path: bookPath,
              isDirectory: true,
            ),
            comicEntry: RemoteEntry(
              name: 'content.cbz',
              path: '${bookPath}content.cbz',
              isDirectory: false,
            ),
            kind: CloudHomeItemKind.comicFile,
          ),
          _leafItem(
            name: 'root.pdf',
            path: '/root.pdf',
            kind: CloudHomeItemKind.comicFile,
          ),
          for (var index = 2; index < 30; index++)
            _leafItem(
              name: 'Folder$index',
              path: '/Comic/Folder$index/',
              kind: CloudHomeItemKind.directory,
            ),
        ];
      await _showLeafShelf(tester, controller, textScale: .85);
      final initialCover = tester.getRect(
        find.byKey(const ValueKey('cloud-cover-$bookPath')),
      );
      expect(initialCover.width, closeTo(178, 1));
      expect(
        (tester.widget<GridView>(find.byType(GridView)).childrenDelegate
                as SliverChildBuilderDelegate)
            .childCount,
        6,
      );

      await tester.tap(find.byKey(const Key('open-cloud-settings-test')));
      await tester.pumpAndSettle();
      expect(find.text('Use volume keys in Cloud Home'), findsNothing);
      expect(find.text('Reverse Cloud Home volume keys'), findsNothing);
      await tester.tap(find.byKey(const Key('cloud-home-subtitle-mode')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Parent folder name').last);
      await tester.pumpAndSettle();
      expect(cloudHomeSubtitleMode, CloudHomeSubtitleMode.parentFolderName);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('cloud-type-$bookPath')))
            .data,
        'Author',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('cloud-type-/root.pdf')))
            .data,
        'Demo library',
      );
      final modeSetting = find.byKey(const Key('cloud-home-layout-mode'));
      await tester.ensureVisible(modeSetting);
      await tester.tap(modeSetting);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Waterfall').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel').last);
      await tester.pumpAndSettle();

      expect(cloudHomeLayoutMode, CloudHomeLayoutMode.waterfall);
      expect(find.byKey(const Key('cloud-home-next')), findsNothing);
      final grid = tester.widget<GridView>(find.byType(GridView));
      expect(grid.physics, isNot(isA<NeverScrollableScrollPhysics>()));
      expect(
        (grid.childrenDelegate as SliverChildBuilderDelegate).childCount,
        30,
      );
      final scrolling = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(GridView),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.drag(find.byType(GridView), const Offset(0, -500));
      await tester.pumpAndSettle();
      expect(scrolling.position.pixels, greaterThan(0));
      expect(controller.preloads.last.start, greaterThan(0));
      final beforeVolume = scrolling.position.pixels;
      final scope = tester.widget<VolumePageScope>(
        find.byType(VolumePageScope),
      );
      expect(scope.enabled, isTrue);
      scope.onNext();
      await tester.pumpAndSettle();
      expect(scrolling.position.pixels, greaterThan(beforeVolume));

      await tester.tap(find.byKey(const Key('open-cloud-settings-test')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(modeSetting);
      await tester.tap(modeSetting);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paged').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel').last);
      await tester.pumpAndSettle();
      expect(cloudHomeLayoutMode, CloudHomeLayoutMode.paged);
      expect(find.byKey(const Key('cloud-home-next')), findsOneWidget);
      final paged = tester.widget<GridView>(find.byType(GridView));
      expect(paged.physics, isA<NeverScrollableScrollPhysics>());
      expect(
        (paged.childrenDelegate as SliverChildBuilderDelegate).childCount,
        6,
      );
      expect(
        tester.getRect(find.byKey(const ValueKey('cloud-cover-$bookPath'))),
        initialCover,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      controller.dispose();
    },
  );

  testWidgets('returning to a parent restores its screen', (tester) async {
    final controller = _BrowserController();
    await _show(tester, controller);
    final grid = tester.widget<GridView>(find.byType(GridView));
    expect((grid.childrenDelegate as SliverChildBuilderDelegate).childCount, 6);
    await tester.tap(find.byKey(const Key('cloud-home-next')));
    await tester.pumpAndSettle();
    final page = tester
        .widget<Text>(find.byKey(const Key('cloud-home-page-number')))
        .data;
    await tester.tap(find.text('Folder6'));
    await tester.pumpAndSettle();
    expect(find.text('original_chapter9'), findsOneWidget);
    expect(find.text('original_chapter8'), findsOneWidget);
    expect(find.text('Read Chapter'), findsNothing);
    await tester.tap(find.byKey(const Key('cloud-home-parent')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(find.byKey(const Key('cloud-home-page-number'))).data,
      page,
    );
    expect(find.text('Folder6'), findsOneWidget);
  });

  testWidgets('slow preloads do not block paging or folder navigation', (
    tester,
  ) async {
    final controller = _BrowserController();
    await _show(tester, controller);
    final gate = Completer<void>();
    controller.gate = gate;
    await tester.tap(find.byKey(const Key('cloud-home-next')));
    await tester.tap(find.byKey(const Key('cloud-home-next')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<IconButton>(find.byKey(const Key('cloud-home-next')))
          .onPressed,
      isNotNull,
    );
    final waitingPage = tester
        .widget<Text>(find.byKey(const Key('cloud-home-page-number')))
        .data!;
    expect(waitingPage.startsWith('2 /'), isTrue);
    await tester.tap(find.text('Folder6'));
    await tester.pumpAndSettle();
    expect(find.text('original_chapter9'), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('determinate import progress keeps paging and navigation live', (
    tester,
  ) async {
    final controller = _BrowserController()..gate = Completer<void>();
    await _show(tester, controller);
    final initialGridRect = tester.getRect(find.byType(GridView));
    final initialCoverRect = tester.getRect(
      find.byKey(const ValueKey('cloud-cover-/Comic/Folder0/')),
    );

    controller.progress = const CloudHomeImportProgress(
      total: 4,
      completed: 1,
      failed: 0,
    );
    controller.notifyListeners();
    await tester.pump();

    final progressKey = find.byKey(const Key('cloud-home-import-progress-bar'));
    expect(
      tester.widget<LinearProgressIndicator>(progressKey).value,
      closeTo(.25, .001),
    );
    expect(tester.getRect(find.byType(GridView)), initialGridRect);
    expect(
      tester.getRect(find.byKey(const ValueKey('cloud-cover-/Comic/Folder0/'))),
      initialCoverRect,
    );
    expect(
      tester
          .widget<IconButton>(find.byKey(const Key('cloud-home-next')))
          .onPressed,
      isNotNull,
    );

    await tester.tap(find.byKey(const Key('cloud-home-next')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(find.byKey(const Key('cloud-home-page-number'))).data,
      startsWith('2 /'),
    );
    expect(
      tester.widget<LinearProgressIndicator>(progressKey).value,
      closeTo(.25, .001),
    );

    controller.progress = const CloudHomeImportProgress(
      total: 4,
      completed: 2,
      failed: 0,
    );
    controller.notifyListeners();
    await tester.pump();
    expect(
      tester.widget<LinearProgressIndicator>(progressKey).value,
      closeTo(.5, .001),
    );
    expect(tester.getRect(find.byType(GridView)), initialGridRect);

    await tester.tap(find.text('Folder6'));
    await tester.pumpAndSettle();
    expect(controller.openedDirectories, ['/Comic/Folder6/']);
    expect(controller.directory, '/Comic/Folder6/');
    controller.gate!.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('hidden home does not preload and recognition is overridable', (
    tester,
  ) async {
    final controller = _BrowserController();
    await _show(tester, controller, active: false);
    expect(controller.preloads, isEmpty);
    await tester.longPress(find.text('Folder0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Treat as folder'));
    await tester.pumpAndSettle();
    expect(
      controller.overrides['/Comic/Folder0/'],
      CloudHomeDirectoryOverride.folder,
    );
  });

  testWidgets('unsupported files do not open the reader', (tester) async {
    final controller = _BrowserController()..current = '/Comic/Folder0/';
    var openedComic = false;
    await _show(tester, controller, onOpenComic: (_, id) => openedComic = true);
    final entry = find.byKey(
      const ValueKey('cloud-entry-/Comic/Folder0/notes.txt'),
    );
    // Screen capacity changes with the cover layout. Reach the file through
    // the pager rather than assuming the third item fits on the first screen.
    for (var page = 0; page < controller.items.length; page++) {
      if (entry.evaluate().isNotEmpty) break;
      final next = find.byKey(const Key('cloud-home-next'));
      expect(tester.widget<IconButton>(next).onPressed, isNotNull);
      await tester.tap(next);
      await tester.pumpAndSettle();
    }
    expect(entry, findsOneWidget);
    final tapTarget = find.descendant(
      of: entry,
      matching: find.byType(InkWell),
    );
    expect(tester.widget<InkWell>(tapTarget).onTap, isNull);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(openedComic, isFalse);
    expect(controller.openedDirectories, isEmpty);
    expect(controller.directory, '/Comic/Folder0/');
    expect(find.text('TXT'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'metadata title keeps dots while type and route use the original file',
    (tester) async {
      final controller = _BrowserController()
        ..customItems = const [
          CloudHomeItem(
            entry: RemoteEntry(
              name: 'original.pdf',
              path: '/Comic/original.pdf',
              isDirectory: false,
            ),
            kind: CloudHomeItemKind.comicFile,
            displayName: 'Manual title. Edition 2',
          ),
        ];
      String? opened;
      await _show(tester, controller, onOpenComic: (_, id) => opened = id);
      expect(find.text('Manual title. Edition 2'), findsOneWidget);
      expect(find.text('PDF'), findsOneWidget);
      expect(find.text('EDITION 2'), findsNothing);
      await tester.tap(find.text('Manual title. Edition 2'));
      await tester.pumpAndSettle();
      expect(opened, 'canonical:/Comic/original.pdf');
      expect(controller.items.single.path, '/Comic/original.pdf');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('changing screen size keeps the current first entry visible', (
    tester,
  ) async {
    final controller = _BrowserController();
    await _show(tester, controller);
    final grid = tester.widget<GridView>(find.byType(GridView));
    expect((grid.childrenDelegate as SliverChildBuilderDelegate).childCount, 6);
    await tester.tap(find.byKey(const Key('cloud-home-next')));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(800, 480);
    await tester.pumpAndSettle();
    expect(find.text('Folder6'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.0, 1.5, 2.0]) {
    testWidgets('screen pagination fits a small display at text scale $scale', (
      tester,
    ) async {
      final controller = _BrowserController();
      await _show(tester, controller, scale: scale);
      expect(tester.takeException(), isNull);
      final footer = tester.getRect(find.byKey(const Key('cloud-home-next')));
      expect(footer.bottom, lessThanOrEqualTo(640));
      final visibleEntries = find.byWidgetPredicate(
        (widget) =>
            widget is Material &&
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith('cloud-entry-'),
      );
      for (final element in visibleEntries.evaluate()) {
        final box = element.renderObject! as RenderBox;
        expect(
          box.localToGlobal(Offset.zero).dy + box.size.height,
          lessThanOrEqualTo(footer.top + 1),
        );
      }
    });
  }

  testWidgets(
    'landscape Home with shell bars and large text uses a compact pager',
    (tester) async {
      final previousView = appdata.settings['homeView'];
      appdata.settings['homeView'] = 'cloud';
      addTearDown(() => appdata.settings['homeView'] = previousView);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(640, 360);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = _BrowserController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            appBar: AppBar(title: const Text('Home')),
            body: HomePage(cloudController: controller),
            bottomNavigationBar: NavigationBar(
              destinations: const [
                NavigationDestination(icon: Icon(Icons.home), label: 'Home'),
                NavigationDestination(icon: Icon(Icons.book), label: 'Library'),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('cloud-home-next')), findsOneWidget);
      expect(
        tester.widget<GridView>(find.byType(GridView)).physics,
        isA<NeverScrollableScrollPhysics>(),
      );
      final next = tester.getRect(find.byKey(const Key('cloud-home-next')));
      final bottomBar = tester.getRect(find.byType(NavigationBar));
      expect(next.bottom, lessThanOrEqualTo(bottomBar.top));
      await tester.tap(find.byKey(const Key('cloud-home-next')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('cloud-entry-/Comic/Folder0/')),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets('bookshelf has multiple frameless covers with titles below', (
    tester,
  ) async {
    final controller = _BrowserController();
    await _show(tester, controller);
    final grid = tester.widget<GridView>(find.byType(GridView));
    final delegate =
        grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
    expect(delegate.crossAxisCount, 3);
    expect(
      (grid.childrenDelegate as SliverChildBuilderDelegate).childCount,
      greaterThanOrEqualTo(6),
    );
    expect(delegate.mainAxisExtent!, lessThan(230));
    final first = find.byKey(const ValueKey('cloud-entry-/Comic/Folder0/'));
    final card = tester.widget<Material>(first);
    expect(card.color, Colors.transparent);
    expect(card.shape, isNull);
    expect(
      find.descendant(of: first, matching: find.byIcon(Icons.more_vert)),
      findsNothing,
    );
    final cover = tester.getRect(
      find.byKey(const ValueKey('cloud-cover-/Comic/Folder0/')),
    );
    final title = tester.getRect(
      find.byKey(const ValueKey('cloud-title-/Comic/Folder0/')),
    );
    final type = tester.getRect(
      find.byKey(const ValueKey('cloud-type-/Comic/Folder0/')),
    );
    expect(cover.width / cover.height, closeTo(.75, .001));
    expect(title.top, greaterThan(cover.bottom));
    expect(type.top, greaterThan(title.bottom));
    expect(
      find.descendant(of: first, matching: find.text('Folder')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('slightly short shelf keeps a second row by trimming covers', (
    tester,
  ) async {
    final controller = _BrowserController();
    await _show(tester, controller, size: const Size(600, 600));
    final grid = tester.widget<GridView>(find.byType(GridView));
    final delegate =
        grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
    expect(delegate.crossAxisCount, 4);
    expect((grid.childrenDelegate as SliverChildBuilderDelegate).childCount, 8);
    final cover = tester.getSize(
      find.byKey(const ValueKey('cloud-cover-/Comic/Folder0/')),
    );
    expect(cover.width / cover.height, closeTo(.75, .001));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'PDF collections open comic details instead of directory navigation',
    (tester) async {
      final controller = _BrowserController()
        ..customItems = const [
          CloudHomeItem(
            entry: RemoteEntry(
              name: 'Paper Garden',
              path: '/Comic/Paper Garden/',
              isDirectory: true,
            ),
            kind: CloudHomeItemKind.pdfCollection,
            fileCount: 3,
          ),
        ];
      (CloudHomeItem, String)? opened;
      await _show(
        tester,
        controller,
        onOpenComic: (item, id) => opened = (item, id),
      );
      await tester.tap(find.text('Paper Garden'));
      await tester.pumpAndSettle();
      expect(opened?.$1.kind, CloudHomeItemKind.pdfCollection);
      expect(opened?.$2, 'canonical:/Comic/Paper Garden/');
      expect(controller.directory, '/Comic/');
      expect(controller.openedDirectories, isEmpty);
      expect(find.text('PDF'), findsOneWidget);
      expect(find.textContaining('3 files'), findsNothing);
    },
  );

  testWidgets(
    'quick tap recognizes an uncached PDF collection before navigation',
    (tester) async {
      final controller = _BrowserController()
        ..resolvedKind = CloudHomeItemKind.pdfCollection;
      String? opened;
      await _show(tester, controller, onOpenComic: (_, id) => opened = id);
      await tester.tap(find.text('Folder0'));
      await tester.pumpAndSettle();
      expect(opened, 'canonical:/Comic/Folder0/');
      expect(controller.openedDirectories, isEmpty);
      expect(controller.directory, '/Comic/');
    },
  );

  testWidgets('single-book folder opens the contained archive path', (
    tester,
  ) async {
    final controller = _BrowserController()
      ..resolvedKind = CloudHomeItemKind.comicFile
      ..resolvedComicEntry = const RemoteEntry(
        name: 'book.cbz',
        path: '/Comic/Folder0/book.cbz',
        isDirectory: false,
      );
    (CloudHomeItem, String)? opened;
    await _show(
      tester,
      controller,
      onOpenComic: (item, id) => opened = (item, id),
    );

    await tester.tap(find.text('Folder0'));
    await tester.pumpAndSettle();

    expect(opened?.$1.path, '/Comic/Folder0/');
    expect(opened?.$1.comicPath, '/Comic/Folder0/book.cbz');
    expect(opened?.$2, 'canonical:/Comic/Folder0/book.cbz');
    expect(controller.openedDirectories, isEmpty);
    expect(controller.directory, '/Comic/');
  });

  testWidgets('changing directory discards an obsolete recognition result', (
    tester,
  ) async {
    final gate = Completer<CloudHomeItem?>();
    final controller = _BrowserController()..resolveGate = gate;
    var opened = false;
    await _show(tester, controller, onOpenComic: (_, id) => opened = true);
    await tester.tap(find.text('Folder0'));
    await tester.pump();
    controller.current = '/Comic/Elsewhere/';
    controller.notifyListeners();
    gate.complete(
      const CloudHomeItem(
        entry: RemoteEntry(
          name: 'Folder0',
          path: '/Comic/Folder0/',
          isDirectory: true,
        ),
        kind: CloudHomeItemKind.pdfCollection,
      ),
    );
    await tester.pumpAndSettle();
    expect(opened, isFalse);
    expect(controller.openedDirectories, isEmpty);
  });

  testWidgets('hidden and restored Home does not open a pending old item', (
    tester,
  ) async {
    final gate = Completer<CloudHomeItem?>();
    final controller = _BrowserController()..resolveGate = gate;
    final active = ValueNotifier(true);
    addTearDown(controller.dispose);
    addTearDown(active.dispose);
    var opened = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: active,
            builder: (_, visible, _) => CloudHomeView(
              controller: controller,
              isActive: visible,
              onOpenComic: (_, id) => opened = true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Folder0'));
    await tester.pump();
    active.value = false;
    await tester.pump();
    active.value = true;
    await tester.pump();
    gate.complete(
      const CloudHomeItem(
        entry: RemoteEntry(
          name: 'Folder0',
          path: '/Comic/Folder0/',
          isDirectory: true,
        ),
        kind: CloudHomeItemKind.pdfCollection,
      ),
    );
    await tester.pumpAndSettle();
    expect(opened, isFalse);
    expect(controller.openedDirectories, isEmpty);
  });

  testWidgets(
    'Home settings select imported libraries without selecting accounts again',
    (tester) async {
      final controller = _BrowserController()
        ..availableLibraries = const [
          _demoLibrary,
          RemoteLibrary(
            id: 'second',
            sourceKey: 'second-source',
            accountId: 'different-account',
            directories: ['/Books/', '/Magazine/'],
            name: 'Second library',
          ),
        ];
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    showCloudHomeSettings(context, controller: controller),
                child: const Text('Configure'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Configure'));
      await tester.pumpAndSettle();
      expect(find.text('Comic Library'), findsOneWidget);
      expect(find.text('Comic library home'), findsOneWidget);
      expect(find.text('Cloud Storage Account'), findsNothing);
      expect(find.text('Add Cloud Storage Account'), findsNothing);
      await tester.tap(find.byKey(const Key('cloud-home-library')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Second library').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('cloud-home-start-directory')));
      await tester.pumpAndSettle();
      expect(controller.directoryQueries, [
        (libraryId: 'second', directory: null),
      ]);
      expect(find.text('Books'), findsOneWidget);
      expect(find.text('Magazine'), findsOneWidget);
      expect(find.text('Server root'), findsNothing);
      await tester.tap(find.byKey(const Key('cloud-home-select-start-page')));
      await tester.pumpAndSettle();
      expect(find.text('Comic library home'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('unmounted Home guides to imported libraries', (tester) async {
    final controller = _BrowserController()..mounted = false;
    await _show(tester, controller);
    expect(find.text('Choose an imported comic library'), findsOneWidget);
    expect(find.text('Select a cloud folder'), findsNothing);
    expect(find.byType(GridView), findsNothing);
  });

  testWidgets(
    'writes synthetic bookshelf previews for CI visual review',
    (tester) async {
      final output = Platform.environment['CLOUD_HOME_CAPTURE_DIR']!;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final previousView = appdata.settings['homeView'];
      appdata.settings['homeView'] = 'cloud';
      addTearDown(() => appdata.settings['homeView'] = previousView);
      final scratch = Directory.systemTemp.createTempSync(
        'cloud-bookshelf-preview-',
      );
      addTearDown(() async => scratch.delete(recursive: true));
      final covers = await tester.runAsync(() async {
        await _loadPreviewFont();
        return _writeSyntheticCovers(scratch);
      });
      if (covers == null) {
        throw StateError('CI synthetic cover generation did not complete');
      }
      final controller = _BrowserController()
        ..customItems = [
          for (var i = 0; i < 24; i++)
            CloudHomeItem(
              entry: RemoteEntry(
                name: _previewTitles[i % _previewTitles.length],
                path: '/Comic/Book$i/',
                isDirectory: true,
              ),
              kind: i % 4 == 0
                  ? CloudHomeItemKind.directory
                  : CloudHomeItemKind.pdfCollection,
              cover: 'file://${covers[i % covers.length]}',
            ),
        ];
      addTearDown(controller.dispose);
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      final imageContext = tester.element(find.byType(SizedBox).first);
      await tester.runAsync(() async {
        for (final item in controller.items) {
          await precacheImage(
            CachedImageProvider(
              item.cover!,
              sourceKey: controller.sourceKey,
              cid: controller.comicIdFor(item.path),
            ),
            imageContext,
          );
        }
      });
      for (final configuration in [
        (
          size: const Size(360, 720),
          scale: 1.0,
          name: 'cloud-bookshelf-360.png',
        ),
        (
          size: const Size(600, 960),
          scale: 1.0,
          name: 'cloud-bookshelf-600.png',
        ),
        (
          size: const Size(640, 360),
          scale: 2.0,
          name: 'cloud-bookshelf-landscape-large.png',
        ),
      ]) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = configuration.size;
        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              fontFamily: 'BookshelfPreview',
              colorScheme: ColorScheme.fromSeed(
                seedColor: const Color(0xff466a64),
              ),
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(configuration.scale)),
              child: child!,
            ),
            home: RepaintBoundary(
              key: boundaryKey,
              child: Scaffold(
                appBar: AppBar(title: const Text('Home')),
                body: HomePage(cloudController: controller),
                bottomNavigationBar: NavigationBar(
                  destinations: const [
                    NavigationDestination(
                      icon: Icon(Icons.home_outlined),
                      label: 'Home',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.library_books_outlined),
                      label: 'Library',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.settings_outlined),
                      label: 'Settings',
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        if (configuration.scale == 1) {
          final grid = tester.widget<GridView>(find.byType(GridView));
          final delegate =
              grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
          expect(
            delegate.crossAxisCount,
            configuration.size.width == 360 ? 3 : 4,
          );
          expect(
            (grid.childrenDelegate as SliverChildBuilderDelegate).childCount,
            configuration.size.width == 360 ? 6 : 8,
          );
        }
        final boundary =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final directory = Directory(output)..createSync(recursive: true);
          await File(
            '${directory.path}/${configuration.name}',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
        if (configuration.size.width == 360 && configuration.scale == 1) {
          await tester.tap(find.byKey(const Key('cloud-home-next')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('cloud-entry-/Comic/Book0/')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('cloud-entry-/Comic/Book6/')),
            findsOneWidget,
          );
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    },
    skip: Platform.environment['CLOUD_HOME_CAPTURE_DIR'] == null,
  );
}

const _previewTitles = [
  'Sky Atlas',
  'Paper Garden',
  'Night Train',
  'Quiet Harbor',
  'Blue Orbit',
  'Morning Light',
];

Future<void> _loadPreviewFont() async {
  final flutterRoots = <String>{
    if (Platform.environment['FLUTTER_ROOT'] case final String path)
      if (path.isNotEmpty) path,
  };
  // flutter_tester does not support Isolate.resolvePackageUri. Pub's generated
  // package configuration identifies the SDK without an isolate runtime API.
  final packageConfig = File('.dart_tool/package_config.json');
  if (packageConfig.existsSync()) {
    final configuration = jsonDecode(await packageConfig.readAsString());
    if (configuration is Map && configuration['packages'] is List) {
      for (final package
          in (configuration['packages'] as List).whereType<Map>()) {
        if (package['name'] != 'flutter' || package['rootUri'] is! String) {
          continue;
        }
        final packageRoot = packageConfig.absolute.uri.resolve(
          package['rootUri'] as String,
        );
        if (packageRoot.scheme == 'file') {
          flutterRoots.add(Directory.fromUri(packageRoot).parent.parent.path);
        }
        break;
      }
    }
  }
  final candidates = [
    for (final flutter in flutterRoots)
      '$flutter/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
  ];
  final file = candidates
      .map(File.new)
      .where((file) => file.existsSync())
      .firstOrNull;
  if (file == null) {
    throw StateError(
      'CI Roboto font was not found at: ${candidates.join(', ')}',
    );
  }
  final loader = FontLoader('BookshelfPreview')
    ..addFont(Future.value(ByteData.sublistView(await file.readAsBytes())));
  await loader.load();
  final iconFont = flutterRoots
      .map(
        (flutter) => File(
          '$flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
        ),
      )
      .where((file) => file.existsSync())
      .firstOrNull;
  if (iconFont == null) {
    throw StateError(
      'CI MaterialIcons font was not found under SDK roots: ${flutterRoots.join(', ')}',
    );
  }
  final icons = FontLoader('MaterialIcons')
    ..addFont(Future.value(ByteData.sublistView(await iconFont.readAsBytes())));
  await icons.load();
}

Future<List<String>> _writeSyntheticCovers(Directory directory) async {
  const palette = [
    Color(0xff8ab9ab),
    Color(0xffe7c680),
    Color(0xffb3c5d3),
    Color(0xffbf8c7e),
    Color(0xff778fa4),
    Color(0xffd9d0b7),
  ];
  final paths = <String>[];
  for (var i = 0; i < palette.length; i++) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 240, 320),
      Paint()..color = palette[i],
    );
    canvas.drawCircle(
      Offset(155, 183 + i * 5),
      66,
      Paint()..color = const Color(0xfff7ead5).withValues(alpha: .75),
    );
    canvas.drawRect(
      Rect.fromLTWH(31 + i * 4, 152, 49, 168),
      Paint()..color = const Color(0xff244e4c).withValues(alpha: .75),
    );
    canvas.drawRect(
      Rect.fromLTWH(100 + i * 3, 222, 31, 98),
      Paint()..color = const Color(0xff244e4c).withValues(alpha: .55),
    );
    final title = TextPainter(
      text: TextSpan(
        text: _previewTitles[i].toUpperCase().replaceFirst(' ', '\n'),
        style: const TextStyle(
          fontFamily: 'BookshelfPreview',
          color: Color(0xff172d2b),
          fontSize: 34,
          fontWeight: FontWeight.w700,
          height: 1,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 218);
    title.paint(canvas, const Offset(15, 17));
    final picture = recorder.endRecording();
    final image = await picture.toImage(240, 320);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('${directory.path}/cover-$i.png');
    await file.writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
    picture.dispose();
    paths.add(file.path);
  }
  return paths;
}

Future<void> _show(
  WidgetTester tester,
  _BrowserController controller, {
  bool active = true,
  double scale = 1,
  Size size = const Size(360, 640),
  void Function(CloudHomeItem item, String comicId)? onOpenComic,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          padding: const EdgeInsets.only(bottom: 24),
          textScaler: TextScaler.linear(scale),
        ),
        child: Scaffold(
          body: CloudHomeView(
            controller: controller,
            isActive: active,
            onOpenComic: onOpenComic,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  addTearDown(controller.dispose);
}

const _demoLibrary = RemoteLibrary(
  id: 'demo',
  sourceKey: 'test-cloud-home',
  accountId: 'test',
  directories: ['/Comic/'],
  name: 'Demo library',
);

CloudHomeItem _testFolderItem(
  String name,
  String path, {
  required String eTag,
}) => CloudHomeItem(
  entry: RemoteEntry(name: name, path: path, isDirectory: true, eTag: eTag),
  kind: CloudHomeItemKind.directory,
);

CloudHomeItem _leafItem({
  required String name,
  required String path,
  required CloudHomeItemKind kind,
  String? displayName,
}) => CloudHomeItem(
  entry: RemoteEntry(
    name: name,
    path: path,
    isDirectory:
        kind == CloudHomeItemKind.directory ||
        kind == CloudHomeItemKind.imageComic ||
        kind == CloudHomeItemKind.pdfCollection,
  ),
  kind: kind,
  displayName: displayName,
);

Future<void> _showLeafShelf(
  WidgetTester tester,
  _BrowserController controller, {
  required double textScale,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(674, 896);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: Row(
          children: [
            const SizedBox(width: 72, child: ColoredBox(color: Colors.black12)),
            Expanded(
              child: Column(
                children: [
                  SizedBox(
                    height: 92,
                    child: Builder(
                      builder: (context) => Align(
                        alignment: Alignment.bottomRight,
                        child: IconButton(
                          key: const Key('open-cloud-settings-test'),
                          tooltip: 'Configure Cloud Home',
                          icon: const Icon(Icons.settings_outlined),
                          onPressed: () => showCloudHomeSettings(
                            context,
                            controller: controller,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Expanded(child: HomePage(cloudController: controller)),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

class _BrowserController extends CloudHomeController {
  bool mounted = true;
  List<RemoteLibrary> availableLibraries = const [_demoLibrary];
  List<CloudHomeItem>? customItems;
  final openedDirectories = <String>[];
  final directoryQueries = <({String libraryId, String? directory})>[];

  @override
  List<RemoteLibrary> get libraries => availableLibraries;
  @override
  RemoteLibrary? get mountedLibrary =>
      mounted ? availableLibraries.first : null;
  @override
  CloudHomeLibraryMount? get mount =>
      mounted ? const CloudHomeLibraryMount(libraryId: 'demo') : null;
  @override
  bool get isVirtualLibraryRoot => current.isEmpty;
  @override
  String comicIdFor(String absolutePath) => 'canonical:$absolutePath';
  @override
  Future<List<RemoteEntry>> listLibraryDirectories(
    String libraryId, {
    String? directory,
  }) async {
    directoryQueries.add((libraryId: libraryId, directory: directory));
    final library = availableLibraries.firstWhere(
      (library) => library.id == libraryId,
    );
    return [
      for (final root in library.directories)
        RemoteEntry(
          name: root.split('/').where((part) => part.isNotEmpty).last,
          path: root,
          isDirectory: true,
        ),
    ];
  }

  String current = '/Comic/';
  final preloads = <({int start, int count})>[];
  final preloadTargets = <List<String>>[];
  final overrides = <String, CloudHomeDirectoryOverride>{};
  Completer<void>? gate;
  Completer<CloudHomeItem?>? resolveGate;
  CloudHomeItemKind? resolvedKind;
  RemoteEntry? resolvedComicEntry;
  CloudHomeImportProgress? progress;

  @override
  Future<CloudHomeItem?> resolveItemForOpen(CloudHomeItem item) async =>
      resolveGate != null
      ? await resolveGate!.future
      : item.copyWith(kind: resolvedKind, comicEntry: resolvedComicEntry);

  @override
  Future<void> initialize() async {}

  @override
  RemoteLocation get location =>
      const RemoteLocation(accountId: 'test', directory: '/Comic/');
  @override
  String get directory => current;
  @override
  String get sourceKey => 'test-cloud-home';
  @override
  CloudHomeImportProgress? get importProgress => progress;
  @override
  bool get canGoUp => current != '/Comic/';
  @override
  bool get isLoading => false;
  @override
  bool get isRefreshing => false;
  @override
  String? get error => null;
  @override
  List<CloudHomeItem> get items =>
      customItems ??
      (current == '/Comic/'
          ? List.generate(
              30,
              (i) => CloudHomeItem(
                entry: RemoteEntry(
                  name: 'Folder$i',
                  path: '/Comic/Folder$i/',
                  isDirectory: true,
                ),
                kind: CloudHomeItemKind.directory,
              ),
            )
          : [
              for (final name in [
                'original_chapter9.pdf',
                'original_chapter8.pdf',
                'notes.txt',
              ])
                CloudHomeItem(
                  entry: RemoteEntry(
                    name: name,
                    path: '$current$name',
                    isDirectory: false,
                  ),
                  kind: name.endsWith('.pdf')
                      ? CloudHomeItemKind.comicFile
                      : CloudHomeItemKind.unsupported,
                ),
            ]);

  @override
  Future<void> preload({required int start, required int count}) async {
    preloads.add((start: start, count: count));
    preloadTargets.add(
      items.skip(start).take(count).map((item) => item.path).toList(),
    );
    await gate?.future;
  }

  @override
  Future<void> openDirectory(String path) async {
    openedDirectories.add(path);
    current = path;
    notifyListeners();
  }

  @override
  Future<void> goUp() => openDirectory('/Comic/');
  @override
  Future<void> refresh() async => notifyListeners();
  @override
  CloudHomeDirectoryOverride directoryOverride(String path) =>
      overrides[path] ?? CloudHomeDirectoryOverride.automatic;
  @override
  Future<void> setDirectoryOverride(
    String path,
    CloudHomeDirectoryOverride value,
  ) async {
    overrides[path] = value;
    notifyListeners();
  }
}
