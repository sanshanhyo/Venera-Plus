import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_plus/features/comic_source/comic_source.dart';
import 'package:venera_plus/features/local_comics/local_comics.dart';
import 'package:venera_plus/features/metadata/metadata.dart';
import 'package:venera_plus/foundation/app.dart';
import 'package:venera_plus/foundation/appdata.dart';
import 'package:venera_plus/foundation/cache_manager.dart';
import 'package:venera_plus/foundation/comic_type.dart';
import 'package:venera_plus/foundation/res.dart';
import 'package:venera_plus/network/app_dio.dart' show CancelToken;
import 'package:venera_plus/network/images.dart';
import 'package:venera_plus/routing/comic_entry_actions.dart';

const _comic = Comic(
  'Book',
  '',
  'book',
  null,
  null,
  '',
  'entry-cache-test',
  null,
  null,
);
const _chapters = ComicChapters({'first': 'First', 'second': 'Second'});

class _Source extends Fake implements ComicSource {
  @override
  String get key => _comic.sourceKey;
  var infoCalls = 0;
  final pageCalls = <String?>[];
  bool readable = true;
  bool singleFile = false;
  @override
  LoadComicFunc get loadComicInfo => (id) async {
    infoCalls++;
    return Res(
      ComicDetails.fromJson({
        'comicId': id,
        'sourceKey': key,
        'title': _comic.title,
        'cover': 'cover',
        'tags': <String, dynamic>{},
        'chapters': singleFile ? null : _chapters.toJson(),
      }),
    );
  };
  @override
  LoadComicPagesFunc? get loadComicPages => readable
      ? (_, chapter) async {
          pageCalls.add(chapter);
          return Res(['image:$chapter']);
        }
      : null;
}

class _Downloads extends Fake implements LocalManager {
  final tasks = <DownloadTask>[];
  LocalComic? local;
  @override
  bool isDownloading(String id, ComicType type) =>
      tasks.any((task) => task.id == id && task.comicType == type);
  @override
  LocalComic? find(String id, ComicType type) => local;
  @override
  void addTask(DownloadTask task) => tasks.add(task);
}

