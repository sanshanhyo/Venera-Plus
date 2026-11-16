import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera_plus/features/remote_library/remote_library_repository.dart';
import 'package:venera_plus/foundation/app.dart';

void main() {
  late Directory temporary;
  final cache = RemoteLibraryRepository.instance;

  setUp(() async {
    await cache.resetForTesting();
    temporary = Directory.systemTemp.createTempSync('pdf-recognition-cache-');
    App.dataPath = temporary.path;
  });

  tearDown(() async {
    await cache.resetForTesting();
    temporary.deleteSync(recursive: true);
  });

  test(
    'old initialized indexes request recognition without losing sync state',
    () async {
      final old = sqlite3.open('${temporary.path}/webdav_library.db');
      old.execute('''
      CREATE TABLE webdav_library_state (
        config_key TEXT PRIMARY KEY,
        last_successful_sync INTEGER NOT NULL DEFAULT 0,
        index_initialized INTEGER NOT NULL DEFAULT 0
      );
      INSERT INTO webdav_library_state VALUES ('library', 12345, 1);
    ''');
      old.close();

      expect(await cache.hasDirectoryIndex('library'), isFalse);
      expect(await cache.lastSuccessfulSync('library'), 12345);
      await cache.setLastSuccessfulSync('library', 67890);
      expect(await cache.hasDirectoryIndex('library'), isTrue);
      expect(await cache.lastSuccessfulSync('library'), 67890);
      await cache.resetForTesting();
      expect(await cache.hasDirectoryIndex('library'), isTrue);
    },
  );

  test('both old format ten layouts require a fresh reader snapshot', () async {
    expect(remoteLibrarySnapshotFormatVersion, greaterThan(10));
    for (final layout in const [
      {
        'pdfChapters': {'pdf-file:old': '/library/Series/part.pdf'},
      },
      {
        'work': {'directory': '/library/Series/', 'volumes': []},
      },
    ]) {
      final id = '/library/Series/${layout.keys.single}';
      await cache.upsertSnapshot(
        'library',
        RemoteLibraryCachedComic(
          id: id,
          sortIndex: 0,
          title: 'Preserved title',
          author: '',
          tags: const [],
          cover: '',
          snapshot: {'formatVersion': 10, ...layout},
          remoteETag: null,
          remoteModifiedAt: null,
        ),
      );
      final saved = (await cache.find('library', id))!;
      expect(saved.isReady, isFalse);
      expect(saved.id, id);
      expect(saved.title, 'Preserved title');
    }
    expect(await cache.count('library'), 2);
  });

  test(
    'old file snapshots remain addressable but are rebuilt with new layout',
    () async {
      const id = '/library/Series/chapter2.pdf';
      await cache.upsertSnapshot(
        'library',
        const RemoteLibraryCachedComic(
          id: id,
          sortIndex: 0,
          title: 'chapter2',
          author: '',
          tags: [],
          cover: '',
          snapshot: {'formatVersion': 10, 'title': 'chapter2'},
          remoteETag: 'old',
          remoteModifiedAt: 12345,
        ),
      );
      expect((await cache.find('library', id))!.isReady, isFalse);
      expect((await cache.find('library', id))!.id, id);
      expect(await cache.count('library'), 1);
      await cache.replaceRootDirectoryIndex(
        'library',
        const RemoteLibraryRootIndex(
          rootPath: '/library/',
          directories: [
            RemoteLibraryRemoteDirectory(id: '/library/Series/', sortIndex: 0),
          ],
        ),
      );
      expect(await cache.find('library', id), isNotNull);
      expect(
        (await cache.page('library', page: 1, pageSize: 20)).single.id,
        '/library/Series/',
      );
    },
  );
}
