import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_plus/features/settings/appearance.dart';
import 'package:venera_plus/features/settings/navigation_visibility_settings.dart';
import 'package:venera_plus/foundation/app.dart';
import 'package:venera_plus/foundation/appdata.dart';
import 'package:venera_plus/foundation/navigation_visibility.dart';

void main() {
  late Map<String, dynamic> previousSettings;
  late String previousDataPath;
  late String previousCachePath;
  late Directory directory;
  late Directory fallbackDirectory;

  setUpAll(() async {
    fallbackDirectory = await Directory.systemTemp.createTemp(
      'navigation-visibility-fallback-',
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
    directory = Directory.systemTemp.createTempSync('navigation-visibility-');
    App.dataPath = directory.path;
    App.cachePath = directory.path;
    appdata.settings.replaceAll({
      ...previousSettings,
      'deviceId': '',
      'deviceSpecificSettings': <String, dynamic>{},
      'navigationVisibility': <String, bool>{},
      'language': 'en-US',
    });
  });

  tearDown(() async {
    appdata.settings.replaceAll(previousSettings);
    App.dataPath = previousDataPath;
    App.cachePath = previousCachePath;
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  test(
    'visibility defaults to enabled and persists each entry independently',
    () async {
      expect(appdata.settings['settingsNavigationPosition'], 'normal');
      expect(appdata.settings['showHistoryNavigationEntry'], isFalse);
      expect(NavigationEntry.values.every(isNavigationEntryVisible), isTrue);

      await setNavigationEntryVisible(NavigationEntry.home, false);
      await setNavigationEntryVisible(NavigationEntry.libraryLocal, false);

      expect(isNavigationEntryVisible(NavigationEntry.home), isFalse);
      expect(isNavigationEntryVisible(NavigationEntry.libraryLocal), isFalse);
      expect(isNavigationEntryVisible(NavigationEntry.library), isTrue);
      expect(isNavigationEntryVisible(NavigationEntry.homeCloud), isTrue);

      final persisted =
          jsonDecode(File('${directory.path}/appdata.json').readAsStringSync())
              as Map<String, dynamic>;
      expect(persisted['settings'][navigationVisibilitySetting], {
        'home': false,
        'libraryLocal': false,
      });
    },
  );

  testWidgets(
    'appearance route opens navigation controls and remains open when toggled',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: AppearanceSettings())),
      );
      await tester.pumpAndSettle();
      final settingsPosition = find.byKey(
        const Key('settings-navigation-position'),
      );
      await tester.scrollUntilVisible(settingsPosition, 300, maxScrolls: 20);
      await tester.pumpAndSettle();
      expect(settingsPosition, findsOneWidget);
      expect(
        find.byKey(const Key('show-history-navigation-entry')),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        find.byKey(const Key('navigation-visibility-settings')),
        -300,
        maxScrolls: 20,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('navigation-visibility-settings')));
      await tester.pumpAndSettle();

      expect(find.byType(NavigationVisibilitySettings), findsOneWidget);
      expect(find.text('Always visible'), findsNothing);
      final homeSwitch = find.byKey(const ValueKey('navigation-entry-home'));
      expect(tester.widget<SwitchListTile>(homeSwitch).value, isTrue);
      await tester.tap(homeSwitch);
      await tester.pumpAndSettle();

      expect(find.byType(NavigationVisibilitySettings), findsOneWidget);
      expect(tester.widget<SwitchListTile>(homeSwitch).value, isFalse);
      expect(isNavigationEntryVisible(NavigationEntry.home), isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
