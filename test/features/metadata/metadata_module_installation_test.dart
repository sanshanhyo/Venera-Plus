import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_plus/features/metadata/metadata_module.dart';
import 'package:venera_plus/features/metadata/metadata_module_installation.dart';
import 'package:venera_plus/features/metadata/metadata_models.dart';
import 'package:venera_plus/features/metadata/metadata_service.dart';

void main() {
  testWidgets('catalog lists plugins and installs only on confirmation', (
    tester,
  ) async {
    final service = _Service();
    await tester.pumpWidget(
      MaterialApp(home: MetadataModuleInstallationPage(service: service)),
    );
    await tester.pumpAndSettle();
    expect(find.text('E-Hentai'), findsOneWidget);
    expect(find.text('JMComic'), findsOneWidget);
    expect(service.installs, isEmpty);
    await tester.tap(find.byKey(const Key('metadata-install-ehentai')));
    await tester.pumpAndSettle();
    expect(service.installs, [MetadataProviderId.ehentai]);
    expect(find.text('Installed'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const Key('metadata-install-ehentai')),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const Key('metadata-install-jmcomic')),
          )
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('failed installation remains available to retry', (tester) async {
    final service = _Service()..fail = true;
    await tester.pumpWidget(
      MaterialApp(home: MetadataModuleInstallationPage(service: service)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('metadata-install-ehentai')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('metadata-install-error')), findsOneWidget);
    expect(find.text('Installed'), findsNothing);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const Key('metadata-install-ehentai')),
          )
          .onPressed,
      isNotNull,
    );
  });
}

class _Service implements MetadataService {
  bool fail = false;
  final installs = <MetadataProviderId>[];
  @override
  Future<Set<MetadataProviderId>> installedModuleProviders() async => {};
  @override
  Future<List<MetadataModuleCatalogItem>> availableModules() async => [
    const MetadataModuleCatalogItem(id: 'ehentai', version: 1, apiVersion: 1),
    const MetadataModuleCatalogItem(id: 'jmcomic', version: 1, apiVersion: 1),
  ];
  @override
  Future<int> installModule(MetadataProviderId provider) async {
    installs.add(provider);
    if (fail) throw Exception('Invalid metadata module package.');
    return 1;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
