import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_plus/features/comic_source/comic_source.dart';
import 'package:venera_plus/features/cloud_home/cloud_home_cache.dart';
import 'package:venera_plus/features/cloud_home/cloud_home_cover_cache.dart';
import 'package:venera_plus/features/cloud_home/cloud_home_controller.dart';
import 'package:venera_plus/features/cloud_home/cloud_home_source.dart';
import 'package:venera_plus/features/metadata/metadata.dart';
import 'package:venera_plus/foundation/app.dart';
import 'package:venera_plus/foundation/appdata.dart';
import 'package:venera_plus/foundation/cache_manager.dart';
import 'package:venera_plus/foundation/res.dart';
import 'package:venera_plus/network/images.dart';
import 'package:venera_plus/network/remote_storage/remote_storage.dart';

const _account = StorageAccount(
  id: 'drive',
  backend: StorageBackend.webdav,
  driver: 'WebDAV',
  name: 'Drive',
  authorization: {},
);
const _location = RemoteLocation(accountId: 'drive', directory: '/Comic/');
const _library = RemoteLibrary(
  id: 'library',
  sourceKey: 'remote_library_test',
  accountId: 'drive',
  directories: ['/Comic/'],
  name: 'Comics',
  autoRefresh: false,
);
const _otherLibrary = RemoteLibrary(
  id: 'other-library',
  sourceKey: 'remote_library_other',
  accountId: 'drive',
  directories: ['/Other/'],
  name: 'Other',
  autoRefresh: false,
);

RemoteEntry _file(String path, {String? eTag}) => RemoteEntry(
  name: path.split('/').last,
  path: path,
  isDirectory: false,
  size: 100,
  eTag: eTag,
);

RemoteEntry _folder(String path) => RemoteEntry(
  name: path.split('/').where((part) => part.isNotEmpty).last,
  path: path,
  isDirectory: true,
);

Uint8List _validThumbnailPng() => Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGMAAQAABQABDQottAAAAABJRU5ErkJggg==',
  ),
);

