import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_plus/features/remote_library/remote_library.dart';
import 'package:venera_plus/foundation/app.dart';
import 'package:venera_plus/foundation/appdata.dart';
import 'package:venera_plus/network/remote_storage/remote_storage.dart';

void main() {
  late Directory dataDir;
  late RemoteStorageAccounts storage;
  late Map<String, dynamic> previousImplicitData;

  setUp(() {
    dataDir = Directory.systemTemp.createTempSync('venera-remote-accounts-');
    App.dataPath = dataDir.path;
    appdata.settings.replaceAll({});
    previousImplicitData = appdata.implicitData;
    appdata.implicitData = {};
    storage = RemoteStorageAccounts();
  });

  tearDown(() async {
    storage.dispose();
    appdata.implicitData = previousImplicitData;
    await dataDir.delete(recursive: true);
  });

  test('115 新建漫画库默认手动更新，保留已有库明确开启的设置', () {
    const account115 = StorageAccount(
      id: 'account',
      backend: StorageBackend.openlist,
      driver: '115 Open',
      name: '115',
      authorization: {'access_token': 'access', 'refresh_token': 'refresh'},
    );
    appdata.settings[remoteStorageAccountsSetting] = [account115.toJson()];
    final library = RemoteComicLibraryRegistry.create(
      accountId: account115.id,
      directories: ['/Comics'],
      name: '115 漫画',
    );
    expect(library.autoRefresh, isFalse);
    expect(
      RemoteLibrary.fromJson(
        library.copyWith(autoRefresh: true).toJson(),
      ).autoRefresh,
      isTrue,
    );
  });

  test(
    '115 Open defaults apply to saved/imported accounts and retain custom values',
    () async {
      const saved115 = StorageAccount(
        id: 'saved-115',
        backend: StorageBackend.openlist,
        driver: '115 Open',
        name: 'Saved 115',
        authorization: {
          'access_token': 'saved-token',
          'page_size': 200,
          'limit_rate': 1,
          'opaque_config': {'mode': 'preserve'},
        },
      );
      final saved = await storage.save(saved115);
      expect(saved.authorization, {
        'access_token': 'saved-token',
        'page_size': 500,
        'limit_rate': 1,
        'opaque_config': {'mode': 'preserve'},
      });

      const imported115 = StorageAccount(
        id: 'imported-115',
        backend: StorageBackend.openlist,
        driver: '115 Open',
        name: 'Imported 115',
        authorization: {
          'access_token': 'imported-token',
          'page_size': 0,
          'limit_rate': 0,
          'opaque_config': {'imported': true},
        },
      );
      await storage.mergeImportedSettings([imported115.toJson()]);
      expect(storage.account(imported115.id)!.authorization, {
        'access_token': 'imported-token',
        'page_size': 500,
        'limit_rate': 1,
        'opaque_config': {'imported': true},
      });

      const custom115 = StorageAccount(
        id: 'custom-115',
        backend: StorageBackend.openlist,
        driver: '115 Open',
        name: 'Custom 115',
        authorization: {
          'access_token': 'custom-token',
          'page_size': 300,
          'limit_rate': 2,
          'opaque_config': {'custom': true},
        },
      );
      final custom = await storage.save(custom115);
      expect(custom.authorization, custom115.authorization);
      expect(saved.id, saved115.id);
    },
  );

  test(
    'legacy 115 Open migrates on safe use with latest native auth intact',
    () async {
      const id = 'legacy-115';
      const local115 = StorageAccount(
        id: id,
        backend: StorageBackend.openlist,
        driver: '115 Open',
        name: 'Legacy 115',
        oauthCallbackUrl: 'callback-preserved',
        authorization: {
          'access_token': 'local-token',
          'page_size': 200,
          'limit_rate': 1,
          'opaque_config': {'old': true},
        },
        status: StorageAuthorizationStatus.unknown,
        statusMessage: 'status-preserved',
      );
      const google = StorageAccount(
        id: 'google-drive',
        backend: StorageBackend.openlist,
        driver: 'GoogleDrive',
        name: 'Google Drive',
        authorization: {
          'refresh_token': 'google-token',
          'page_size': 200,
          'limit_rate': 1,
          'unrelated_config': {'keep': true},
        },
      );
      const webdav = StorageAccount(
        id: 'webdav-drive',
        backend: StorageBackend.webdav,
        driver: 'webdav',
        name: 'WebDAV',
        authorization: {'url': 'https://example.invalid/dav', 'user': 'alice'},
      );
      final latestNative115 = <String, dynamic>{
        'access_token': 'native-refreshed-token',
        'refresh_token': 'native-refresh-token',
        'page_size': 200,
        'limit_rate': 1,
        'opaque_token': {'generation': 9, 'value': 'native-opaque'},
        'driver_config': {'endpoint': 'native-endpoint', 'flag': true},
      };
      final rpc = _Open115DefaultsRpc({
        id: latestNative115,
        google.id: google.authorization,
      });
      storage.configureOpenList(rpc, dataDir: dataDir.path);
      appdata.settings[remoteStorageAccountsSetting] = [
        local115.toJson(),
        google.toJson(),
        webdav.toJson(),
      ];
      appdata.settings['unrelatedPreference'] = {'keep': true};
      final store = storage.storeFor(id);
      addTearDown(() => storage.release(store));

      expect(await store.list('/'), isEmpty);

      expect(rpc.saved, hasLength(1));
      expect(rpc.saved.single['id'], id);
      expect(rpc.saved.single['driver'], '115 Open');
      expect(rpc.saved.single['name'], local115.name);
      expect(rpc.saved.single['addition'], {
        ...latestNative115,
        'page_size': 500,
        'limit_rate': 1,
      });
      final migrated = storage.account(id)!;
      expect(migrated.id, local115.id);
      expect(migrated.driver, local115.driver);
      expect(migrated.name, local115.name);
      expect(migrated.oauthCallbackUrl, local115.oauthCallbackUrl);
      expect(migrated.status, local115.status);
      expect(migrated.statusMessage, local115.statusMessage);
      expect(migrated.authorization, rpc.saved.single['addition']);
      expect(storage.account(google.id)!.toJson(), google.toJson());
      expect(storage.account(webdav.id)!.toJson(), webdav.toJson());
      expect(appdata.settings['unrelatedPreference'], {'keep': true});

      await store.list('/again');
      expect(rpc.saved, hasLength(1));
    },
  );

  test(
    'pending 115 import wins over an in-flight first-use migration',
    () async {
      const id = 'racing-115';
      const legacy = StorageAccount(
        id: id,
        backend: StorageBackend.openlist,
        driver: '115 Open',
        name: 'Racing 115',
        authorization: {
          'access_token': 'stable-access',
          'refresh_token': 'stable-refresh',
          'page_size': 200,
          'limit_rate': 1,
        },
        status: StorageAuthorizationStatus.invalid,
      );
      const google = StorageAccount(
        id: 'racing-google',
        backend: StorageBackend.openlist,
        driver: 'GoogleDrive',
        name: 'Google Drive',
        authorization: {'refresh_token': 'google-stable'},
      );
      final native115 = <String, dynamic>{
        ...legacy.authorization,
        'opaque_token': 'native-legacy-opaque',
        'driver_config': {'native': 'legacy'},
      };
      final replacement = legacy.copyWith(
        status: StorageAuthorizationStatus.unknown,
        clearStatusMessage: true,
        authorization: {
          'access_token': 'imported-access',
          'refresh_token': 'imported-refresh',
          'page_size': 500,
          'limit_rate': 1,
          'opaque_token': 'imported-opaque',
          'driver_config': {'imported': 'authoritative'},
        },
      );
      final rpc = _Open115DefaultsRpc({
        id: native115,
        google.id: google.authorization,
      }, pauseAccountsOnCall: 2);
      storage.configureOpenList(rpc, dataDir: dataDir.path);
      appdata.settings[remoteStorageAccountsSetting] = [
        legacy.toJson(),
        google.toJson(),
      ];
      final store = storage.storeFor(id);
      addTearDown(() => storage.release(store));

      final firstList = store.list('/first');
      await rpc.pausedAccountsStarted.future;
      await storage.mergeImportedSettings([replacement.toJson()]);
      final joinedList = store.list('/joined');
      await pumpEventQueue();
      expect(rpc.listNativeSnapshots, isEmpty);

      rpc.releasePausedAccounts.complete();
      expect(await Future.wait([firstList, joinedList]), [isEmpty, isEmpty]);

      expect(rpc.saved, hasLength(1));
      expect(rpc.saved.single['id'], id);
      expect(rpc.saved.single['addition'], replacement.authorization);
      expect(rpc.listNativeSnapshots, hasLength(2));
      expect(rpc.listNativeSnapshots, everyElement(replacement.authorization));
      expect(storage.account(id)!.authorization, replacement.authorization);
      expect(storage.account(id)!.id, id);
      expect(storage.account(google.id)!.toJson(), google.toJson());
      expect(appdata.settings.containsKey('pendingOpenListAccounts'), isFalse);
    },
  );

  test(
    'explicit 115 save cannot be overwritten by an older defaults write',
    () async {
      const id = 'saving-115';
      const legacy = StorageAccount(
        id: id,
        backend: StorageBackend.openlist,
        driver: '115 Open',
        name: 'Saving 115',
        authorization: {
          'access_token': 'legacy-access',
          'refresh_token': 'legacy-refresh',
          'page_size': 200,
          'limit_rate': 1,
        },
      );
      final native115 = {
        ...legacy.authorization,
        'opaque_token': 'native-legacy',
        'driver_config': {'source': 'native'},
      };
      final replacement = legacy.copyWith(
        authorization: {
          'access_token': 'new-access',
          'refresh_token': 'new-refresh',
          'page_size': 500,
          'limit_rate': 1,
          'opaque_token': 'new-opaque',
          'driver_config': {'source': 'explicit-save'},
        },
      );
      final rpc = _Open115DefaultsRpc({
        id: native115,
      }, pauseSaveAccountOnCall: 1);
      storage.configureOpenList(rpc, dataDir: dataDir.path);
      appdata.settings[remoteStorageAccountsSetting] = [legacy.toJson()];
      final store = storage.storeFor(id);
      addTearDown(() => storage.release(store));

      final listing = store.list('/');
      await rpc.pausedSaveStarted.future;
      final saving = storage.save(replacement);
      await pumpEventQueue();
      expect(rpc.saved, hasLength(1));

      rpc.releasePausedSave.complete();
      await expectLater(
        listing,
        throwsA(
          isA<RemoteStorageException>().having(
            (error) => error.code,
            'code',
            'cancelled',
          ),
        ),
      );
      await saving;

      expect(storage.account(id)!.authorization, replacement.authorization);
      expect(rpc.additions[id], replacement.authorization);
      expect(rpc.saved, hasLength(2));
      expect(rpc.saved.last['id'], id);
      expect(rpc.saved.last['addition'], replacement.authorization);
      expect(await store.list('/after-save'), isEmpty);
      expect(rpc.listNativeSnapshots.last, replacement.authorization);
    },
  );

  test('限流跨用途与重启生效，并写入本机冷却时间', () async {
    final rpc = _RateLimitedRpc();
    storage.configureOpenList(rpc);
    appdata.settings[remoteStorageAccountsSetting] = [_account.toJson()];
    final browsing = storage.open(_account);
    final sync = storage.open(_account);
    await expectLater(
      browsing.list('/Comics/'),
      throwsA(isA<RemoteStorageException>()),
    );
    await expectLater(
      sync.readText('/sync.json'),
      throwsA(
        isA<RemoteStorageException>().having(
          (error) => error.retryAt,
          '冷却时间',
          isNotNull,
        ),
      ),
    );
    final persisted =
        jsonDecode(
              await File('${dataDir.path}/implicitData.json').readAsString(),
            )
            as Map;
    expect(
      (persisted['remoteStorageCooldowns'] as Map)[_account.id],
      isA<int>(),
    );
    appdata.implicitData = Map<String, dynamic>.from(persisted);
    final restarted = RemoteStorageAccounts(openListRpc: rpc);
    await expectLater(
      restarted.open(_account).link('/cover.jpg'),
      throwsA(isA<RemoteStorageException>()),
    );
    restarted.dispose();
    expect(rpc.operations, 1);
  });

  test('账号存储手动刷新缓存目录后返回新增文件并更新后续列表', () async {
    final rpc = _CachedDirectoryRpc();
    storage.configureOpenList(rpc);
    appdata.settings[remoteStorageAccountsSetting] = [_account.toJson()];
    final store = storage.storeFor(_account.id);
    addTearDown(() => storage.release(store));

    final initial = await store.list('/Comics');
    expect(initial.map((entry) => entry.name), ['已有.cbz']);

    rpc.files.add('新增.cbz');
    final cached = await store.list('/Comics/');
    expect(cached.map((entry) => entry.name), ['已有.cbz']);

    final refreshed = await store.list('/Comics', refresh: true);
    expect(refreshed.map((entry) => entry.path), [
      '/Comics/已有.cbz',
      '/Comics/新增.cbz',
    ]);
    expect(refreshed.every((entry) => !entry.isDirectory), isTrue);
    final afterRefresh = await store.list('/Comics/');
    expect(afterRefresh.map((entry) => entry.name), ['已有.cbz', '新增.cbz']);
  });

  test('saves the first library when no library setting exists', () async {
    appdata.settings[remoteStorageAccountsSetting] = [_account.toJson()];
    expect(appdata.settings[remoteLibrariesSetting], isNull);

    final library = await storage.saveLibrary(
      const RemoteLibrary(
        id: '',
        sourceKey: '',
        accountId: 'account',
        directories: ['/Comics'],
        name: 'Comics',
      ),
    );

    expect(library.id, isNotEmpty);
    expect(library.sourceKey, 'remote_library_${library.id}');
    expect(library.directories, ['/Comics/']);
    expect(storage.libraries.single.toJson(), library.toJson());
    final saved =
        jsonDecode(await File('${dataDir.path}/appdata.json').readAsString())
            as Map<String, dynamic>;
    expect(saved['settings'][remoteLibrariesSetting], [library.toJson()]);
  });

  test('saves the first account when no account setting exists', () async {
    expect(appdata.settings[remoteStorageAccountsSetting], isNull);

    await storage.save(_account);

    expect(storage.accounts.single.toJson(), _account.toJson());
    final saved =
        jsonDecode(await File('${dataDir.path}/appdata.json').readAsString())
            as Map<String, dynamic>;
    expect(saved['settings'][remoteStorageAccountsSetting], [
      _account.toJson(),
    ]);
  });

  test('account names are unique when adding and renaming', () async {
    await storage.save(_account);
    await expectLater(
      storage.save(_account.copyWith(id: '', name: ' drive ')),
      throwsArgumentError,
    );
    final other = _account.copyWith(id: 'other', name: 'Other');
    await storage.save(other);
    await expectLater(
      storage.save(other.copyWith(name: 'DRIVE')),
      throwsArgumentError,
    );
    await storage.save(_account.copyWith(name: ' Drive '));
    expect(storage.accounts, hasLength(2));
    expect(storage.account(_account.id)?.name, 'Drive');
    expect(storage.availableName('Drive'), 'Drive (2)');
    expect(storage.account(other.id)?.name, 'Other');
  });

  for (final localWinsId in [false, true]) {
    test(
      'name merge preserves library identities and paths, local id wins=$localWinsId',
      () async {
        final local = _account.copyWith(
          id: localWinsId ? 'a-local' : 'z-local',
        );
        final incoming = local.copyWith(
          id: localWinsId ? 'z-remote' : 'a-remote',
          authorization: {'refresh_token': 'remote'},
        );
        final canonicalId = localWinsId ? local.id : incoming.id;
        appdata.settings[remoteStorageAccountsSetting] = [local.toJson()];
        final captured = storage.captureLocalAccounts();
        appdata.settings.replaceAll({
          remoteStorageAccountsSetting: [incoming.toJson()],
          'syncRemoteLocation': {
            'accountId': local.id,
            'directory': '/Local sync/',
          },
          'backupRemoteLocation': {
            'accountId': incoming.id,
            'directory': '/漫画 100%/CBZ/',
          },
          'homeRemoteLocation': {'accountId': local.id, 'directory': '/Home/'},
          'homeRemoteSources': [
            {
              'id': 'home-library',
              'sourceKey': 'cloud_home_retained',
              'accountId': incoming.id,
              'directories': ['/Home/'],
              'name': 'Cloud Home',
              'autoRefresh': false,
            },
          ],
          remoteLibrariesSetting: [
            {
              'id': 'local-library',
              'sourceKey': 'local-source',
              'accountId': local.id,
              'directories': ['/Local/'],
              'name': 'Local library',
            },
            {
              'id': 'remote-library',
              'sourceKey': 'remote-source',
              'accountId': incoming.id,
              'directories': ['/Remote/'],
              'name': 'Remote library',
            },
          ],
        });
        await storage.mergeImportedSettings([
          incoming.toJson(),
        ], localBeforeImport: captured);
        final expectedLibraries = [
          for (final library
              in appdata.settings[remoteLibrariesSetting] as List)
            Map<String, dynamic>.from(library as Map),
        ];
        expect(storage.accounts.single.id, canonicalId);
        expect(storage.accounts.single.authorization, local.authorization);
        expect(appdata.settings['syncRemoteLocation'], {
          'accountId': canonicalId,
          'directory': '/Local sync/',
        });
        expect(appdata.settings['backupRemoteLocation'], {
          'accountId': canonicalId,
          'directory': '/漫画 100%/CBZ/',
        });
        expect(appdata.settings['homeRemoteLocation'], {
          'accountId': canonicalId,
          'directory': '/Home/',
        });
        expect(
          appdata.settings['homeRemoteSources'].single['accountId'],
          canonicalId,
        );
        expect(
          appdata.settings['homeRemoteSources'].single['sourceKey'],
          'cloud_home_retained',
        );
        expect(storage.libraries.map((library) => library.id), [
          'local-library',
          'remote-library',
        ]);
        expect(storage.libraries.map((library) => library.sourceKey), [
          'local-source',
          'remote-source',
        ]);
        expect(
          storage.libraries.every(
            (library) => library.accountId == canonicalId,
          ),
          isTrue,
        );
        expect(storage.libraries.map((library) => library.directories.single), [
          '/Local/',
          '/Remote/',
        ]);
        await storage.mergeImportedSettings([incoming.toJson()]);
        await appdata.loadDataForTesting(dataDir.path);
        expect(storage.accounts.single.id, canonicalId);
        expect(storage.accounts.single.authorization, local.authorization);
        expect(appdata.settings[remoteLibrariesSetting], expectedLibraries);
      },
    );
  }

  test('恢复后的账号在首次使用时应用最新授权并清理旧挂载', () async {
    const local = StorageAccount(
      id: 'z-local',
      backend: StorageBackend.openlist,
      driver: '123 Open',
      name: '123 Drive',
      authorization: {'refresh_token': 'local', 'token_updated_at': 1},
    );
    final incoming = local.copyWith(
      id: 'a-remote',
      authorization: {'refresh_token': 'remote', 'token_updated_at': 2},
    );
    final rotated = {'refresh_token': 'rotated', 'token_updated_at': 3};
    final rpc = _MergeRpc()..values[local.id] = rotated;
    storage.configureOpenList(rpc, dataDir: dataDir.path);
    appdata.settings[remoteStorageAccountsSetting] = [incoming.toJson()];
    await storage.mergeImportedSettings(
      [incoming.toJson()],
      localBeforeImport: [local],
    );
    expect(storage.accounts.single.id, incoming.id);
    expect(storage.accounts.single.authorization, incoming.authorization);
    expect(rpc.values, {local.id: rotated});

    await appdata.loadDataForTesting(dataDir.path);
    expect(await storage.storeFor(incoming.id).list('/'), isEmpty);
    expect(rpc.values, {incoming.id: rotated});
    expect(storage.accounts.single.authorization, rotated);
  });

  test(
    'replacing QuarkOpen keeps account references and requires the same provider',
    () async {
      const previous = StorageAccount(
        id: 'quark',
        backend: StorageBackend.openlist,
        driver: 'QuarkOpen',
        name: 'Quark',
        authorization: {'refresh_token': 'old'},
      );
      await storage.save(previous);
      appdata.settings['syncRemoteLocation'] = {
        'accountId': previous.id,
        'directory': '/Comics/',
      };
      final replacement = StorageAccount(
        id: previous.id,
        backend: previous.backend,
        driver: 'Quark',
        name: previous.name,
        authorization: const {'cookie': '__pus=session; __puus=secret'},
      );
      await storage.save(replacement);
      expect(storage.accounts.single.toJson(), replacement.toJson());
      expect(appdata.settings['syncRemoteLocation']['accountId'], previous.id);
      await expectLater(storage.save(previous), throwsArgumentError);
      expect(storage.accounts.single.driver, 'Quark');
    },
  );

  test(
    'legacy WebDAV locations reuse accounts and preserve remote paths',
    () async {
      const account = StorageAccount(
        id: 'shared-webdav',
        backend: StorageBackend.webdav,
        driver: 'webdav',
        name: 'Shared WebDAV',
        authorization: {
          'url': 'https://example.com/dav',
          'user': 'user',
          'password': 'password',
        },
      );
      await storage.save(account);
      for (final key in ['webdav', 'backupWebdav']) {
        appdata.settings[key] = [
          'https://example.com/dav/',
          ' user ',
          'password',
        ];
      }
      appdata.settings['backupWebdavPath'] = '/漫画 100%/CBZ/';
      await storage.migrateLegacyWebDavLocations();
      expect(storage.accounts.single.toJson(), account.toJson());
      expect(appdata.settings['syncRemoteLocation'], {
        'accountId': account.id,
        'directory': '/VeneraPlus/',
      });
      expect(appdata.settings['backupRemoteLocation'], {
        'accountId': account.id,
        'directory': '/漫画 100%/CBZ/',
      });
      await storage.migrateLegacyWebDavLocations();
      await appdata.loadDataForTesting(dataDir.path);
      expect(storage.accounts.single.toJson(), account.toJson());
      expect(
        appdata.settings['backupRemoteLocation']['directory'],
        '/漫画 100%/CBZ/',
      );
      await storage.remove(account.id);
      await storage.migrateLegacyWebDavLocations();
      expect(storage.accounts, isEmpty);
      expect(appdata.settings['webdav'], isEmpty);
      expect(appdata.settings['backupWebdav'], isEmpty);
    },
  );

  test(
    'legacy migration keeps distinct credentials and explicit destinations',
    () async {
      appdata.settings['webdav'] = ['https://example.com/dav', 'user', 'one'];
      appdata.settings['backupWebdav'] = [
        'https://example.com/dav',
        'user',
        'two',
      ];
      await storage.migrateLegacyWebDavLocations();
      expect(storage.accounts, hasLength(2));
      final syncAccountId = appdata.settings['syncRemoteLocation']['accountId'];
      expect(storage.account(syncAccountId)?.name, 'WebDAV同步');
      final destination = Map<String, dynamic>.from(
        appdata.settings['syncRemoteLocation'],
      );
      appdata.settings['webdav'] = ['https://other.example.com', 'new', 'new'];
      await storage.migrateLegacyWebDavLocations();
      expect(storage.accounts, hasLength(2));
      expect(appdata.settings['syncRemoteLocation'], destination);
    },
  );

  for (final sharedCredentials in [false, true]) {
    test(
      'legacy library and sync get distinct names, shared=$sharedCredentials',
      () async {
        appdata.settings['webdavComicLibrary'] = [
          'https://example.com/dav',
          'user',
          'library-password',
        ];
        appdata.settings['webdavComicLibraryPath'] = '/漫画/';
        appdata.settings['webdav'] = [
          'https://example.com/dav',
          'user',
          sharedCredentials ? 'library-password' : 'sync-password',
        ];

        await RemoteComicLibraryRegistry.migrateLegacyRemoteLibrary();
        await storage.migrateLegacyWebDavLocations();

        final library = storage.libraries.single;
        final sync = RemoteLocation.fromJson(
          appdata.settings['syncRemoteLocation'],
        );
        expect(storage.accounts, hasLength(2));
        expect(storage.account(library.accountId)?.name, 'WebDAV漫画库');
        expect(storage.account(sync.accountId)?.name, 'WebDAV同步');
        expect(sync.accountId, isNot(library.accountId));
        expect(library.directories, ['/漫画/']);
        expect(sync.directory, '/VeneraPlus/');
        final before = storage.accounts.map((a) => a.toJson()).toList();
        await RemoteComicLibraryRegistry.migrateLegacyRemoteLibrary();
        await storage.migrateLegacyWebDavLocations();
        await appdata.loadDataForTesting(dataDir.path);
        expect(storage.accounts.map((a) => a.toJson()).toList(), before);
      },
    );
  }

  test(
    'repairs a missing sync account from retained legacy credentials',
    () async {
      appdata.settings['legacyWebDavAccountNamesMigrated'] = true;
      appdata.settings['webdav'] = ['https://example.com/dav', 'user', 'pass'];
      final location = {
        'accountId': 'lost-sync',
        'directory': '/Existing sync/',
      };
      appdata.settings['syncRemoteLocation'] = location;

      await storage.migrateLegacyWebDavLocations();

      expect(appdata.settings['syncRemoteLocation'], location);
      expect(storage.account('lost-sync')?.authorization, {
        'url': 'https://example.com/dav',
        'user': 'user',
        'password': 'pass',
      });
      expect(storage.account('lost-sync')?.name, 'WebDAV同步');
    },
  );

  test(
    'repairs previously migrated shared account without changing library ids',
    () async {
      const account = StorageAccount(
        id: 'legacy-library-account',
        backend: StorageBackend.webdav,
        driver: 'webdav',
        name: 'WebDAV',
        authorization: {
          'url': 'https://example.com/dav',
          'user': 'user',
          'password': 'pass',
        },
        status: StorageAuthorizationStatus.invalid,
        statusMessage: 'Existing authorization error',
      );
      await storage.save(account);
      final library = await storage.saveLibrary(
        RemoteLibrary(
          id: 'library',
          sourceKey: 'webdav_library',
          accountId: account.id,
          directories: ['/Comics/'],
          name: 'Library',
        ),
      );
      appdata.settings['syncRemoteLocation'] = {
        'accountId': account.id,
        'directory': '/Existing sync/',
      };

      await storage.migrateLegacyWebDavLocations();

      final sync = RemoteLocation.fromJson(
        appdata.settings['syncRemoteLocation'],
      );
      final syncAccount = storage.account(sync.accountId)!;
      expect(storage.libraries.single.toJson(), library.toJson());
      expect(storage.account(account.id)?.name, 'WebDAV漫画库');
      expect(syncAccount.name, 'WebDAV同步');
      expect(syncAccount.authorization, account.authorization);
      expect(syncAccount.status, account.status);
      expect(syncAccount.statusMessage, account.statusMessage);
      expect(sync.directory, '/Existing sync/');
      expect(sync.accountId, isNot(account.id));
      await storage.migrateLegacyWebDavLocations();
      expect(storage.accounts, hasLength(2));
      expect(
        appdata.settings['syncRemoteLocation']['accountId'],
        sync.accountId,
      );
    },
  );

  test(
    'repairs separate default names once and preserves user account names',
    () async {
      for (final (id, name) in [('sync', 'WebDAV'), ('custom', 'My WebDAV')]) {
        await storage.save(
          StorageAccount(
            id: id,
            backend: StorageBackend.webdav,
            driver: 'webdav',
            name: name,
            authorization: const {},
          ),
        );
      }
      appdata.settings['syncRemoteLocation'] = {
        'accountId': 'sync',
        'directory': '/sync/',
      };
      await storage.migrateLegacyWebDavLocations();
      expect(storage.account('sync')?.name, 'WebDAV同步');
      expect(storage.account('custom')?.name, 'My WebDAV');

      await storage.save(storage.account('sync')!.copyWith(name: 'WebDAV'));
      await storage.migrateLegacyWebDavLocations();
      expect(storage.account('sync')?.name, 'WebDAV');
    },
  );
}

