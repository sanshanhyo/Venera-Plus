import 'dart:async';
import '../../support/metadata_module_fixtures.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:venera_plus/features/comic_source/comic_source.dart';
import 'package:venera_plus/features/local_comics/local.dart';
import 'package:venera_plus/features/local_comics/download.dart';
import 'package:venera_plus/features/local_comics/import_export/comic_export.dart';
import 'package:venera_plus/features/metadata/metadata_models.dart';
import 'package:venera_plus/features/metadata/metadata_module.dart';
import 'package:venera_plus/features/metadata/metadata_providers.dart';
import 'package:venera_plus/features/metadata/metadata_service.dart';
import 'package:venera_plus/features/metadata/metadata_store.dart';
import 'package:venera_plus/foundation/app.dart';
import 'package:venera_plus/foundation/comic_type.dart';
import 'package:venera_plus/foundation/cache_manager.dart';
import 'package:venera_plus/foundation/res.dart';
import 'package:venera_plus/network/images.dart';

const _reference = MetadataReference(
  provider: MetadataProviderId.ehentai,
  id: '42424242',
  token: 'abcdef0123',
  sourceUrl: 'https://e-hentai.org/g/42424242/abcdef0123/',
);

MetadataResult _result({String title = 'Sample title', String? coverUrl}) =>
    MetadataResult(
      reference: _reference,
      title: title,
      authors: const ['Sample artist'],
      tags: const {
        'language': ['japanese'],
        'group': ['Sample studio'],
      },
      coverUrl: coverUrl,
      fetchedAt: DateTime.utc(2026, 10, 30),
    );

ComicDetails _details() => ComicDetails.fromJson({
  'title': 'Original title',
  'subtitle': 'Original author',
  'cover': 'original-cover',
  'description': 'Original description',
  'tags': {
    'author': ['Original author'],
    'original': ['kept'],
  },
  'chapters': {'chapter-1': 'Original chapter'},
  'chapterPageCounts': {'chapter-1': 3},
  'chapterGroups': {'chapter-1': 'Original group'},
  'sourceKey': 'webdav-test',
  'comicId': '/books/sample.cbz',
  'externalIds': {'bangumi': '123'},
  'maxPage': 3,
  'url': 'https://storage.example/books/sample.cbz',
  'stars': 4.0,
});

ComicSource _metadataSource({LoadComicFunc? loadInfo, String filePath = ''}) =>
    ComicSource(
      'Metadata Test Source',
      'webdav-test',
      null,
      null,
      null,
      null,
      const [],
      null,
      null,
      loadInfo,
      null,
      null,
      null,
      null,
      filePath,
      'https://storage.example/source.js',
      '1.0.0',
      null,
      null,
      null,
      null,
      null,
      null,
      null,
      null,
      null,
      null,
      null,
      null,
      false,
      false,
      null,
      null,
    );

class _PendingCoverAdapter implements HttpClientAdapter {
  final started = Completer<void>();
  final canceled = Completer<void>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (!started.isCompleted) started.complete();
    final response = Completer<ResponseBody>();
    cancelFuture?.then((_) {
      if (!canceled.isCompleted) canceled.complete();
      if (!response.isCompleted) {
        response.completeError(
          DioException(requestOptions: options, type: DioExceptionType.cancel),
        );
      }
    });
    return response.future;
  }

  @override
  void close({bool force = false}) {}
}

class _Gateway implements MetadataGateway {
  @override
  MetadataReference parseReference(
    String input, {
    MetadataProviderId? provider,
  }) => _reference;

  @override
  Future<MetadataResult> fetch(MetadataReference reference) async => _result();

  @override
  bool isAllowedCoverUri(MetadataProviderId provider, Uri uri) =>
      uri.scheme == 'https' &&
      uri.host == 'covers.example' &&
      uri.userInfo.isEmpty &&
      (!uri.hasPort || uri.port == 443);
}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.respond);
  ResponseBody Function(RequestOptions) respond;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

