import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_plus/components/pop_up_widget.dart';
import 'package:venera_plus/features/metadata/metadata_connection_settings.dart';
import 'package:venera_plus/features/metadata/metadata_models.dart';
import 'package:venera_plus/features/metadata/metadata_service.dart';

void main() {
  testWidgets('EH tests draft configuration and saves only on confirmation', (
    tester,
  ) async {
    final service = _Service();
    await _pump(tester, service, MetadataProviderId.ehentai);
    await tester.enterText(
      find.byKey(const Key('metadata-service-address')),
      'https://api.example/api.php',
    );
    await _tap(tester, 'metadata-service-test');
    expect(service.tests.single, [
      MetadataProviderId.ehentai,
      'https://api.example/api.php',
      null,
      null,
    ]);
    expect(service.ehApiUrl, 'https://api.e-hentai.org/api.php');
    expect(service.saves, 0);
    expect(find.text('Connection successful'), findsOneWidget);
    await _tap(tester, 'metadata-service-save');
    expect(service.ehApiUrl, 'https://api.example/api.php');
    expect(service.saves, 1);
  });

  testWidgets('JMComic tests both draft addresses without saving', (
    tester,
  ) async {
    final service = _Service();
    await _pump(tester, service, MetadataProviderId.jmcomic);
    expect(find.text('JMComic'), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('metadata-service-address')),
      'https://jm.example',
    );
    await tester.enterText(
      find.byKey(const Key('metadata-service-cover-address')),
      'https://cover.example',
    );
    await _tap(tester, 'metadata-service-test');
    expect(service.tests.single, [
      MetadataProviderId.jmcomic,
      null,
      'https://jm.example',
      'https://cover.example',
    ]);
    expect(service.saves, 0);
    await _tap(tester, 'metadata-service-save');
    expect(service.jmBaseUrl, 'https://jm.example');
    expect(service.jmCoverBaseUrl, 'https://cover.example');
  });

  testWidgets(
    'updating a module leaves draft settings unsaved and reports failures',
    (tester) async {
      final service = _Service();
      await _pump(tester, service, MetadataProviderId.ehentai);
      await tester.enterText(
        find.byKey(const Key('metadata-service-address')),
        'https://draft.example/api.php',
      );
      await _tap(tester, 'metadata-service-update-module');
      expect(service.updates, [MetadataProviderId.ehentai]);
      expect(service.saves, 0);
      expect(service.ehApiUrl, 'https://api.e-hentai.org/api.php');
      expect(find.text('Metadata module updated'), findsOneWidget);
      service.updateError = Exception(
        'Metadata module download failed. Please try again.',
      );
      await _tap(tester, 'metadata-service-update-module');
      expect(
        find.text('Metadata module download failed. Please try again.'),
        findsOneWidget,
      );
      expect(service.saves, 0);
    },
  );

  testWidgets(
    'removing a plugin closes its root popup and preserves the underlying page',
    (tester) async {
      final service = _Service();
      var changes = 0;
      var taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  TextButton(
                    key: const Key('open-plugin'),
                    onPressed: () => showPopUpWidget(
                      context,
                      MetadataConnectionSettingsPage(
                        provider: MetadataProviderId.ehentai,
                        service: service,
                        onChanged: () => changes++,
                      ),
                    ),
                    child: const Text('Open plugin'),
                  ),
                  TextButton(
                    key: const Key('underlying-action'),
                    onPressed: () => taps++,
                    child: const Text('Underlying page'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('open-plugin')));
      await tester.pumpAndSettle();
      expect(find.byType(PopupIndicatorWidget), findsOneWidget);
      await _tap(tester, 'metadata-service-uninstall-module');
      expect(find.byType(MetadataConnectionSettingsPage), findsNothing);
      expect(find.byType(PopupIndicatorWidget), findsNothing);
      expect(find.byType(AnimatedModalBarrier), findsNothing);
      await tester.tap(find.byKey(const Key('underlying-action')));
      await tester.pump();
      expect(taps, 1);
      expect(changes, 0);
      expect(service.removed, [MetadataProviderId.ehentai]);
      expect(service.saves, 0);
    },
  );

  testWidgets('test failure is visible and pending tests disable edits', (
    tester,
  ) async {
    final service = _Service()..pending = Completer<void>();
    await _pump(tester, service, MetadataProviderId.ehentai);
    await tester.tap(find.byKey(const Key('metadata-service-test')));
    await tester.pump();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('metadata-service-address')))
          .enabled,
      isFalse,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('metadata-service-save')))
          .onPressed,
      isNull,
    );
    service.pending!.completeError(
      Exception('Metadata source refused access.'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Metadata source refused access.'), findsOneWidget);
    expect(service.saves, 0);
  });

  testWidgets('leaving during connection test safely ignores completion', (
    tester,
  ) async {
    final service = _Service()..pending = Completer<void>();
    await _pump(tester, service, MetadataProviderId.ehentai);
    await tester.tap(find.byKey(const Key('metadata-service-test')));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    service.pending!.complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}

Future<void> _pump(
  WidgetTester tester,
  _Service service,
  MetadataProviderId provider,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: MetadataConnectionSettingsPage(
        provider: provider,
        service: service,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String key) async {
  final finder = find.byKey(Key(key));
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

class _Service implements MetadataService {
  @override
  String ehApiUrl = 'https://api.e-hentai.org/api.php';
  @override
  String jmBaseUrl = 'https://18comic.vip';
  @override
  String jmCoverBaseUrl = 'https://images.example';
  int saves = 0;
  final removed = <MetadataProviderId>[];
  @override
  Future<void> uninstallModule(MetadataProviderId provider) async {
    removed.add(provider);
  }

  final updates = <MetadataProviderId>[];
  Object? updateError;
  final tests = <List<Object?>>[];
  Completer<void>? pending;

  @override
  Future<void> updateModule(MetadataProviderId provider) async {
    updates.add(provider);
    if (updateError != null) throw updateError!;
  }

  @override
  Future<void> configureEh({String? apiUrl}) async {
    ehApiUrl = apiUrl!;
    saves++;
  }

  @override
  Future<void> configureJm({
    required String baseUrl,
    required String coverBaseUrl,
  }) async {
    jmBaseUrl = baseUrl;
    jmCoverBaseUrl = coverBaseUrl;
    saves++;
  }

  @override
  Future<void> testConnection(
    MetadataProviderId provider, {
    String? ehApiUrl,
    String? jmBaseUrl,
    String? jmCoverBaseUrl,
  }) async {
    tests.add([provider, ehApiUrl, jmBaseUrl, jmCoverBaseUrl]);
    await pending?.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
