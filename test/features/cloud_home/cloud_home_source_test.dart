import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_plus/features/cloud_home/cloud_home_source.dart';
import 'package:venera_plus/features/comic_source/comic_source.dart';
import 'package:venera_plus/features/remote_library/remote_library.dart';
import 'package:venera_plus/features/remote_library/remote_archive_comic.dart';
import 'package:venera_plus/features/remote_library/remote_library_repository.dart';
import 'package:venera_plus/foundation/app.dart';
import 'package:venera_plus/foundation/appdata.dart';
import 'package:venera_plus/network/remote_storage/remote_storage.dart';

const _account = StorageAccount(
  id: 'drive',
  backend: StorageBackend.webdav,
  driver: 'WebDAV',
  name: 'Drive',
  authorization: {},
);
const _importedLibrary = RemoteLibrary(
  id: 'imported-library',
  sourceKey: 'remote_library_imported',
  accountId: 'drive',
  directories: ['/Comic/'],
  name: 'Imported library',
  autoRefresh: false,
);

void main() {
  late Directory temporary;
  late _Store store;
  late _Accounts accounts;

  setUp(() {
    temporary = Directory.systemTemp.createTempSync(
      'venera-cloud-home-source-',
    );
    App.dataPath = temporary.path;
    App.cachePath = temporary.path;
    appdata.settings.replaceAll({
      remoteStorageAccountsSetting: [_account.toJson()],
    });
    store = _Store();
    accounts = _Accounts(store);
  });

  tearDown(() async {
    for (final relation in readCloudHomeSources()) {
      ComicSourceManager().remove(relation.sourceKey);
    }
    ComicSourceManager().remove(_importedLibrary.sourceKey);
    await RemoteLibraryEngines.cancelAll();
    await RemoteLibrarySource.resetCacheForTesting();
    accounts.dispose();
    await temporary.delete(recursive: true);
  });

  test(
    'mounting an imported library retains its explore source without scanning',
    () async {
      appdata.settings[remoteLibrariesSetting] = [_importedLibrary.toJson()];
      final key = await ensureImportedCloudHomeSource(
        _importedLibrary,
        accounts: accounts,
      );
      expect(key, _importedLibrary.sourceKey);
      final source = ComicSource.find(key)!;
      final engine = RemoteLibraryEngines.find(key)!;
      expect(source.explorePages, isNotEmpty);
      expect(source.searchPageData, isNotNull);
      expect(source.handleClickTagEvent, isNotNull);
      expect(readCloudHomeSources(), isEmpty);
      expect(store.calls, isEmpty);
      await ensureImportedCloudHomeSource(_importedLibrary, accounts: accounts);
      expect(ComicSource.find(key), same(source));
      expect(RemoteLibraryEngines.find(key), same(engine));
      expect(source.explorePages, isNotEmpty);
      expect(store.calls, isEmpty);
    },
  );

  test(
    'file sources are stable, retained, and never start recursive indexing',
    () async {
      const first = RemoteLocation(accountId: 'drive', directory: '/Comic/');
      final firstKey = await ensureCloudHomeSource(first, accounts: accounts);
      expect(
        firstKey,
        cloudHomeLibrary(
          const RemoteLocation(accountId: 'drive', directory: 'Comic'),
        ).sourceKey,
      );
      final source = ComicSource.find(firstKey)!;
      expect(source.explorePages, isEmpty);
      expect(source.searchPageData, isNull);
      expect(source.handleClickTagEvent, isNull);
      final engine = RemoteLibraryEngines.find(firstKey)!;
      expect((await engine.loadComics(1)).error, isFalse);
      expect((await engine.availableTags()).error, isFalse);
      expect(store.calls, isEmpty);
      await RemoteLibraryEngines.find(firstKey)!.synchronize(force: true);
      expect(store.calls, isEmpty);

      final otherKey = await ensureCloudHomeSource(
        const RemoteLocation(accountId: 'drive', directory: '/Other/'),
        accounts: accounts,
      );
      expect(otherKey, isNot(firstKey));
      expect(readCloudHomeSources(), hasLength(2));
      expect(ComicSource.find(firstKey), isNotNull);
      expect(
        findCloudHomeSource(firstKey)!.id,
        RemoteLibraryEngines.find(firstKey)!.libraryId,
      );

      store.entries['/Comic/book/'] = [
        const RemoteEntry(
          name: '1.jpg',
          path: '/Comic/book/1.jpg',
          isDirectory: false,
        ),
      ];
      final details = await ComicSource.find(firstKey)!.loadComicInfo!(
        '/Comic/book/',
      );
      expect(details.error, isFalse);
      final pages = await ComicSource.find(firstKey)!.loadComicPages!(
        '/Comic/book/',
        null,
      );
      expect(pages.data, ['/Comic/book/1.jpg']);
      expect(store.calls, ['/Comic/book/']);
    },
  );

  test(
    'reader snapshot is invalidated when a directly listed PDF changes',
    () async {
      const location = RemoteLocation(accountId: 'drive', directory: '/Comic/');
      final key = await ensureCloudHomeSource(location, accounts: accounts);
      final library = findCloudHomeSource(key)!;
      final configKey = 'remote-library:${library.id}';
      final archive = RemoteArchiveComic(
        path: '/Comic/book.pdf',
        size: 100,
        eTag: 'old',
        pdfPageCount: 1,
      );
      await RemoteLibraryRepository.instance.upsertSnapshot(
        configKey,
        RemoteLibraryCachedComic(
          id: '/Comic/book.pdf',
          sortIndex: 0,
          title: 'book',
          author: '',
          tags: [],
          cover: archive.imageKey(),
          remoteETag: 'old',
          remoteModifiedAt: null,
          snapshot: {
            'formatVersion': remoteLibrarySnapshotFormatVersion,
            'title': 'book',
            'cover': archive.imageKey(),
            'archive': archive.toJson(),
          },
        ),
      );
      final engine = RemoteLibraryEngines.find(key)!;
      await engine.prepareDirectoryBrowserEntry(
        const RemoteEntry(
          name: 'book.pdf',
          path: '/Comic/book.pdf',
          isDirectory: false,
          size: 100,
          eTag: 'old',
        ),
      );
      expect(
        (await RemoteLibraryRepository.instance.find(
          configKey,
          '/Comic/book.pdf',
        ))!.isReady,
        isTrue,
      );
      await engine.prepareDirectoryBrowserEntry(
        const RemoteEntry(
          name: 'book.pdf',
          path: '/Comic/book.pdf',
          isDirectory: false,
          size: 200,
          eTag: 'new',
        ),
      );
      final changed = (await RemoteLibraryRepository.instance.find(
        configKey,
        '/Comic/book.pdf',
      ))!;
      expect(changed.id, '/Comic/book.pdf');
      expect(changed.isReady, isFalse);
      expect(store.calls, isEmpty);
    },
  );

  test(
    'account alias remapping preserves home bindings and source identities',
    () async {
      final original = cloudHomeLibrary(
        const RemoteLocation(accountId: 'old-drive', directory: '/Comic/'),
      );
      appdata.settings[homeRemoteSourcesSetting] = [
        {...original.toJson(), 'accountId': 'drive'},
      ];
      final restored = cloudHomeLibrary(
        const RemoteLocation(accountId: 'drive', directory: '/Comic/'),
      );
      expect(restored.sourceKey, original.sourceKey);
      expect(restored.id, original.id);
      expect(restored.accountId, 'drive');
      expect(findCloudHomeSource(restored.sourceKey)!.id, restored.id);
    },
  );

  test('malformed imported home relations do not block valid sources', () {
    final valid = cloudHomeLibrary(
      const RemoteLocation(accountId: 'drive', directory: '/Comic/'),
    );
    appdata.settings[homeRemoteSourcesSetting] = [
      {'id': 3, 'sourceKey': []},
      {
        ...valid.toJson(),
        'directories': ['../outside'],
      },
      valid.toJson(),
    ];
    expect(readCloudHomeSources().single.sourceKey, valid.sourceKey);
  });
}

class _Accounts extends RemoteStorageAccounts {
  _Accounts(this.store);
  final _Store store;
  @override
  RemoteFileStore storeFor(
    String accountId, {
    bool optimizeWebDavTransfers = false,
  }) => store;
}

class _Store implements RemoteFileStore {
  final entries = <String, List<RemoteEntry>>{};
  final calls = <String>[];
  @override
  StorageAccount get account => _account;
  @override
  Future<List<RemoteEntry>> list(
    String directory, {
    bool refresh = false,
  }) async {
    calls.add(directory);
    return entries[directory] ?? [];
  }

  @override
  Future<void> cancelAll() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