class _FailingStore extends MetadataStore {
  _FailingStore({required super.databasePath, required super.coverDirectory});
  bool fail = false;
  @override
  void save(MetadataBinding binding) {
    if (fail) throw StateError('Simulated database write failure');
    super.save(binding);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temporary;
  late MetadataStore store;
  late MetadataService service;
  late _Adapter adapter;
  late Uint8List png;

  MetadataService makeService(
    MetadataStore target, {
    MetadataModuleLoader? moduleLoader,
  }) {
    final dio = Dio()..httpClientAdapter = adapter;
    return MetadataService.withDependencies(
      gateway: _Gateway(),
      store: target,
      coverDio: dio,
      moduleLoader: moduleLoader,
      gatewayFactory: (_, _) => _Gateway(),
    );
  }

  setUp(() {
    LocalManager.resetForTesting();
    MetadataStore.resetForTesting();
    temporary = Directory.systemTemp.createTempSync('venera-metadata-');
    App.dataPath = '${temporary.path}/data';
    App.cachePath = '${temporary.path}/cache';
    Directory(App.dataPath).createSync(recursive: true);
    png = Uint8List.fromList(image.encodePng(image.Image(width: 2, height: 3)));
    adapter = _Adapter(
      (_) => ResponseBody.fromBytes(
        png,
        200,
        headers: {
          Headers.contentTypeHeader: ['image/png'],
        },
      ),
    );
    store = MetadataStore(
      databasePath: '${App.dataPath}/metadata_overrides.db',
      coverDirectory: '${App.dataPath}/metadata_covers',
    );
    service = makeService(store);
  });

  tearDown(() {
    ImageDownloader.debugResetSourceImageLoading();
    ComicType.configureSourceKeyResolver(null);
    LocalManager.resetForTesting();
    store.dispose();
    MetadataStore.resetForTesting();
    if (temporary.existsSync()) temporary.deleteSync(recursive: true);
  });

  test(
    'uninstalled plugins cannot make connection or metadata requests',
    () async {
      final modules = FixtureMetadataModuleLoader(installedIds: []);
      final dio = Dio()..httpClientAdapter = adapter;
      service = MetadataService.withDependencies(
        gateway: MetadataProviders(dio: dio, moduleLoader: modules),
        store: store,
        connectionDio: dio,
        moduleLoader: modules,
      );
      await expectLater(
        service.fetch(
          _reference.sourceUrl,
          provider: MetadataProviderId.ehentai,
        ),
        throwsA(isA<MetadataProviderException>()),
      );
      await expectLater(
        service.testConnection(MetadataProviderId.jmcomic),
        throwsA(isA<MetadataProviderException>()),
      );
      expect(adapter.requests, isEmpty);
      expect(await service.installedModuleProviders(), isEmpty);
    },
  );

  test(
    'plugin installation and removal preserve saved metadata and covers',
    () async {
      final modules = FixtureMetadataModuleLoader(installedIds: []);
      service = makeService(store, moduleLoader: modules);
      var changes = 0;
      service.moduleChanges.addListener(() => changes++);
      expect((await service.availableModules()).map((item) => item.id), [
        'ehentai',
        'jmcomic',
      ]);
      expect(await service.installedModuleProviders(), isEmpty);
      expect(changes, 0);
      expect(await service.installModule(MetadataProviderId.ehentai), 1);
      expect(await service.installedModuleProviders(), {
        MetadataProviderId.ehentai,
      });
      expect(changes, 1);
      await service.configureEh(apiUrl: 'https://metadata.example/api.php');
      final saved = await service.save(
        sourceKey: 'local',
        comicId: 'saved',
        result: _result(coverUrl: 'https://covers.example/sample.png'),
        cacheCover: true,
      );
      final coverPath = store.coverFile(saved.binding.coverPath!);
      expect(coverPath.existsSync(), isTrue);
      expect(adapter.requests, hasLength(1));

      await service.uninstallModule(MetadataProviderId.ehentai);
      expect(changes, 2);
      expect(await service.installedModuleProviders(), isEmpty);
      expect(service.ehApiUrl, 'https://metadata.example/api.php');
      expect(service.find('local', 'saved')!.result.title, 'Sample title');
      expect(await service.loadBindingCover(saved.binding), png);
      expect(coverPath.existsSync(), isTrue);
      expect(adapter.requests, hasLength(1));

      store.dispose();
      store = MetadataStore(
        databasePath: '${App.dataPath}/metadata_overrides.db',
        coverDirectory: '${App.dataPath}/metadata_covers',
      );
      service = makeService(store, moduleLoader: modules);
      final reopened = service.find('local', 'saved')!;
      expect(reopened.result.title, 'Sample title');
      expect(await service.loadBindingCover(reopened), png);
      expect(await service.installedModuleProviders(), isEmpty);
      await service.remove('local', 'saved');
      expect(service.find('local', 'saved'), isNull);
    },
  );

  test(
    'metadata persists across reopen and preserves reading and Bangumi identity',
    () async {
      final base = _details();
      await service.save(
        sourceKey: base.sourceKey,
        comicId: base.id,
        result: _result(),
        cacheCover: false,
      );
      expect(adapter.requests, isEmpty);
      final applied = service.applyDetails(base);
      expect(applied.title, 'Sample title');
      expect(applied.subTitle, 'Sample artist');
      expect(applied.description, base.description);
      expect(applied.cover, base.cover);
      expect(applied.tags['author'], ['Sample artist']);
      expect(applied.sourceKey, base.sourceKey);
      expect(applied.id, base.id);
      expect(applied.chapters, same(base.chapters));
      expect(applied.chapterPageCounts, same(base.chapterPageCounts));
      expect(applied.chapterGroups, same(base.chapterGroups));
      expect(applied.maxPage, base.maxPage);
      expect(applied.url, base.url);
      expect(applied.stars, base.stars);
      expect(applied.externalIds, {'bangumi': '123', 'ehentai': '42424242'});
      store.dispose();
      store = MetadataStore(
        databasePath: '${App.dataPath}/metadata_overrides.db',
        coverDirectory: '${App.dataPath}/metadata_covers',
      );
      service = makeService(store);
      expect(
        service.find(base.sourceKey, base.id)!.result.reference.token,
        'abcdef0123',
      );
      expect(service.applyDetails(base).title, 'Sample title');
      expect(adapter.requests, isEmpty);
      await service.remove(base.sourceKey, base.id);
      expect(service.applyDetails(applied), same(base));
    },
  );

  test(
    'disabling cover cache makes zero image requests and memory loads write no files',
    () async {
      final saved = await service.save(
        sourceKey: 'local',
        comicId: '1',
        result: _result(coverUrl: 'https://covers.example/sample.png'),
        cacheCover: false,
      );
      expect(saved.binding.coverPath, isNull);
      expect(adapter.requests, isEmpty);
      final key = store.coverKey(saved.binding)!;
      expect(await service.loadCoverKey(key), png);
      expect(await service.loadCoverKey(key), png);
      expect(adapter.requests, hasLength(2));
      expect(Directory(store.coverDirectory).existsSync(), isFalse);
      expect(Directory('${App.cachePath}/cache').existsSync(), isFalse);
    },
  );

  test(
    'thumbnail override bypasses source configuration and global disk cache',
    () async {
      final saved = await service.save(
        sourceKey: 'webdav-test',
        comicId: '/book',
        result: _result(coverUrl: 'https://covers.example/sample.png'),
        cacheCover: false,
      );
      configureMetadataCoverLoading(service);
      ImageDownloader.configureSourceImageLoading(
        thumbnailLoadingConfig: (_, _) => throw StateError(
          'A local metadata cover must not use source credentials',
        ),
      );
      final events = await ImageDownloader.loadThumbnail(
        store.coverKey(saved.binding)!,
        'webdav-test',
        '/book',
      ).toList();
      expect(events.single.imageBytes, png);
      expect(adapter.requests, hasLength(1));
      expect(Directory('${App.cachePath}/cache').existsSync(), isFalse);
    },
  );

  test(
    'repeated list overlays retain the original comic for persistence',
    () async {
      final base = Comic.fromJson({
        'id': '/book',
        'title': 'Original list title',
        'cover': 'original.jpg',
        'subtitle': 'Original author',
        'tags': ['original:kept'],
        'description': 'Original description',
        'favoriteId': 'network-favorite',
        'stars': 4.5,
        'maxPage': 7,
        'language': 'zh',
      }, 'webdav-test');
      await service.save(
        sourceKey: base.sourceKey,
        comicId: base.id,
        result: _result(coverUrl: 'https://covers.example/sample.png'),
        cacheCover: false,
      );
      final once = store.applyComic(base);
      final twice = store.applyComic(once);
      expect(twice.title, 'Sample title');
      expect(MetadataStore.originalComic(twice), same(base));
      expect(twice.favoriteId, base.favoriteId);
      expect(twice.stars, base.stars);
      expect(twice.maxPage, base.maxPage);
      expect(twice.language, base.language);
      await service.remove(base.sourceKey, base.id);
      expect(store.applyComic(twice), same(base));
    },
  );

  test(
    'thumbnail cancellation reaches a pending metadata cover request',
    () async {
      final pending = _PendingCoverAdapter();
      final dio = Dio()..httpClientAdapter = pending;
      final client = MetadataService.withDependencies(
        gateway: _Gateway(),
        store: store,
        coverDio: dio,
      );
      final saved = await client.save(
        sourceKey: 'webdav-test',
        comicId: '/pending',
        result: _result(coverUrl: 'https://covers.example/pending.png'),
        cacheCover: false,
      );
      configureMetadataCoverLoading(client);
      final stop = Completer<void>();
      final events = ImageDownloader.loadThumbnail(
        store.coverKey(saved.binding)!,
        'webdav-test',
        '/pending',
        stop.future,
      ).toList();
      await pending.started.future.timeout(const Duration(seconds: 5));
      stop.complete();
      await pending.canceled.future.timeout(const Duration(seconds: 1));
      expect(await events.timeout(const Duration(seconds: 1)), isEmpty);
    },
  );

  test(
    'thumbnail timeout cancels its pending metadata cover request',
    () async {
      final pending = _PendingCoverAdapter();
      final dio = Dio()..httpClientAdapter = pending;
      final client = MetadataService.withDependencies(
        gateway: _Gateway(),
        store: store,
        coverDio: dio,
      );
      final saved = await client.save(
        sourceKey: 'webdav-test',
        comicId: '/timeout',
        result: _result(coverUrl: 'https://covers.example/pending.png'),
        cacheCover: false,
      );
      configureMetadataCoverLoading(client);
      final events = ImageDownloader.loadThumbnail(
        store.coverKey(saved.binding)!,
        'webdav-test',
        '/timeout',
      ).toList();
      final failed = expectLater(events, throwsA(isA<TimeoutException>()));
      await pending.started.future.timeout(const Duration(seconds: 5));
      await failed.timeout(const Duration(seconds: 35));
      await pending.canceled.future.timeout(const Duration(seconds: 1));
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );

  test(
    'metadata cancellation closes an already streaming response body',
    () async {
      final streamCanceled = Completer<void>();
      final responseStarted = Completer<void>();
      final body = StreamController<Uint8List>(
        onListen: () => responseStarted.complete(),
        onCancel: () => streamCanceled.complete(),
      );
      adapter.respond = (_) => ResponseBody(
        body.stream,
        200,
        headers: {
          Headers.contentTypeHeader: ['image/png'],
        },
      );
      final stop = CancelToken();
      final future = service.loadCover(
        _result(coverUrl: 'https://covers.example/stream.png'),
        cancelToken: stop,
      );
      final failed = expectLater(
        future,
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      await responseStarted.future.timeout(const Duration(seconds: 5));
      stop.cancel();
      await failed.timeout(const Duration(seconds: 1));
      await streamCanceled.future.timeout(const Duration(seconds: 1));
      await body.close();
    },
  );

  test(
    'cached covers survive reopen and are removed when policy changes or binding is removed',
    () async {
      final result = _result(coverUrl: 'https://covers.example/sample.png');
      var saved = await service.save(
        sourceKey: 'local',
        comicId: '1',
        result: result,
        cacheCover: true,
      );
      final firstFile = store.coverFile(saved.binding.coverPath!);
      expect(firstFile.readAsBytesSync(), png);
      expect(adapter.requests, hasLength(1));
      store.dispose();
      store = MetadataStore(
        databasePath: '${App.dataPath}/metadata_overrides.db',
        coverDirectory: '${App.dataPath}/metadata_covers',
      );
      service = makeService(store);
      expect(await service.loadBindingCover(service.find('local', '1')!), png);
      expect(adapter.requests, hasLength(1));
      saved = await service.save(
        sourceKey: 'local',
        comicId: '1',
        result: result,
        cacheCover: false,
      );
      expect(saved.binding.coverPath, isNull);
      expect(firstFile.existsSync(), isFalse);
      expect(adapter.requests, hasLength(1));
      saved = await service.save(
        sourceKey: 'local',
        comicId: '1',
        result: result,
        cacheCover: true,
      );
      final lastFile = store.coverFile(saved.binding.coverPath!);
      await service.remove('local', '1');
      expect(lastFile.existsSync(), isFalse);
      expect(service.find('local', '1'), isNull);
    },
  );

  test(
    'cover download failure saves metadata with an explicit warning',
    () async {
      adapter.respond = (_) => ResponseBody.fromString('Unavailable', 503);
      final saved = await service.save(
        sourceKey: 'local',
        comicId: '1',
        result: _result(coverUrl: 'https://covers.example/sample.png'),
        cacheCover: true,
      );
      expect(saved.coverError, isNotNull);
      expect(saved.binding.coverPath, isNull);
      expect(saved.binding.cacheCover, isTrue);
      expect(service.find('local', '1')!.result.title, 'Sample title');
    },
  );

  test(
    'database failure keeps prior metadata and cover and removes new orphan',
    () async {
      store.dispose();
      final failing = _FailingStore(
        databasePath: '${App.dataPath}/metadata_overrides.db',
        coverDirectory: '${App.dataPath}/metadata_covers',
      );
      store = failing;
      service = makeService(store);
      final old = await service.save(
        sourceKey: 'local',
        comicId: '1',
        result: _result(coverUrl: 'https://covers.example/sample.png'),
        cacheCover: true,
      );
      failing.fail = true;
      await expectLater(
        service.save(
          sourceKey: 'local',
          comicId: '1',
          result: _result(
            title: 'Replacement',
            coverUrl: 'https://covers.example/new.png',
          ),
          cacheCover: true,
        ),
        throwsStateError,
      );
      expect(service.find('local', '1')!.result.title, 'Sample title');
      expect(store.coverFile(old.binding.coverPath!).existsSync(), isTrue);
      expect(Directory(store.coverDirectory).listSync(), hasLength(1));
    },
  );

  test(
    'cover redirects are checked before requesting a different host',
    () async {
      adapter.respond = (_) => ResponseBody.fromString(
        '',
        302,
        headers: {
          'location': ['https://127.0.0.1/private'],
        },
      );
      await expectLater(
        service.loadCover(_result(coverUrl: 'https://covers.example/start')),
        throwsA(isA<MetadataCoverException>()),
      );
      expect(adapter.requests, hasLength(1));
      expect(adapter.requests.single.followRedirects, isFalse);
    },
  );

  test(
    'non-images, invalid image data and oversized responses cannot become cached covers',
    () async {
      for (final response in [
        ResponseBody.fromString(
          '<html>Challenge</html>',
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html'],
          },
        ),
        ResponseBody.fromString(
          'not an image',
          200,
          headers: {
            Headers.contentTypeHeader: ['image/png'],
          },
        ),
        ResponseBody.fromBytes(
          png,
          200,
          headers: {
            Headers.contentTypeHeader: ['image/png'],
            Headers.contentLengthHeader: [
              '${MetadataService.maximumCoverBytes + 1}',
            ],
          },
        ),
      ]) {
        adapter.respond = (_) => response;
        await expectLater(
          service.loadCover(_result(coverUrl: 'https://covers.example/sample')),
          throwsA(isA<MetadataCoverException>()),
        );
      }
      expect(Directory(store.coverDirectory).existsSync(), isFalse);
    },
  );

  test(
    'legacy PicComic metadata and cached covers remain readable without a module',
    () async {
      final result = MetadataResult.fromJson({
        ..._result().toJson(),
        'reference': {
          'provider': 'piccomic',
          'id': '0123456789abcdef01234567',
          'sourceUrl': 'pika://comic/0123456789abcdef01234567/',
        },
      });
      final binding = (await service.save(
        sourceKey: 'local',
        comicId: 'legacy',
        result: result,
        cacheCover: false,
      )).binding;
      expect(binding.result.reference.provider, MetadataProviderId.piccomic);
      expect(service.find('local', 'legacy')!.result.title, 'Sample title');
      await service.remove('local', 'legacy');
      expect(service.find('local', 'legacy'), isNull);
    },
  );

  test(
    'EH API configuration persists, validates and resets to default',
    () async {
      await service.configureEh(
        apiUrl: 'https://metadata.example/custom/api.php',
      );
      expect(service.ehApiUrl, 'https://metadata.example/custom/api.php');
      store.dispose();
      store = MetadataStore(
        databasePath: '${App.dataPath}/metadata_overrides.db',
        coverDirectory: '${App.dataPath}/metadata_covers',
      );
      service = makeService(store);
      expect(service.ehApiUrl, 'https://metadata.example/custom/api.php');
      await expectLater(
        service.configureEh(apiUrl: 'https://localhost/api.php'),
        throwsFormatException,
      );
      expect(service.ehApiUrl, 'https://metadata.example/custom/api.php');
      await service.configureEh(apiUrl: '');
      expect(service.ehApiUrl, MetadataProviders.defaultEhApiUri.toString());
    },
  );

  test(
    'connection checks use drafts without saving preferences or bindings',
    () async {
      final dio = Dio()..httpClientAdapter = adapter;
      service = MetadataService.withDependencies(
        gateway: _Gateway(),
        store: store,
        connectionDio: dio,
        moduleLoader: FixtureMetadataModuleLoader(),
      );
      adapter.respond = (_) => ResponseBody.fromString(
        '{"error":"gdata request needs a gidlist"}',
        200,
      );
      await service.testConnection(
        MetadataProviderId.ehentai,
        ehApiUrl: 'https://draft.example/api.php',
      );
      expect(adapter.requests.single.uri.host, 'draft.example');
      expect(store.preference('ehApiUrl'), isNull);
      expect(service.find('local', '1'), isNull);
      adapter.respond = (_) => ResponseBody.fromString('denied', 403);
      await expectLater(
        service.testConnection(
          MetadataProviderId.jmcomic,
          jmBaseUrl: 'https://jm-draft.example',
          jmCoverBaseUrl: 'https://cover-draft.example',
        ),
        throwsA(isA<MetadataProviderException>()),
      );
      expect(adapter.requests.last.uri.host, 'jm-draft.example');
      expect(store.preference('jmBaseUrl'), isNull);
      expect(store.preference('jmCoverBaseUrl'), isNull);
    },
    skip: metadataTestRuntimeSkip,
  );

  test(
    'JM origins persist locally and invalid settings do not replace them',
    () async {
      await service.configureJm(
        baseUrl: 'https://jm.example/',
        coverBaseUrl: 'https://covers.example',
      );
      expect(service.jmBaseUrl, 'https://jm.example');
      store.dispose();
      store = MetadataStore(
        databasePath: '${App.dataPath}/metadata_overrides.db',
        coverDirectory: '${App.dataPath}/metadata_covers',
      );
      service = makeService(store);
      expect(service.jmBaseUrl, 'https://jm.example');
      await expectLater(
        service.configureJm(
          baseUrl: 'https://localhost/',
          coverBaseUrl: 'https://covers.example',
        ),
        throwsFormatException,
      );
      expect(service.jmBaseUrl, 'https://jm.example');
    },
  );

  test(
    'local imported metadata updates display and leaves original database fields recoverable',
    () async {
      store.dispose();
      store = MetadataStore.app;
      service = makeService(store);
      LocalManager.debugSkipComicSourceInit = true;
      final manager = LocalManager();
      await manager.init();
      final original = LocalComic(
        id: '1',
        title: 'Original local',
        subtitle: 'Original artist',
        tags: const ['original'],
        directory: 'book',
        chapters: null,
        cover: 'cover.png',
        comicType: ComicType.local,
        downloadedChapters: [],
        createdAt: DateTime(2026),
      );
      await manager.add(original);
      var changes = 0;
      manager.addListener(() => changes++);
      await service.save(
        sourceKey: 'local',
        comicId: '1',
        result: _result(),
        cacheCover: false,
      );
      final enriched = manager.find('1', ComicType.local)!;
      expect(enriched.title, 'Sample title');
      expect(enriched.subtitle, 'Sample artist');
      expect(enriched.id, original.id);
      expect(enriched.sourceKey, original.sourceKey);
      expect(enriched.comicType, original.comicType);
      expect(enriched.directory, original.directory);
      expect(changes, 1);
      // Other local-manager updates must never promote the display overlay to base data.
      await manager.add(enriched);
      await service.remove('local', '1');
      final restored = manager.find('1', ComicType.local)!;
      expect(restored.title, 'Original local');
      expect(restored.subtitle, 'Original artist');
      expect(restored.cover, 'cover.png');
      expect(restored.tags, ['original']);
    },
  );

  test(
    'chapter updates retain original metadata and export manifests retain physical covers',
    () async {
      store.dispose();
      store = MetadataStore.app;
      service = makeService(store);
      LocalManager.debugSkipComicSourceInit = true;
      final manager = LocalManager();
      await manager.init();
      final book = LocalComic(
        id: '1',
        title: 'Original book',
        subtitle: 'Original artist',
        tags: const ['original'],
        directory: 'book',
        chapters: ComicChapters.fromJsonOrNull({'one': 'One'}),
        cover: 'cover.png',
        comicType: ComicType.local,
        downloadedChapters: ['one'],
        createdAt: DateTime(2026),
      );
      Directory('${manager.path}/book').createSync(recursive: true);
      File('${manager.path}/book/cover.png').writeAsBytesSync(png);
      await manager.add(book);
      await service.save(
        sourceKey: 'local',
        comicId: '1',
        result: _result(coverUrl: 'https://covers.example/sample.png'),
        cacheCover: false,
      );
      final enriched = manager.find('1', ComicType.local)!;
      expect(enriched.cover, startsWith('$metadataCoverScheme:'));
      final exported = ComicExportInfo.fromLocalComic(enriched);
      final restored = ComicExportInfo.fromJson(
        jsonDecode(jsonEncode(exported.toJson())),
      );
      final imported = LocalComic(
        id: restored.id,
        title: restored.title,
        subtitle: restored.subtitle,
        tags: restored.tags,
        directory: restored.directory,
        chapters: ComicChapters.fromJsonOrNull(restored.chapters),
        cover: restored.cover,
        comicType: ComicType(restored.comicType),
        downloadedChapters: restored.downloadedChapters,
        createdAt: DateTime.fromMillisecondsSinceEpoch(restored.createdAt),
      );
      expect(imported.storedCover, 'cover.png');
      expect(imported.coverFile.readAsBytesSync(), png);
      expect(restored.title, 'Original book');
      manager.isDownloaded(
        '1',
        ComicType.local,
        1,
        ComicChapters.fromJsonOrNull({'one': 'One', 'two': 'Two'}),
      );
      await Future<void>.delayed(Duration.zero);
      await service.remove('local', '1');
      final current = manager.find('1', ComicType.local)!;
      expect(current.title, 'Original book');
      expect(current.subtitle, 'Original artist');
      expect(current.tags, ['original']);
      expect(current.cover, 'cover.png');
      expect(current.chapters!.length, 2);
    },
  );

  test(
    'chapter updates under an overlay preserve raw fields and missing pages',
    () async {
      store.dispose();
      store = MetadataStore.app;
      service = makeService(store);
      LocalManager.debugSkipComicSourceInit = true;
      final manager = LocalManager();
      await manager.init();
      final original = LocalComic(
        id: '1',
        title: 'Original incomplete book',
        subtitle: 'Original artist',
        tags: const ['original'],
        directory: 'book',
        chapters: ComicChapters.fromJsonOrNull({'one': 'One', 'two': 'Two'}),
        cover: 'cover.png',
        comicType: ComicType.local,
        downloadedChapters: ['one'],
        createdAt: DateTime(2026),
        incompleteChapters: {
          'two': IncompleteChapter(pageCount: 3, missing: [1]),
        },
      );
      await manager.add(original);
      await service.save(
        sourceKey: 'local',
        comicId: '1',
        result: _result(coverUrl: 'https://covers.example/sample.png'),
        cacheCover: false,
      );
      expect(manager.find('1', ComicType.local)!.title, 'Sample title');
      manager.isDownloaded(
        '1',
        ComicType.local,
        1,
        ComicChapters.fromJsonOrNull({
          'one': 'One',
          'two': 'Two',
          'three': 'Three',
        }),
      );
      await manager.add(manager.find('1', ComicType.local)!);
      await service.remove('local', '1');

      final restored = manager.find('1', ComicType.local)!;
      expect(restored.title, original.storedTitle);
      expect(restored.subtitle, original.storedSubtitle);
      expect(restored.tags, original.storedTags);
      expect(restored.cover, original.storedCover);
      expect(restored.chapters!.length, 3);
      expect(restored.downloadedChapters, ['one']);
      expect(restored.incompleteChapters['two']!.pageCount, 3);
      expect(restored.incompleteChapters['two']!.missing, [1]);
    },
  );

  test(
    'download tasks serialize and persist originals after repeated overlays',
    () async {
      store.dispose();
      store = MetadataStore.app;
      service = makeService(store);
      LocalManager.debugSkipComicSourceInit = true;
      final manager = LocalManager();
      await manager.init();
      final source = _metadataSource();
      ComicSourceManager().add(source);
      addTearDown(() => ComicSourceManager().remove(source.key));
      ComicType.configureSourceKeyResolver((_) => source.key);
      final base = _details();
      await service.save(
        sourceKey: base.sourceKey,
        comicId: base.id,
        result: _result(coverUrl: 'https://covers.example/sample.png'),
        cacheCover: false,
      );
      final applied = service.applyDetails(service.applyDetails(base));
      expect(MetadataStore.originalDetails(applied), same(base));
      final task = ImagesDownloadTask(
        source: source,
        comicId: base.id,
        comic: applied,
        chapters: ['chapter-1'],
      );
      expect(task.comic, same(base));
      final saved = task.toJson()
        ..['path'] = '${manager.path}/downloaded'
        ..['cover'] = 'file://${manager.path}/downloaded/cover.png'
        ..['images'] = {
          'chapter-1': ['one', 'two', 'three'],
        }
        ..['missingImages'] = {
          'chapter-1': [1],
        };
      final persisted = jsonDecode(jsonEncode(saved)) as Map<String, dynamic>;
      final persistedDetails = persisted['comic'] as Map;
      expect(persistedDetails['title'], base.title);
      expect(persistedDetails['cover'], base.cover);
      final resumed = ImagesDownloadTask.fromJson(persisted)!;
      expect(resumed.comic!.subTitle, base.subTitle);
      expect(resumed.comic!.chapterGroups, base.chapterGroups);
      expect(resumed.comic!.chapterPageCounts, base.chapterPageCounts);
      final local = resumed.toLocalComic();
      expect(local.storedTitle, base.title);
      expect(local.storedSubtitle, base.subTitle);
      expect(local.storedCover, 'cover.png');
      expect(local.chapters!.ids, base.chapters!.ids);
      expect(local.incompleteChapters['chapter-1']!.missing, [1]);
      await manager.add(local);
      expect(manager.find(base.id, local.comicType)!.title, 'Sample title');
      final archived = ArchiveDownloadTask(
        'https://storage.example/archive.zip',
        applied,
      );
      final archiveDetails = archived.toJson()['comic'] as Map;
      expect(archiveDetails['title'], base.title);
      expect(archiveDetails['cover'], base.cover);
      await service.remove(base.sourceKey, base.id);
      final restored = manager.find(base.id, local.comicType)!;
      expect(restored.title, base.title);
      expect(restored.subtitle, base.subTitle);
      expect(restored.storedCover, 'cover.png');
      expect(restored.tags, ['author:Original author', 'original:kept']);
      expect(restored.incompleteChapters['chapter-1']!.missing, [1]);
    },
  );

  test(
    'reading cache persists original metadata from an overlaid source',
    () async {
      store.dispose();
      store = MetadataStore.app;
      service = makeService(store);
      final base = _details();
      await service.save(
        sourceKey: base.sourceKey,
        comicId: base.id,
        result: _result(),
        cacheCover: false,
      );
      var online = true;
      var requests = 0;
      final source = _metadataSource(
        filePath: 'metadata-source.js',
        loadInfo: (_) async {
          requests++;
          return online
              ? Res(service.applyDetails(base))
              : const Res<ComicDetails>.error('offline');
        },
      );
      CacheManager.debugDisableInitialScan = true;
      addTearDown(() async => CacheManager.resetForTesting());
      expect(
        (await source.loadComicInfoForReading(base.id)).data.title,
        'Sample title',
      );
      await service.remove(base.sourceKey, base.id);
      online = false;
      await CacheManager.resetForTesting();
      CacheManager.debugDisableInitialScan = true;
      final restored = await source.loadComicInfoForReading(base.id);
      expect(restored.success, isTrue);
      expect(restored.data.title, base.title);
      expect(restored.data.cover, base.cover);
      expect(restored.data.chapterGroups, base.chapterGroups);
      expect(restored.data.chapterPageCounts, base.chapterPageCounts);
      expect(requests, 1);
    },
  );

  for (final deletion in ['remove', 'batch', 'last chapter']) {
    test(
      'local $deletion clears binding and cover before an import can reuse its ID',
      () async {
        store.dispose();
        store = MetadataStore.app;
        service = makeService(store);
        LocalManager.debugSkipComicSourceInit = true;
        final manager = LocalManager();
        await manager.init();
        final old = LocalComic(
          id: '1',
          title: 'Old book',
          subtitle: '',
          tags: const [],
          directory: 'old',
          chapters: ComicChapters.fromJsonOrNull({'one': 'One'}),
          cover: 'old.png',
          comicType: ComicType.local,
          downloadedChapters: ['one'],
          createdAt: DateTime(2026),
        );
        await manager.add(old);
        final saved = await service.save(
          sourceKey: 'local',
          comicId: '1',
          result: _result(coverUrl: 'https://covers.example/sample.png'),
          cacheCover: true,
        );
        final cached = store.coverFile(saved.binding.coverPath!);
        switch (deletion) {
          case 'batch':
            manager.batchDeleteComics([old], false, false);
          case 'last chapter':
            manager.deleteComicChapters(old, ['one']);
          default:
            manager.remove('1', ComicType.local);
        }
        expect(service.find('local', '1'), isNull);
        expect(cached.existsSync(), isFalse);
        final reused = manager.findValidId(ComicType.local);
        expect(reused, '1');
        await manager.add(
          LocalComic(
            id: reused,
            title: 'Different book',
            subtitle: '',
            tags: const [],
            directory: 'new',
            chapters: null,
            cover: 'new.png',
            comicType: ComicType.local,
            downloadedChapters: [],
            createdAt: DateTime(2026),
          ),
        );
        expect(manager.find(reused, ComicType.local)!.title, 'Different book');
        expect(manager.find(reused, ComicType.local)!.cover, 'new.png');
      },
    );
  }

  test(
    'removing a downloaded remote copy retains its remote metadata binding',
    () async {
      store.dispose();
      store = MetadataStore.app;
      service = makeService(store);
      LocalManager.debugSkipComicSourceInit = true;
      final manager = LocalManager();
      await manager.init();
      ComicType.configureSourceKeyResolver((value) => 'webdav-test');
      final type = ComicType.fromKey('webdav-test');
      await manager.add(
        LocalComic(
          id: '/book',
          title: 'Remote',
          subtitle: '',
          tags: const [],
          directory: 'remote',
          chapters: null,
          cover: 'cover.png',
          comicType: type,
          downloadedChapters: [],
          createdAt: DateTime(2026),
        ),
      );
      final saved = await service.save(
        sourceKey: 'webdav-test',
        comicId: '/book',
        result: _result(coverUrl: 'https://covers.example/sample.png'),
        cacheCover: true,
      );
      manager.remove('/book', type);
      expect(service.find('webdav-test', '/book'), isNotNull);
      expect(store.coverFile(saved.binding.coverPath!).existsSync(), isTrue);
    },
  );

  test(
    'local category and tag filters include visible metadata before pagination',
    () async {
      store.dispose();
      store = MetadataStore.app;
      service = makeService(store);
      LocalManager.debugSkipComicSourceInit = true;
      final manager = LocalManager();
      await manager.init();
      for (var index = 0; index < 22; index++) {
        final id = 'book-${index.toString().padLeft(2, '0')}';
        await manager.add(
          LocalComic(
            id: id,
            title: 'Original $id',
            subtitle: index == 20 ? '' : 'Sample artist',
            tags: index == 20
                ? const ['原标签']
                : index == 21
                ? const ['轻悬疑', '校园']
                : const ['标签:悬疑', '校园'],
            directory: id,
            chapters: null,
            cover: 'cover.png',
            comicType: ComicType.local,
            downloadedChapters: [],
            createdAt: DateTime(2026),
          ),
        );
      }
      final category = manager.createComicCategory('Selected')!;
      manager.moveComicsToCategory([
        manager.find('book-20', ComicType.local)!,
      ], category);
      await service.save(
        sourceKey: 'local',
        comicId: 'book-20',
        result: MetadataResult(
          reference: _reference,
          title: 'Visible title',
          authors: const ['Sample artist'],
          tags: const {
            '标签': ['悬疑', '校园'],
          },
          fetchedAt: DateTime.utc(2026, 10, 30),
        ),
        cacheCover: false,
      );
      const selectedTags = [' 悬疑 ', '校园'];
      expect(
        manager
            .search('sample ARTIST', categoryId: category, tags: selectedTags)
            .map((book) => book.id),
        ['book-20'],
      );
      expect(
        manager.search(
          'sample ARTIST',
          categoryId: LocalManager.uncategorized,
          tags: selectedTags,
        ),
        hasLength(20),
      );
      expect(
        manager.availableTags(category),
        unorderedEquals(['原标签', '悬疑', '校园']),
      );
      final first = await manager.searchPage(
        1,
        keyword: 'sample ARTIST',
        tags: selectedTags,
      );
      final second = await manager.searchPage(
        2,
        keyword: 'sample ARTIST',
        tags: selectedTags,
      );
      expect(first.subData, 2);
      expect(first.data, hasLength(20));
      expect(second.subData, 2);
      expect(second.data.single.id, 'book-20');
      await service.remove('local', 'book-20');
      final restored = await manager.searchPage(
        2,
        keyword: 'sample ARTIST',
        tags: selectedTags,
      );
      expect(restored.subData, 1);
      expect(restored.data, isEmpty);
      expect(manager.availableTags(category), ['原标签']);
    },
  );

  test(
    'local search and name sorting use visible metadata and removal restores original results',
    () async {
      store.dispose();
      store = MetadataStore.app;
      service = makeService(store);
      LocalManager.debugSkipComicSourceInit = true;
      final manager = LocalManager();
      await manager.init();
      for (final book in [('1', 'A original'), ('2', 'M other')]) {
        await manager.add(
          LocalComic(
            id: book.$1,
            title: book.$2,
            subtitle: '',
            tags: const ['original-tag'],
            directory: book.$1,
            chapters: null,
            cover: 'cover.png',
            comicType: ComicType.local,
            downloadedChapters: [],
            createdAt: DateTime(2026),
          ),
        );
      }
      await service.save(
        sourceKey: 'local',
        comicId: '1',
        result: _result(title: 'Z matched'),
        cacheCover: false,
      );
      expect(manager.search('Z matched').single.id, '1');
      expect(manager.search('sample artist').single.id, '1');
      expect(manager.search('japanese').single.id, '1');
      expect(manager.getComics(LocalSortType.name).map((book) => book.id), [
        '1',
        '2',
      ]);
      // Duplicate detection during import remains tied to the original stored title.
      expect(manager.findByName('A original')!.id, '1');
      expect(manager.findByName('Z matched'), isNull);
      await service.remove('local', '1');
      expect(manager.search('Z matched'), isEmpty);
      expect(manager.search('A original').single.id, '1');
      expect(manager.getComics(LocalSortType.name).map((book) => book.id), [
        '2',
        '1',
      ]);
    },
  );
}