const _account = StorageAccount(
  id: 'account',
  backend: StorageBackend.openlist,
  driver: 'GoogleDrive',
  name: 'Drive',
  authorization: {'refresh_token': 'refresh'},
);

class _RateLimitedRpc implements OpenListRpcClient {
  var operations = 0;
  @override
  Future<Map<String, dynamic>> invoke(
    String method,
    Map<String, dynamic> request,
  ) async {
    if (method == 'list' || method == 'link' || method == 'readText') {
      operations++;
      return const {
        'error': {
          'code': 'operation_failed',
          'message': 'HTTP 429 Too Many Requests',
        },
      };
    }
    return const {'data': {}};
  }
}

class _CachedDirectoryRpc implements OpenListRpcClient {
  final files = ['已有.cbz'];
  final _cache = <String, List<Map<String, dynamic>>>{};

  @override
  Future<Map<String, dynamic>> invoke(
    String method,
    Map<String, dynamic> request,
  ) async {
    if (method != 'list') return const {'data': {}};
    final directory = request['path'] as String;
    if (request['refresh'] == true || !_cache.containsKey(directory)) {
      _cache[directory] = [
        for (final name in files)
          {'name': name, 'path': '$directory$name', 'isDirectory': false},
      ];
    }
    return {
      'data': {'entries': _cache[directory]},
    };
  }
}