LocalComic _local({
  List<String> downloaded = const ['first', 'second'],
  String cover = '',
}) => LocalComic(
  id: _comic.id,
  title: _comic.title,
  subtitle: '',
  tags: const [],
  directory: 'book',
  chapters: _chapters,
  cover: cover,
  comicType: ComicType.fromKey(_comic.sourceKey),
  downloadedChapters: downloaded,
  createdAt: DateTime(2026),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Source source;
  late _Downloads downloads;
  late ComicSourceManager manager;
  setUp(() {
    manager = ComicSourceManager();
    source = _Source();
    downloads = _Downloads();
    configureComicSourceRegistry(
      all: () => [source],
      find: (key) => key == source.key ? source : null,
      fromIntKey: (key) => key == source.key.hashCode ? source : null,
      isEmpty: () => false,
    );
  });
  tearDown(
    () => configureComicSourceRegistry(
      all: manager.all,
      find: manager.find,
      fromIntKey: manager.fromIntKey,
      isEmpty: () => manager.isEmpty,
    ),
  );

  test(
    'cache queues every current chapter through the existing downloader',
    () async {
      final first = cacheComicEntry(_comic, manager: downloads);
      expect(cacheComicEntry(_comic, manager: downloads), same(first));
      expect(await first, ComicOfflineCacheResult.queued);
      final task = downloads.tasks.single as ImagesDownloadTask;
      expect(task.source, same(source));
      expect(task.comicId, _comic.id);
      expect(task.chapters, ['first', 'second']);
      expect(task.comic!.chapters!.ids, ['first', 'second']);
      expect(source.infoCalls, 1);
      expect(source.pageCalls, isEmpty);
      expect(
        await cacheComicEntry(_comic, manager: downloads),
        ComicOfflineCacheResult.alreadyQueued,
      );
      expect(downloads.tasks, hasLength(1));
    },
  );

  test(
    'fully downloaded comics stay offline; partial chapter sets can complete',
    () async {
      downloads.local = _local();
      expect(
        await cacheComicEntry(_comic, manager: downloads),
        ComicOfflineCacheResult.alreadyCached,
      );
      expect(downloads.tasks, isEmpty);
      expect(source.infoCalls, 0);
      downloads.local = _local(downloaded: const ['first']);
      expect(
        await cacheComicEntry(_comic, manager: downloads),
        ComicOfflineCacheResult.queued,
      );
      expect((downloads.tasks.single as ImagesDownloadTask).chapters, [
        'second',
      ]);
    },
  );

  test('single-file comics retain the whole-document download mode', () async {
    source.singleFile = true;
    expect(
      await cacheComicEntry(_comic, manager: downloads),
      ComicOfflineCacheResult.queued,
    );
    final task = downloads.tasks.single as ImagesDownloadTask;
    expect(task.chapters, isNull);
    expect(task.comic!.chapters, isNull);
  });

  test('unsupported sources never enqueue a broken task', () async {
    source.readable = false;
    expect(
      await cacheComicEntry(_comic, manager: downloads),
      ComicOfflineCacheResult.unsupported,
    );
    expect(downloads.tasks, isEmpty);
    expect(source.infoCalls, 0);
  });

  test('imported local comics already have their content available', () async {
    const comic = Comic(
      'Local',
      '',
      'local',
      null,
      null,
      '',
      'local',
      null,
      null,
    );
    expect(
      await cacheComicEntry(comic, manager: downloads),
      ComicOfflineCacheResult.alreadyCached,
    );
    expect(downloads.tasks, isEmpty);
    expect(source.infoCalls, 0);
  });

  for (final (partial, singleFile) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    test(
      'real offline worker downloads the full book and preserves complete chapters (partial=$partial, single=$singleFile)',
      () async {
        source.singleFile = singleFile;
        final root = Directory.systemTemp.createTempSync(
          'entry-offline-worker-',
        );
        App.dataPath = App.cachePath = root.path;
        File('${root.path}/local_path').writeAsStringSync(root.path);
        LocalManager.resetForTesting();
        LocalManager.debugSkipComicSourceInit = true;
        final library = LocalManager();
        await library.init();
        final oldThreads = appdata.settings['downloadThreads'];
        appdata.settings['downloadThreads'] = 1;
        final images = <String>[];
        final png = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg==',
        );
        ImageDownloader.configureSourceImageLoading(
          thumbnailLoadingConfig: (_, _) => {
            'loadBytes': (CancelToken _) async => png,
          },
        );
        ImageDownloader.debugLoadComicImageUnwrapped =
            (image, _, _, _, {target}) async* {
              images.add(image);
              yield ImageDownloadProgress(
                currentBytes: png.length,
                totalBytes: png.length,
                imageBytes: png,
              );
            };
        addTearDown(() async {
          for (final task in library.downloadingTasks) {
            task.pause();
            await task.pendingCleanup;
          }
          await library.pendingDownloadTaskWrites;
          LocalManager.resetForTesting();
          await CacheManager.resetForTesting();
          MetadataStore.resetForTesting();
          ImageDownloader.configureSourceImageLoading();
          ImageDownloader.debugLoadComicImageUnwrapped = null;
          appdata.settings['downloadThreads'] = oldThreads;
          await root.delete(recursive: true);
        });
        File? retained;
        if (partial) {
          final existing = _local(
            downloaded: const ['first'],
            cover: 'cover.png',
          );
          await library.add(existing);
          final output = Directory('${root.path}/book')..createSync();
          File('${output.path}/cover.png').writeAsBytesSync(png);
          final chapter = Directory(
            '${output.path}/${LocalManager.getChapterDirectoryName('first')}',
          )..createSync();
          retained = File('${chapter.path}/0.png')..writeAsBytesSync([7, 8, 9]);
        }
        ImagesDownloadTask? task;
        void remember() {
          task ??= library.downloadingTasks
              .whereType<ImagesDownloadTask>()
              .firstOrNull;
        }

        library.addListener(remember);
        expect(await cacheComicEntry(_comic), ComicOfflineCacheResult.queued);
        library.removeListener(remember);
        await task!.debugResumeFuture!.timeout(const Duration(seconds: 10));
        expect(task!.isError, isFalse, reason: task!.message);
        expect(source.infoCalls, 1);
        expect(
          source.pageCalls,
          singleFile
              ? [null]
              : partial
              ? ['second']
              : ['first', 'second'],
        );
        expect(
          images,
          singleFile
              ? ['image:null']
              : partial
              ? ['image:second']
              : ['image:first', 'image:second'],
        );
        final cached = library.find(
          _comic.id,
          ComicType.fromKey(_comic.sourceKey),
        )!;
        expect(
          cached.downloadedChapters.toSet(),
          singleFile ? <String>{} : {'first', 'second'},
        );
        expect(cached.isIncomplete, isFalse);
        for (final chapter in singleFile ? [0] : ['first', 'second']) {
          final pages = await library.getImages(
            _comic.id,
            cached.comicType,
            chapter,
          );
          expect(pages, hasLength(1));
          expect(File.fromUri(Uri.parse(pages.single)).existsSync(), isTrue);
        }
        if (retained != null) expect(retained.readAsBytesSync(), [7, 8, 9]);
      },
    );
  }
}