void main() {
  late Directory temporary;
  late RemoteStorageAccounts storage;
  final controllers = <CloudHomeController>[];

  setUp(() async {
    await CacheManager.resetForTesting();
    ImageDownloader.debugResetSourceImageLoading();
    temporary = Directory.systemTemp.createTempSync('venera-cloud-home-');
    App.dataPath = temporary.path;
    App.cachePath = temporary.path;
    appdata.settings.replaceAll({
      remoteStorageAccountsSetting: [_account.toJson()],
      remoteLibrariesSetting: [_library.toJson(), _otherLibrary.toJson()],
      homeRemoteLocationSetting: _location.toJson(),
    });
    storage = RemoteStorageAccounts();
  });

  tearDown(() async {
    for (final controller in controllers) {
      controller.dispose();
    }
    controllers.clear();
    storage.dispose();
    MetadataStore.resetForTesting();
    ImageDownloader.debugResetSourceImageLoading();
    await CacheManager.resetForTesting();
    await temporary.delete(recursive: true);
  });

  CloudHomeController create(
    _Store store, {
    Future<String?> Function(String sourceKey, String path)? preloadComic,
  }) {
    final controller = CloudHomeController(
      accounts: storage,
      storeFactory: (_) => store,
      cache: CloudHomeDirectoryCache(
        directoryPath: '${temporary.path}/directory-cache',
      ),
      ensureSource: (library) async => library.sourceKey,
      preloadComic: preloadComic ?? (_, _) async => null,
    );
    controllers.add(controller);
    return controller;
  }

  test(
    'home lists direct children and keeps the bound root as a browser',
    () async {
      final store = _Store({
        '/Comic/': [
          _folder('/Comic/Comic/'),
          const RemoteEntry(
            name: 'nested/leaked.pdf',
            path: '/Comic/nested/leaked.pdf',
            isDirectory: false,
          ),
          _file('/Comic/.DS_Store'),
        ],
        '/Comic/Comic/': [_file('/Comic/Comic/book.pdf')],
      });
      final controller = create(store);
      await controller.initialize();
      expect(controller.items.map((item) => item.name), ['Comic']);
      expect(controller.directoryKind, CloudHomeItemKind.directory);
      expect(store.calls, ['/Comic/']);
      expect(controller.canGoUp, isFalse);
    },
  );

  test('classification ignores only known auxiliary files', () {
    final pdf = _file('/book/chapter7.PDF');
    expect(
      classifyCloudHomeDirectory([
        pdf,
        _file('/book/cover.jpg'),
        _file('/book/folder.png'),
        _file('/book/metadata.json'),
        _file('/book/chapter7.PDF.metadata.json'),
        _file('/book/ComicInfo.xml'),
        _file('/book/Thumbs.db'),
        _file('/book/.DS_Store'),
      ]),
      CloudHomeItemKind.pdfCollection,
    );
    for (final other in [
      _file('/book/notes.json'),
      _file('/book/other.zip'),
      _file('/book/page.jpg'),
      _folder('/book/other/'),
    ]) {
      expect(
        classifyCloudHomeDirectory([pdf, other]),
        CloudHomeItemKind.directory,
      );
    }
    expect(classifyCloudHomeDirectory([]), CloudHomeItemKind.directory);
    expect(
      classifyCloudHomeDirectory([_file('/book/metadata.json')]),
      CloudHomeItemKind.directory,
    );
  });

  test(
    'metadata changes update home immediately and removal restores names without remote writes',
    () async {
      final remote = _Store({
        '/Comic/': [_file('/Comic/book.pdf')],
      });
      final controller = create(remote);
      await controller.initialize();
      final metadata = MetadataStore.app;
      metadata.save(
        MetadataBinding(
          sourceKey: controller.sourceKey,
          comicId: '/Comic/book.pdf',
          result: MetadataResult(
            reference: const MetadataReference(
              provider: MetadataProviderId.jmcomic,
              id: '12345',
              sourceUrl: 'https://jm.example/album/12345/',
            ),
            title: 'Matched sample title',
            coverUrl: 'https://covers.example/sample.jpg',
          ),
          cacheCover: false,
          updatedAt: DateTime(2026),
        ),
      );
      expect(controller.items.single.name, 'Matched sample title');
      expect(controller.items.single.path, '/Comic/book.pdf');
      expect(
        controller.items.single.cover,
        startsWith('$metadataCoverScheme:'),
      );
      expect(remote.calls, ['/Comic/']);
      metadata.remove(controller.sourceKey, '/Comic/book.pdf');
      expect(controller.items.single.name, 'book.pdf');
      expect(controller.items.single.cover, isNull);
      expect(controller.items.single.path, '/Comic/book.pdf');
      expect(remote.calls, ['/Comic/']);
    },
  );

  test(
    'legacy canonical metadata updates the shelf without changing binding or path',
    () async {
      final remote = _Store({
        '/Comic/': [_file('/Comic/book.pdf')],
      });
      final controller = _CanonicalController(
        accounts: storage,
        store: remote,
        cache: CloudHomeDirectoryCache(
          directoryPath: '${temporary.path}/canonical-cache',
        ),
      );
      controllers.add(controller);
      await controller.initialize();
      final binding = controller.items.single.bindingToken;
      MetadataStore.app.save(
        MetadataBinding(
          sourceKey: controller.sourceKey,
          comicId: 'book.pdf',
          result: MetadataResult(
            reference: const MetadataReference(
              provider: MetadataProviderId.jmcomic,
              id: '12345',
              sourceUrl: 'https://jm.example/album/12345/',
            ),
            title: 'Canonical title. Part 2',
          ),
          cacheCover: false,
          updatedAt: DateTime(2026),
        ),
      );
      expect(controller.items.single.name, 'Canonical title. Part 2');
      expect(controller.items.single.entry.name, 'book.pdf');
      expect(controller.items.single.path, '/Comic/book.pdf');
      expect(identical(controller.items.single.bindingToken, binding), isTrue);
      MetadataStore.app.remove(controller.sourceKey, 'book.pdf');
      expect(controller.items.single.name, 'book.pdf');
      expect(remote.calls, ['/Comic/']);
    },
  );

  test('pure image leaves remain readable; mixed image trees stay folders', () {
    expect(
      classifyCloudHomeDirectory([
        _file('/book/001.jpg'),
        _file('/book/002.png'),
      ]),
      CloudHomeItemKind.imageComic,
    );
    for (final other in [
      _folder('/book/chapter/'),
      _file('/book/notes.txt'),
      _file('/book/other.pdf'),
    ]) {
      expect(
        classifyCloudHomeDirectory([_file('/book/001.jpg'), other]),
        CloudHomeItemKind.directory,
      );
    }
  });

  test(
    'only a single supported comic target makes a folder directly readable',
    () async {
      final store = _Store({
        '/Comic/': [
          _folder('/Comic/Single/'),
          _folder('/Comic/Mixed/'),
          _folder('/Comic/Multiple/'),
          _folder('/Comic/Ordinary/'),
        ],
        '/Comic/Single/': [_file('/Comic/Single/book.cbz')],
        '/Comic/Mixed/': [
          _file('/Comic/Mixed/book.cbz'),
          _file('/Comic/Mixed/notes.txt'),
        ],
        '/Comic/Multiple/': [
          _file('/Comic/Multiple/one.cbz'),
          _file('/Comic/Multiple/two.epub'),
        ],
        '/Comic/Ordinary/': [_file('/Comic/Ordinary/notes.txt')],
      });
      final controller = create(store);
      await controller.initialize();

      final folders = {for (final item in controller.items) item.name: item};
      final single = await controller.resolveItemForOpen(folders['Single']!);
      final mixed = await controller.resolveItemForOpen(folders['Mixed']!);
      final multiple = await controller.resolveItemForOpen(
        folders['Multiple']!,
      );
      final ordinary = await controller.resolveItemForOpen(
        folders['Ordinary']!,
      );

      expect(single?.kind, CloudHomeItemKind.comicFile);
      expect(single?.path, '/Comic/Single/');
      expect(single?.comicEntry?.path, '/Comic/Single/book.cbz');
      for (final directory in [mixed, multiple, ordinary]) {
        expect(directory?.kind, CloudHomeItemKind.directory);
        expect(directory?.comicEntry, isNull);
      }
      expect(
        store.calls,
        containsAll([
          '/Comic/Single/',
          '/Comic/Mixed/',
          '/Comic/Multiple/',
          '/Comic/Ordinary/',
        ]),
      );
    },
  );

  test(
    'PDF collections warm the collection reader instead of its first file',
    () async {
      final store = _Store({
        '/Comic/': [_folder('/Comic/阿衰/')],
        '/Comic/阿衰/': [
          _file('/Comic/阿衰/阿衰_chapter9.pdf'),
          _file('/Comic/阿衰/阿衰_chapter7.pdf'),
          _file('/Comic/阿衰/阿衰_chapter8.pdf'),
        ],
      });
      final warmed = <String>[];
      final controller = create(
        store,
        preloadComic: (_, path) async {
          warmed.add(path);
          return 'cover:$path';
        },
      );
      await controller.initialize();
      await controller.preload(start: 0, count: 2);
      final collection = controller.items.single;
      expect(collection.kind, CloudHomeItemKind.pdfCollection);
      expect(collection.fileCount, 3);
      expect(collection.isReadable, isTrue);
      expect(collection.cover, 'cover:/Comic/阿衰/');
      expect(warmed, ['/Comic/阿衰/']);
      await controller.openDirectory(collection.path);
      expect(controller.items.map((item) => item.name), [
        '阿衰_chapter7.pdf',
        '阿衰_chapter8.pdf',
        '阿衰_chapter9.pdf',
      ]);
      expect(controller.items.every((item) => item.isReadable), isTrue);
      expect(controller.items.first.path, '/Comic/阿衰/阿衰_chapter7.pdf');
      expect(controller.directoryKind, CloudHomeItemKind.pdfCollection);
      await controller.goUp();
      expect(controller.directory, '/Comic/');
    },
  );

  test(
    'manual recognition persists and the home root cannot be overridden',
    () async {
      final store = _Store({
        '/Comic/': [_folder('/Comic/book/')],
        '/Comic/book/': [_file('/Comic/book/1.pdf')],
      });
      final first = create(store);
      await first.initialize();
      await first.preload(start: 0, count: 1);
      await first.setDirectoryOverride(
        '/Comic/book/',
        CloudHomeDirectoryOverride.folder,
      );
      expect(first.items.single.kind, CloudHomeItemKind.directory);
      first.dispose();
      final second = create(store);
      await second.initialize();
      await second.preload(start: 0, count: 1);
      expect(second.items.single.kind, CloudHomeItemKind.directory);
      expect(
        second.directoryOverride('/Comic/book/'),
        CloudHomeDirectoryOverride.folder,
      );
      await second.setDirectoryOverride(
        '/Comic/',
        CloudHomeDirectoryOverride.comic,
      );
      expect(second.directoryKind, CloudHomeItemKind.directory);
      await second.setDirectoryOverride(
        '/Comic/book/',
        CloudHomeDirectoryOverride.automatic,
      );
      expect(second.items.single.kind, CloudHomeItemKind.pdfCollection);
    },
  );

  test('directory snapshots survive restart and network failure', () async {
    final first = create(
      _Store({
        '/Comic/': [_file('/Comic/book.pdf')],
      }),
    );
    await first.initialize();
    first.dispose();
    final failed = _Store({})
      ..onList = (_) async => throw StateError('Offline');
    final second = create(failed);
    await second.initialize();
    expect(second.items.single.path, '/Comic/book.pdf');
    expect(second.error, contains('Offline'));
    expect(second.isLoading, isFalse);
    expect(second.refreshedAt, isNotNull);
  });

  test('late directory requests cannot replace a newer navigation', () async {
    final old = Completer<List<RemoteEntry>>();
    final started = Completer<void>();
    final store =
        _Store({
            '/Comic/': [_folder('/Comic/A/'), _folder('/Comic/B/')],
            '/Comic/B/': [_file('/Comic/B/new.pdf')],
          })
          ..onList = (path) async {
            if (path == '/Comic/A/') {
              started.complete();
              return old.future;
            }
            return null;
          };
    final controller = create(store);
    await controller.initialize();
    final previous = controller.openDirectory('/Comic/A/');
    await started.future;
    await controller.openDirectory('/Comic/B/');
    old.complete([_file('/Comic/A/old.pdf')]);
    await previous;
    expect(controller.directory, '/Comic/B/');
    expect(controller.items.single.name, 'new.pdf');
  });

  test('switching bindings discards old prefetch results', () async {
    final old = Completer<List<RemoteEntry>>();
    final started = Completer<void>();
    final store =
        _Store({
            '/Comic/': [_folder('/Comic/A/')],
            '/Other/': [_file('/Other/current.pdf')],
          })
          ..onList = (path) async {
            if (path == '/Comic/A/') {
              started.complete();
              return old.future;
            }
            return null;
          };
    final controller = create(store);
    await controller.initialize();
    final preloading = controller.preload(start: 0, count: 1);
    await started.future;
    await controller.bind(
      const RemoteLocation(accountId: 'drive', directory: '/Other/'),
    );
    old.complete([_file('/Comic/A/stale.pdf')]);
    await preloading;
    expect(controller.directory, '/Other/');
    expect(controller.items.single.name, 'current.pdf');
  });

  test(
    'overlapping prefetches share requests and respect two directory slots',
    () async {
      final gates = <String, Completer<List<RemoteEntry>>>{};
      final firstTwoStarted = Completer<void>();
      final allStarted = Completer<void>();
      final store =
          _Store({
              '/Comic/': [
                for (var i = 0; i < 4; i++) _folder('/Comic/folder$i/'),
              ],
            })
            ..onList = (path) async {
              if (path == '/Comic/') return null;
              final gate = gates[path] ??= Completer<List<RemoteEntry>>();
              if (gates.length == 2 && !firstTwoStarted.isCompleted) {
                firstTwoStarted.complete();
              }
              if (gates.length == 4 && !allStarted.isCompleted) {
                allStarted.complete();
              }
              return gate.future;
            };
      final controller = create(store);
      await controller.initialize();
      final preload = controller.preload(start: 0, count: 4);
      final duplicate = controller.preload(start: 0, count: 4);
      await firstTwoStarted.future;
      expect(store.maxActive, lessThanOrEqualTo(2));
      gates.values.toList().forEach((gate) => gate.complete([]));
      await allStarted.future;
      for (final gate in gates.values.where((gate) => !gate.isCompleted)) {
        gate.complete([]);
      }
      await Future.wait([preload, duplicate]);
      expect(store.calls.toSet().length, store.calls.length);
      expect(store.maxActive, lessThanOrEqualTo(2));
    },
  );

  test('slow file covers cannot block foreground folder navigation', () async {
    final cover = Completer<String?>();
    final started = Completer<void>();
    final store = _Store({
      '/Comic/': [_folder('/Comic/folder/'), _file('/Comic/book.pdf')],
      '/Comic/folder/': [_file('/Comic/folder/next.pdf')],
    });
    final controller = create(
      store,
      preloadComic: (_, _) {
        if (!started.isCompleted) started.complete();
        return cover.future;
      },
    );
    await controller.initialize();
    final preload = controller.preload(start: 1, count: 1);
    await started.future;
    await controller.openDirectory('/Comic/folder/');
    expect(controller.directory, '/Comic/folder/');
    expect(controller.items.single.name, 'next.pdf');
    cover.complete('old-cover');
    await preload;
    expect(controller.items.single.cover, isNull);
  });

  test(
    'warm import exposes a reusable cover while the next book is pending',
    () async {
      const sourceKey = 'cloud_home_import_cover_test';
      const firstPath = '/Comic/01-first.pdf';
      const secondPath = '/Comic/02-second.pdf';
      const firstCover = 'https://example.invalid/first-cover.png';
      const secondCover = 'https://example.invalid/second-cover.png';
      final secondStarted = Completer<void>();
      final secondGate = Completer<void>();
      final png = _validThumbnailPng();
      final store = _Store({
        '/Comic/': [_file(firstPath), _file(secondPath)],
      });
      final source = _cloudHomeSource(sourceKey, (id) async {
        if (id.endsWith('02-second.pdf')) {
          if (!secondStarted.isCompleted) secondStarted.complete();
          await secondGate.future;
        }
        final cover = id.endsWith('01-first.pdf') ? firstCover : secondCover;
        return Res(
          ComicDetails.fromJson({
            'title': id.split('/').last,
            'cover': cover,
            'tags': <String, Object?>{},
            'sourceKey': sourceKey,
            'comicId': id,
          }),
        );
      });
      final sourceManager = ComicSourceManager()..add(source);
      var imageLoads = 0;
      await CacheManager.resetForTesting();
      CacheManager.debugDisableInitialScan = true;
      ImageDownloader.configureSourceImageLoading(
        thumbnailLoadingConfig: (_, _) => {
          'loadBytes': (_) async {
            imageLoads++;
            return png;
          },
        },
      );
      addTearDown(() async {
        sourceManager.remove(sourceKey);
        ImageDownloader.debugResetSourceImageLoading();
        await CacheManager.resetForTesting();
      });

      final controller = CloudHomeController(
        accounts: storage,
        storeFactory: (_) => store,
        cache: CloudHomeDirectoryCache(
          directoryPath: '${temporary.path}/import-cover-cache',
        ),
        ensureSource: (_) async => sourceKey,
      );
      controllers.add(controller);
      await controller.initialize();

      final importing = controller.cacheCurrentDirectory();
      await secondStarted.future;

      final progress = controller.importProgress!;
      expect(progress.total, 2);
      expect(progress.completed, 1);
      expect(progress.failed, 0);
      expect(progress.isRunning, isTrue);
      final first = controller.items.singleWhere(
        (item) => item.path == firstPath,
      );
      expect(first.cover, firstCover);
      final cachedCover = await CacheManager().findCache(
        '$firstCover@$sourceKey@${controller.comicIdFor(first.comicPath)}',
      );
      expect(cachedCover, isNotNull);
      expect(await cachedCover!.readAsBytes(), png);
      expect(imageLoads, 1);

      secondGate.complete();
      await importing;
      expect(controller.importProgress?.total, 2);
      expect(controller.importProgress?.completed, 2);
      expect(controller.importProgress?.failed, 0);
      expect(controller.importProgress?.isRunning, isFalse);
      expect(
        controller.items.singleWhere((item) => item.path == secondPath).cover,
        secondCover,
      );
    },
  );

  test(
    'cold restart restores a validated cover from a Unicode cache path and isolates accounts',
    () async {
      const sourceKey = 'cloud_home_cold_cover_restart_test';
      const bookPath = '/Comic/漫画 2026/Book One.pdf';
      const coverUrl = 'https://example.invalid/cold-restart-cover.png';
      final png = _validThumbnailPng();
      final appData = Directory('${temporary.path}/Cloud Home 缓存 with spaces');
      App.dataPath = appData.path;
      App.cachePath = appData.path;

      var detailCalls = 0;
      var imageLoads = 0;
      final sourceManager = ComicSourceManager()
        ..add(
          _cloudHomeSource(sourceKey, (id) async {
            detailCalls++;
            return Res(
              ComicDetails.fromJson({
                'title': id.split('/').last,
                'cover': coverUrl,
                'tags': <String, Object?>{},
                'sourceKey': sourceKey,
                'comicId': id,
              }),
            );
          }),
        );
      ImageDownloader.configureSourceImageLoading(
        thumbnailLoadingConfig: (_, _) => {
          'loadBytes': (_) async {
            imageLoads++;
            return png;
          },
        },
      );
      addTearDown(() async {
        sourceManager.remove(sourceKey);
        ImageDownloader.debugResetSourceImageLoading();
        await CacheManager.resetForTesting();
      });

      CloudHomeController createController(_Store remoteStore) {
        final controller = CloudHomeController(
          accounts: storage,
          storeFactory: (_) => remoteStore,
          cache: CloudHomeDirectoryCache(
            directoryPath: '${temporary.path}/cold-restart-directory-cache',
          ),
          ensureSource: (_) async => sourceKey,
        );
        controllers.add(controller);
        return controller;
      }

      CacheManager.debugDisableInitialScan = true;
      final firstStore = _Store({
        '/Comic/': [_file(bookPath)],
      });
      final first = createController(firstStore);
      await first.initialize();
      await first.cacheCurrentDirectory();
      expect(detailCalls, 1);
      expect(imageLoads, 1);
      expect(first.items.single.cover, coverUrl);
      final firstScope = jsonEncode([sourceKey, _account.id]);
      final record = await CloudHomeCoverCache().read(
        firstScope,
        first.items.single.entry,
      );
      expect(record, isNotNull);
      final cacheFile = await CacheManager().findCache(record!.cacheKey);
      expect(cacheFile, isNotNull);
      expect(await cacheFile!.readAsBytes(), png);

      controllers.remove(first);
      first.dispose();
      await CacheManager.resetForTesting();
      CacheManager.debugDisableInitialScan = true;

      final restartedStore = _Store({
        '/Comic/': [_file(bookPath)],
      });
      final restarted = createController(restartedStore);
      await restarted.initialize();
      await restarted.cacheCurrentDirectory();
      expect(detailCalls, 1);
      expect(imageLoads, 1);
      final restoredCover = restarted.items.single.cover!;
      expect(restoredCover, startsWith('file://'));
      final restoredFile = File(restoredCover.substring('file://'.length));
      expect(restoredFile.path, contains('Cloud Home 缓存 with spaces'));
      expect(await restoredFile.readAsBytes(), png);
      expect(restartedStore.calls, ['/Comic/']);

      controllers.remove(restarted);
      restarted.dispose();
      const secondAccount = StorageAccount(
        id: 'drive-two',
        backend: StorageBackend.webdav,
        driver: 'WebDAV',
        name: 'Second Drive',
        authorization: {},
      );
      const secondLibrary = RemoteLibrary(
        id: 'library-two',
        sourceKey: sourceKey,
        accountId: 'drive-two',
        directories: ['/Comic/'],
        name: 'Second account library',
        autoRefresh: false,
      );
      appdata.settings[remoteStorageAccountsSetting] = [
        _account.toJson(),
        secondAccount.toJson(),
      ];
      appdata.settings[remoteLibrariesSetting] = [
        _library.toJson(),
        secondLibrary.toJson(),
      ];
      appdata.settings[homeRemoteLibraryMountSetting] = CloudHomeLibraryMount(
        libraryId: secondLibrary.id,
      ).toJson();
      appdata.settings[homeRemoteLocationSetting] = null;
      final secondAccountStore = _Store({
        '/Comic/': [_file(bookPath)],
      });
      final secondScope = createController(secondAccountStore);
      await secondScope.initialize();
      await secondScope.cacheCurrentDirectory();
      expect(detailCalls, 2);
      expect(secondScope.items.single.cover, coverUrl);
      expect(secondAccountStore.calls, ['/Comic/']);
    },
  );

  test(
    'refresh warms the same path again after its remote version changes',
    () async {
      final store = _Store({
        '/Comic/': [_file('/Comic/book.pdf', eTag: 'one')],
      });
      var calls = 0;
      final controller = create(
        store,
        preloadComic: (_, _) async => 'cover-${++calls}',
      );
      await controller.initialize();
      await controller.preload(start: 0, count: 1);
      expect(controller.items.single.cover, 'cover-1');
      store.entries['/Comic/'] = [_file('/Comic/book.pdf', eTag: 'two')];
      await controller.refresh();
      await controller.preload(start: 0, count: 1);
      expect(controller.items.single.entry.eTag, 'two');
      expect(controller.items.single.cover, 'cover-2');
      expect(calls, 2);
    },
  );

  test(
    'failed details and covers retry without refetching successful details',
    () async {
      const sourceKey = 'cloud_home_preload_retry_test';
      final store = _Store({
        '/Comic/': [
          _file('/Comic/description-failure.pdf'),
          _file('/Comic/cover-failure.pdf'),
          _file('/Comic/no-cover.pdf'),
          _file('/Comic/window-extension.pdf'),
        ],
      });
      final detailsCalls = <String, int>{};
      final thumbnailCalls = <String, int>{};
      final source = _cloudHomeSource(sourceKey, (id) async {
        final attempt = detailsCalls.update(
          id,
          (value) => value + 1,
          ifAbsent: () => 1,
        );
        if (id.endsWith('description-failure.pdf') && attempt == 1) {
          return const Res.error('Comic details are temporarily unavailable');
        }
        final cover = id.endsWith('no-cover.pdf')
            ? ''
            : 'https://example.invalid/${id.split('/').last}.jpg';
        return Res(
          ComicDetails.fromJson({
            'title': id.split('/').last,
            'cover': cover,
            'tags': <String, Object?>{},
            'sourceKey': sourceKey,
            'comicId': id,
          }),
        );
      });
      final sourceManager = ComicSourceManager();
      sourceManager.add(source);
      ImageDownloader.configureThumbnailBytesOverride((url, _) async {
        final attempt = thumbnailCalls.update(
          url,
          (value) => value + 1,
          ifAbsent: () => 1,
        );
        if (url.contains('cover-failure.pdf') && attempt == 1) {
          throw StateError('Cover is temporarily unavailable');
        }
        return _validThumbnailPng();
      });
      addTearDown(() {
        sourceManager.remove(sourceKey);
        ImageDownloader.configureThumbnailBytesOverride(null);
      });

      final controller = CloudHomeController(
        accounts: storage,
        storeFactory: (_) => store,
        cache: CloudHomeDirectoryCache(
          directoryPath: '${temporary.path}/retry-cache',
        ),
        ensureSource: (_) async => sourceKey,
      );
      controllers.add(controller);
      await controller.initialize();
      expect(controller.sourceKey, sourceKey);
      expect(
        controller.items.map((item) => item.path),
        unorderedEquals([
          '/Comic/description-failure.pdf',
          '/Comic/cover-failure.pdf',
          '/Comic/no-cover.pdf',
          '/Comic/window-extension.pdf',
        ]),
      );
      expect(controller.items.every((item) => item.isReadable), isTrue);
      expect(ComicSource.find(sourceKey), same(source));

      await controller.preload(start: 0, count: 3);
      expect(detailsCalls, {
        '/Comic/description-failure.pdf': 1,
        '/Comic/cover-failure.pdf': 1,
        '/Comic/no-cover.pdf': 1,
      });
      expect(thumbnailCalls.values, everyElement(1));

      await controller.preload(start: 0, count: 3);
      expect(detailsCalls, {
        '/Comic/description-failure.pdf': 2,
        '/Comic/cover-failure.pdf': 1,
        '/Comic/no-cover.pdf': 1,
      });
      expect((thumbnailCalls.values.toList()..sort()), [1, 2]);

      final coversAfterRetry = {
        for (final item in controller.items) item.path: item.cover,
      };
      expect(coversAfterRetry['/Comic/description-failure.pdf'], isNotNull);
      expect(coversAfterRetry['/Comic/cover-failure.pdf'], isNotNull);
      expect(coversAfterRetry['/Comic/no-cover.pdf'], isNull);

      await controller.preload(start: 0, count: 4);
      expect(detailsCalls, {
        '/Comic/description-failure.pdf': 2,
        '/Comic/cover-failure.pdf': 1,
        '/Comic/no-cover.pdf': 1,
        '/Comic/window-extension.pdf': 1,
      });
      expect((thumbnailCalls.values.toList()..sort()), [1, 1, 2]);
    },
  );

  test('mixed image/PDF chapter folders remain browsable', () async {
    final store = _Store({
      '/Comic/': [_folder('/Comic/book/')],
      '/Comic/book/': [
        _folder('/Comic/book/第1话/'),
        _folder('/Comic/book/第2话/'),
      ],
      '/Comic/book/第1话/': [_file('/Comic/book/第1话/001.jpg')],
      '/Comic/book/第2话/': [_file('/Comic/book/第2话/part.pdf')],
    });
    final controller = create(store);
    await controller.initialize();
    await controller.preload(start: 0, count: 1);
    expect(controller.items.single.kind, CloudHomeItemKind.directory);
    await controller.openDirectory('/Comic/book/');
    expect(controller.items.length, 2);
  });

  test(
    'large image chapter trees do not trigger unbounded home probing',
    () async {
      final store = _Store({
        '/Comic/': [_folder('/Comic/book/')],
        '/Comic/book/': [
          for (var i = 0; i < 500; i++) _folder('/Comic/book/第$i话/'),
        ],
      });
      final controller = create(store);
      await controller.initialize();
      await controller.preload(start: 0, count: 1);
      expect(store.calls, ['/Comic/', '/Comic/book/']);
      expect(controller.items.single.kind, CloudHomeItemKind.directory);
      await controller.setDirectoryOverride(
        '/Comic/book/',
        CloudHomeDirectoryOverride.comic,
      );
      expect(controller.items.single.kind, CloudHomeItemKind.imageComic);
    },
  );

  test('external binding changes reach an already initialized home', () async {
    final store = _Store({
      '/Comic/': [_file('/Comic/old.pdf')],
      '/Other/': [_file('/Other/new.pdf')],
    });
    final controller = create(store);
    await controller.initialize();
    appdata.settings[homeRemoteLibraryMountSetting] =
        const CloudHomeLibraryMount(libraryId: 'other-library').toJson();
    await _untilController(
      controller,
      () => controller.directory == '/Other/' && !controller.isLoading,
    );
    expect(controller.items.single.name, 'new.pdf');
    await expectLater(
      controller.openDirectory('/OtherSibling/'),
      throwsArgumentError,
    );
  });

  test('unique legacy binding adopts its imported library source', () async {
    final store = _Store({
      '/Comic/': [_file('/Comic/book.pdf')],
    });
    final controller = create(store);
    await controller.initialize();
    expect(controller.mountedLibrary!.id, _library.id);
    expect(controller.sourceKey, _library.sourceKey);
    expect(readCloudHomeMount()!.libraryId, _library.id);
    expect(appdata.settings[homeRemoteLocationSetting], isNull);
    expect(readCloudHomeSources(), isEmpty);
  });

  test(
    'legacy manual folder choices migrate only within the adopted library',
    () async {
      final legacySource = cloudHomeLibrary(_location).sourceKey;
      appdata.settings['homeRemoteDirectoryOverrides'] = {
        legacySource: {'/Comic/book/': 'folder', '/Other/book/': 'comic'},
      };
      final controller = create(
        _Store({
          '/Comic/': [_folder('/Comic/book/')],
          '/Comic/book/': [_file('/Comic/book/1.pdf')],
        }),
      );
      await controller.initialize();
      await controller.preload(start: 0, count: 1);
      expect(
        controller.directoryOverride('/Comic/book/'),
        CloudHomeDirectoryOverride.folder,
      );
      expect(
        controller.directoryOverride('/Other/book/'),
        CloudHomeDirectoryOverride.automatic,
      );
      expect(controller.items.single.kind, CloudHomeItemKind.directory);
    },
  );

  test(
    'mixed PDF archives cannot be forced into an unreadable collection',
    () async {
      appdata.settings['homeRemoteDirectoryOverrides'] = {
        _library.sourceKey: {'/Comic/book/': 'comic'},
      };
      final controller = create(
        _Store({
          '/Comic/': [_folder('/Comic/book/')],
          '/Comic/book/': [
            _file('/Comic/book/1.pdf'),
            _file('/Comic/book/2.zip'),
          ],
        }),
      );
      await controller.initialize();
      expect(controller.items.single.kind, CloudHomeItemKind.directory);
      await controller.preload(start: 0, count: 1);
      expect(controller.items.single.kind, CloudHomeItemKind.directory);
      await expectLater(
        controller.setDirectoryOverride(
          '/Comic/book/',
          CloudHomeDirectoryOverride.comic,
        ),
        throwsA(isA<CloudHomeUnsupportedComicFolder>()),
      );
      await controller.openDirectory('/Comic/book/');
      expect(controller.items, hasLength(2));
    },
  );

  test(
    'opening an unclassified PDF collection resolves only that item without covers',
    () async {
      var warmed = 0;
      final store = _Store({
        '/Comic/': [_folder('/Comic/book/')],
        '/Comic/book/': [_file('/Comic/book/1.pdf')],
      });
      final controller = create(
        store,
        preloadComic: (_, _) async {
          warmed++;
          return null;
        },
      );
      await controller.initialize();
      expect(controller.items.single.kind, CloudHomeItemKind.directory);
      final resolved = await controller.resolveItemForOpen(
        controller.items.single,
      );
      expect(resolved!.kind, CloudHomeItemKind.pdfCollection);
      expect(resolved.isReadable, isTrue);
      expect(controller.directory, '/Comic/');
      expect(store.calls, ['/Comic/', '/Comic/book/']);
      expect(warmed, 0);
    },
  );

  test(
    'manual refresh reclassifies direct children even when directory metadata is unchanged',
    () async {
      final store = _Store({
        '/Comic/': [_folder('/Comic/book/')],
        '/Comic/book/': [_file('/Comic/book/1.pdf')],
      });
      final controller = create(store);
      await controller.initialize();
      await controller.preload(start: 0, count: 1);
      expect(controller.items.single.kind, CloudHomeItemKind.pdfCollection);
      store.entries['/Comic/book/'] = [
        _file('/Comic/book/1.pdf'),
        _file('/Comic/book/2.zip'),
      ];
      await controller.refresh();
      await controller.preload(start: 0, count: 1);
      expect(controller.items.single.kind, CloudHomeItemKind.directory);
      expect(store.calls.where((path) => path == '/Comic/book/'), hasLength(2));
      await controller.openDirectory('/Comic/book/');
      expect(controller.items, hasLength(2));
    },
  );

  test(
    'an old item cannot resolve through a different mounted account at the same path',
    () async {
      const otherAccount = StorageAccount(
        id: 'second-drive',
        backend: StorageBackend.webdav,
        driver: 'WebDAV',
        name: 'Second drive',
        authorization: {},
      );
      const duplicatePathLibrary = RemoteLibrary(
        id: 'duplicate-path',
        sourceKey: 'remote_library_duplicate_path',
        accountId: 'second-drive',
        directories: ['/Comic/'],
        name: 'Same path on another account',
        autoRefresh: false,
      );
      appdata.settings[remoteStorageAccountsSetting] = [
        _account.toJson(),
        otherAccount.toJson(),
      ];
      appdata.settings[remoteLibrariesSetting] = [
        _library.toJson(),
        duplicatePathLibrary.toJson(),
      ];
      final store = _Store({
        '/Comic/': [_folder('/Comic/book/')],
        '/Comic/book/': [_file('/Comic/book/1.pdf')],
      });
      final controller = create(store);
      await controller.initialize();
      final oldItem = controller.items.single;
      await controller.bindLibrary(duplicatePathLibrary.id);
      final before = store.calls.length;
      expect(await controller.resolveItemForOpen(oldItem), isNull);
      expect(store.calls, hasLength(before));
      final current = await controller.resolveItemForOpen(
        controller.items.single,
      );
      expect(current!.kind, CloudHomeItemKind.pdfCollection);
      expect(store.calls.last, '/Comic/book/');
    },
  );

  test(
    'a pre-refresh child response cannot overwrite newer classification or disk cache',
    () async {
      final old = Completer<List<RemoteEntry>>();
      final started = Completer<void>();
      var childCalls = 0;
      final store =
          _Store({
              '/Comic/': [_folder('/Comic/book/')],
              '/Comic/book/': [
                _file('/Comic/book/1.pdf'),
                _file('/Comic/book/2.zip'),
              ],
            })
            ..onList = (path) async {
              if (path == '/Comic/book/' && ++childCalls == 1) {
                started.complete();
                return old.future;
              }
              return null;
            };
      final controller = create(store);
      await controller.initialize();
      final previous = controller.preload(start: 0, count: 1);
      await started.future;
      await controller.refresh();
      await controller.preload(start: 0, count: 1);
      expect(controller.items.single.kind, CloudHomeItemKind.directory);
      old.complete([_file('/Comic/book/1.pdf')]);
      await previous;
      expect(controller.items.single.kind, CloudHomeItemKind.directory);
      controller.dispose();
      final offline = create(
        _Store({})..onList = (_) async => throw StateError('Offline'),
      );
      await offline.initialize();
      await offline.preload(start: 0, count: 1);
      expect(offline.items.single.kind, CloudHomeItemKind.directory);
    },
  );

  test(
    'ambiguous legacy locations require an imported library selection',
    () async {
      appdata.settings[remoteLibrariesSetting] = [
        _library.toJson(),
        _otherLibrary.toJson(),
        const RemoteLibrary(
          id: 'overlapping',
          sourceKey: 'remote_library_overlapping',
          accountId: 'drive',
          directories: ['/Comic/'],
          name: 'Overlapping',
          autoRefresh: false,
        ).toJson(),
      ];
      final store = _Store({});
      final controller = create(store);
      await controller.initialize();
      expect(controller.mountedLibrary, isNull);
      expect(controller.location, isNull);
      expect(store.calls, isEmpty);
      expect(readCloudHomeSources(), isEmpty);
      await expectLater(controller.bind(_location), throwsArgumentError);
      await controller.bindLibrary(_library.id);
      expect(controller.directory, '/Comic/');
      expect(controller.sourceKey, _library.sourceKey);
    },
  );

  test(
    'multiple roots use a virtual library home without listing the server root',
    () async {
      final multi = _library.copyWith(directories: ['/Comic/', '/Other/']);
      appdata.settings[remoteLibrariesSetting] = [multi.toJson()];
      appdata.settings[homeRemoteLibraryMountSetting] = CloudHomeLibraryMount(
        libraryId: multi.id,
      ).toJson();
      final store = _Store({
        '/Comic/': [_folder('/Comic/series/')],
        '/Other/': [_file('/Other/book.pdf')],
      });
      final controller = create(store);
      await controller.initialize();
      expect(controller.isVirtualLibraryRoot, isTrue);
      expect(controller.directory, isEmpty);
      expect(controller.items.map((item) => item.path), ['/Comic/', '/Other/']);
      expect(controller.items.every((item) => !item.isReadable), isTrue);
      expect(controller.canGoUp, isFalse);
      expect(store.calls, isEmpty);
      await controller.openDirectory('/Other/');
      expect(controller.directory, '/Other/');
      expect(controller.canGoUp, isTrue);
      await controller.goUp();
      expect(controller.isVirtualLibraryRoot, isTrue);
      expect(store.calls, ['/Other/']);
      await expectLater(controller.openDirectory('/'), throwsArgumentError);
      await expectLater(
        controller.openDirectory('/OtherSibling/'),
        throwsArgumentError,
      );
      await expectLater(
        controller.openDirectory('/Comic/../'),
        throwsFormatException,
      );
    },
  );

  test(
    'optional home directory and its picker stay inside imported roots',
    () async {
      final multi = _library.copyWith(directories: ['/Comic/', '/Other/']);
      appdata.settings[remoteLibrariesSetting] = [multi.toJson()];
      final store = _Store({
        '/Comic/': [_folder('/Comic/series/'), _file('/Comic/book.pdf')],
        '/Comic/series/': [_folder('/Comic/series/next/')],
        '/Other/': [],
      });
      final controller = create(store);
      await controller.initialize();
      final roots = await controller.listLibraryDirectories(multi.id);
      expect(roots.map((entry) => entry.path), ['/Comic/', '/Other/']);
      final folders = await controller.listLibraryDirectories(
        multi.id,
        directory: '/Comic/',
      );
      expect(folders.map((entry) => entry.path), ['/Comic/series/']);
      await expectLater(
        controller.listLibraryDirectories(multi.id, directory: '/'),
        throwsArgumentError,
      );
      await controller.openDirectory('/Comic/series/');
      await controller.setCurrentDirectoryAsHome();
      expect(controller.mount!.directory, '/Comic/series/');
      expect(controller.canGoUp, isFalse);
      await expectLater(
        controller.openDirectory('/Other/'),
        throwsArgumentError,
      );
      expect(controller.allowsDirectory('/Other/'), isTrue);
      await controller.bindLibrary(multi.id);
      expect(controller.isVirtualLibraryRoot, isTrue);
    },
  );

  test(
    'nested imported roots return through the root that was actually entered',
    () async {
      final nested = _library.copyWith(
        directories: ['/Comic/', '/Comic/Series/'],
      );
      appdata.settings[remoteLibrariesSetting] = [nested.toJson()];
      appdata.settings[homeRemoteLibraryMountSetting] = CloudHomeLibraryMount(
        libraryId: nested.id,
      ).toJson();
      final controller = create(
        _Store({
          '/Comic/': [_folder('/Comic/Series/')],
          '/Comic/Series/': [],
        }),
      );
      await controller.initialize();
      await controller.openDirectory('/Comic/');
      await controller.openDirectory('/Comic/Series/');
      await controller.goUp();
      expect(controller.directory, '/Comic/');
      await controller.goUp();
      expect(controller.isVirtualLibraryRoot, isTrue);
      await controller.openDirectory('/Comic/Series/');
      await controller.goUp();
      expect(controller.isVirtualLibraryRoot, isTrue);
    },
  );

  test(
    'library edits refresh the mount and deletion does not retain an orphan account binding',
    () async {
      final store = _Store({
        '/Comic/': [_folder('/Comic/series/')],
        '/Comic/series/': [],
        '/Other/': [_file('/Other/new.pdf')],
      });
      final controller = create(store);
      await controller.initialize();
      await controller.openDirectory('/Comic/series/');
      appdata.settings[remoteLibrariesSetting] = [
        _library.copyWith(name: 'Renamed').toJson(),
      ];
      await _untilController(
        controller,
        () =>
            controller.mountedLibrary?.name == 'Renamed' &&
            !controller.isLoading,
      );
      expect(controller.directory, '/Comic/series/');
      appdata.settings[remoteLibrariesSetting] = [
        _library.copyWith(directories: ['/Other/']).toJson(),
      ];
      await _untilController(
        controller,
        () => controller.directory == '/Other/' && !controller.isLoading,
      );
      expect(controller.mount!.directory, isNull);
      appdata.settings[remoteLibrariesSetting] = [];
      await _untilController(
        controller,
        () => controller.mountedLibrary == null,
      );
      expect(controller.location, isNull);
      expect(controller.items, isEmpty);
      expect(controller.error, contains('unavailable'));
    },
  );
}