class _Open115DefaultsRpc implements OpenListRpcClient {
  _Open115DefaultsRpc(
    Map<String, Map<String, dynamic>> initial, {
    this.pauseAccountsOnCall,
    this.pauseSaveAccountOnCall,
  }) : additions = {
         for (final entry in initial.entries)
           entry.key: Map<String, dynamic>.from(entry.value),
       };

  final int? pauseAccountsOnCall;
  final int? pauseSaveAccountOnCall;
  final Map<String, Map<String, dynamic>> additions;
  final calls = <String>[];
  final saved = <Map<String, dynamic>>[];
  final listNativeSnapshots = <Map<String, dynamic>>[];
  final pausedAccountsStarted = Completer<void>();
  final releasePausedAccounts = Completer<void>();
  final pausedSaveStarted = Completer<void>();
  final releasePausedSave = Completer<void>();
  var _accountsCallCount = 0;
  var _saveAccountCallCount = 0;

  @override
  Future<Map<String, dynamic>> invoke(
    String method,
    Map<String, dynamic> request,
  ) async {
    calls.add(method);
    if (method == 'accounts') {
      if (++_accountsCallCount == pauseAccountsOnCall) {
        pausedAccountsStarted.complete();
        await releasePausedAccounts.future;
      }
      return {
        'data': {
          'accounts': [
            for (final entry in additions.entries)
              {
                'id': entry.key,
                'addition': Map<String, dynamic>.from(entry.value),
              },
          ],
        },
      };
    }
    if (method == 'saveAccount') {
      final value = Map<String, dynamic>.from(request);
      saved.add(value);
      if (++_saveAccountCallCount == pauseSaveAccountOnCall) {
        pausedSaveStarted.complete();
        await releasePausedSave.future;
      }
      additions[request['id'] as String] = Map<String, dynamic>.from(
        request['addition'] as Map,
      );
    }
    if (method == 'list') {
      final id = request['accountId'] as String;
      listNativeSnapshots.add(Map<String, dynamic>.from(additions[id] ?? {}));
      return const {
        'data': {'entries': []},
      };
    }
    return const {
      'data': {'ready': true},
    };
  }
}

class _MergeRpc implements OpenListRpcClient {
  final values = <String, Map<String, dynamic>>{};

  @override
  Future<Map<String, dynamic>> invoke(
    String method,
    Map<String, dynamic> request,
  ) async {
    if (method == 'accounts') {
      return {
        'data': {
          'accounts': [
            for (final entry in values.entries)
              {'id': entry.key, 'addition': entry.value},
          ],
        },
      };
    }
    if (method == 'saveAccount') {
      values[request['id'] as String] = Map<String, dynamic>.from(
        request['addition'] as Map,
      );
    } else if (method == 'deleteAccount') {
      values.remove(request['id']);
    }
    return const {'data': {}};
  }
}
