import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_plus/features/settings/reader.dart';
import 'package:venera_plus/features/settings/setting_components.dart';
import 'package:venera_plus/foundation/appdata.dart';
import 'package:venera_plus/foundation/volume_navigation.dart';

void main() {
  const volumeChannel = EventChannel('venera/volume');
  late Map<String, dynamic> previousSettings;

  setUp(() {
    previousSettings =
        jsonDecode(jsonEncode(appdata.toJson()['settings']))
            as Map<String, dynamic>;
    appdata.settings['comicSpecificSettings'] = <String, dynamic>{};
    appdata.settings['deviceSpecificSettings'] = <String, dynamic>{};
    appdata.settings['deviceId'] = '';
    appdata.settings['readerMode'] = 'galleryLeftToRight';
    appdata.settings['autoReaderMode'] = false;
    appdata.settings['readerScreenPicNumberForLandscape'] = 1;
    appdata.settings['readerScreenPicNumberForPortrait'] = 1;
    appdata.settings['showSingleImageOnFirstPage'] = false;
    appdata.settings['eInkRefreshEnabled'] = true;
    appdata.settings['eInkRefreshDuration'] = 300;
    appdata.settings['eInkRefreshInterval'] = 1;
    appdata.settings['eInkRefreshStyle'] = 'black';
    VolumePageScope.debugPlatformSupportedOverride = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(
          volumeChannel.name,
          (_) => Future.value(volumeChannel.codec.encodeSuccessEnvelope(null)),
        );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(volumeChannel.name, null);
    VolumePageScope.debugPlatformSupportedOverride = null;
    appdata.settings.replaceAll(previousSettings);
  });

  Future<void> settleVolumeNavigation(WidgetTester tester) async {
    await tester.pumpAndSettle();
    if (VolumePageScope.debugSynchronizationPending) {
      await tester.runAsync(() => Future<void>.value());
      await tester.pumpAndSettle();
    }
    expect(VolumePageScope.debugSynchronizationPending, isFalse);
  }

  Future<void> emitVolumeDown(WidgetTester tester) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      volumeChannel.name,
      const StandardMethodCodec().encodeSuccessEnvelope(2),
      (_) {},
    );
    await tester.pump();
  }

  testWidgets('Reading settings owns volume scrolling until dismissed', (
    tester,
  ) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    var readerNext = 0;
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        navigatorObservers: [VolumeNavigationObserver()],
        home: VolumePageScope(
          onPrevious: () {},
          onNext: () => readerNext++,
          child: const Scaffold(body: Center(child: Text('Reader'))),
        ),
      ),
    );
    await settleVolumeNavigation(tester);
    await emitVolumeDown(tester);
    expect(readerNext, 1);

    readerNext = 0;
    navigatorKey.currentState!.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: ReaderSettings()),
      ),
    );
    await settleVolumeNavigation(tester);
    expect(tester.takeException(), isNull);

    final modeSwitch = tester.widget<SwitchSetting>(
      find.byWidgetPredicate(
        (widget) =>
            widget is SwitchSetting &&
            widget.settingKey == 'eInkRefreshEnabled',
        skipOffstage: false,
      ),
    );
    expect(modeSwitch.title, 'Reduced refresh and volume key controls');
    expect(modeSwitch.subtitle, isNull);

    final scrollController = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    final startOffset = scrollController.offset;
    await emitVolumeDown(tester);
    await tester.pumpAndSettle();
    expect(scrollController.offset, greaterThan(startOffset));
    expect(readerNext, 0);
    expect(tester.takeException(), isNull);

    navigatorKey.currentState!.pop();
    await settleVolumeNavigation(tester);
    expect(tester.takeException(), isNull);
    await emitVolumeDown(tester);
    expect(readerNext, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await settleVolumeNavigation(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disabling E-Ink scrolling releases the volume listener', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [VolumeNavigationObserver()],
        home: const Scaffold(body: ReaderSettings()),
      ),
    );
    await settleVolumeNavigation(tester);
    expect(tester.takeException(), isNull);

    final scrollController = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    await emitVolumeDown(tester);
    await tester.pumpAndSettle();
    expect(scrollController.offset, greaterThan(0));

    appdata.settings['eInkRefreshEnabled'] = false;
    await settleVolumeNavigation(tester);
    final disabledOffset = scrollController.offset;
    await emitVolumeDown(tester);
    expect(scrollController.offset, disabledOffset);
    await tester.pumpWidget(const SizedBox.shrink());
    await settleVolumeNavigation(tester);
    expect(tester.takeException(), isNull);
  });
}