Future<void> _untilController(
  CloudHomeController controller,
  bool Function() ready,
) {
  final completed = Completer<void>();
  void changed() {
    if (!completed.isCompleted && ready()) completed.complete();
  }

  // The controller publishes completion after its real cache/network I/O.
  // A fixed number of zero-duration turns can expire before that I/O returns.
  controller.addListener(changed);
  changed();
  return completed.future.whenComplete(
    () => controller.removeListener(changed),
  );
}

class _CanonicalController extends CloudHomeController {
  _CanonicalController({
    required RemoteStorageAccounts accounts,
    required RemoteFileStore store,
    required CloudHomeDirectoryCache cache,
  }) : super(
         accounts: accounts,
         storeFactory: (_) => store,
         cache: cache,
         ensureSource: (library) async => library.sourceKey,
         preloadComic: (_, _) async => null,
       );

  @override
  String comicIdFor(String path) =>
      path.startsWith('/Comic/') ? path.substring('/Comic/'.length) : path;
}

class _Store implements RemoteFileStore {
  _Store(this.entries);
  final Map<String, List<RemoteEntry>> entries;
  Future<List<RemoteEntry>?> Function(String)? onList;
  final calls = <String>[];
  int active = 0;
  int maxActive = 0;

  @override
  StorageAccount get account => _account;

  @override
  Future<List<RemoteEntry>> list(
    String directory, {
    bool refresh = false,
  }) async {
    calls.add(directory);
    active++;
    if (active > maxActive) maxActive = active;
    try {
      return await onList?.call(directory) ?? entries[directory] ?? const [];
    } finally {
      active--;
    }
  }

  @override
  Future<void> cancelAll() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ComicSource _cloudHomeSource(
  String key,
  Future<Res<ComicDetails>> Function(String id) loadComicInfo,
) => ComicSource(
  'Cloud Home test',
  key,
  null,
  null,
  null,
  null,
  const [],
  null,
  null,
  loadComicInfo,
  null,
  null,
  null,
  null,
  '',
  '',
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
