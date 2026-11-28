import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:venera_plus/features/comic_source/comic_source.dart';
import 'package:venera_plus/features/metadata/metadata_models.dart';
import 'package:venera_plus/features/metadata/metadata_providers.dart';
import 'package:venera_plus/features/metadata/metadata_service.dart';
import 'package:venera_plus/features/metadata/metadata_store.dart';
import 'package:venera_plus/foundation/res.dart';

const _id = '0123456789abcdef01234567';
const _shareUrl = 'pika://comic/$_id/';
const _coverUrl = 'https://cdn.example/static/covers/field-notes.jpg';

ComicDetails _details({
  String id = _id,
  String title = '  Field Notes  ',
  String cover = _coverUrl,
}) => ComicDetails.fromJson({
  'comicId': id,
  'sourceKey': 'picacg',
  'title': title,
  'cover': cover,
  'description': 'An original sketchbook.',
  'maxPage': 12,
  'tags': {
    'Author': ['Sample Artist', 'Sample Artist'],
    'Chinese Team': ['Sample Team'],
    'Categories': ['Art'],
    'Tags': ['Landscape', ' Landscape '],
  },
});

class _Source extends Fake implements ComicSource {
  _Source({this.loadComicInfo, this.logged = true, this.key = 'picacg'});

  @override
  final LoadComicFunc? loadComicInfo;

  @override
  final String key;

  bool logged;

  @override
  bool get isLogged => logged;
}

class _CoverAdapter implements HttpClientAdapter {
  _CoverAdapter(this.respond);

  final ResponseBody Function(RequestOptions) respond;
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  MetadataProviders withSource(ComicSource? source) => MetadataProviders(
    picComicSourceResolver: (key) {
      expect(key, 'picacg');
      return source;
    },
    requestInterval: Duration.zero,
  );

  group('PicComic references', () {
    final api = MetadataProviders(requestInterval: Duration.zero);

    test('normalizes IDs and pikapika share formats to one identity', () {
      for (final input in [
        _id.toUpperCase(),
        _shareUrl,
        'pika://comic/${_id.toUpperCase()}',
        'http://pika/comic/$_id/',
        'https://pika/comic/$_id',
      ]) {
        final reference = api.parseReference(input);
        expect(reference.provider, MetadataProviderId.piccomic);
        expect(reference.id, _id);
        expect(reference.sourceUrl, _shareUrl);
        expect(reference.token, isNull);
        expect(
          MetadataReference.fromJson(reference.toJson()).provider,
          MetadataProviderId.piccomic,
        );
      }
      for (final legacy in [
        MetadataProviderId.ehentai,
        MetadataProviderId.jmcomic,
      ]) {
        expect(
          MetadataReference.fromJson({
            'provider': legacy.name,
            'id': '123',
            'sourceUrl': 'https://example.org/legacy',
          }).provider,
          legacy,
        );
      }
    });

    test('rejects unrelated, credentialed and modified share links', () {
      for (final input in [
        '0123456789abcdef0123456',
        '0123456789abcdef012345678',
        'pika://user:secret@comic/$_id/',
        'pika://comic:443/$_id/',
        'pika://other/$_id/',
        'pika://comic/$_id/extra',
        'pika://comic/$_id/?secret=value',
        'pika://comic/$_id/#fragment',
        'https://pika.evil.example/comic/$_id/',
        'https://pika@evil.example/comic/$_id/',
        'https://pika:443/comic/$_id/',
        'https://pika/comic/$_id/?page=1',
        'https://pika/comic/$_id/#fragment',
        'https://pika/comic/$_id/extra',
        'file:///comic/$_id/',
        'https://e-hentai.org/g/123/abcdef1234/',
        'JM123',
      ]) {
        expect(
          () =>
              api.parseReference(input, provider: MetadataProviderId.piccomic),
          throwsFormatException,
          reason: input,
        );
      }
      expect(
        () =>
            api.parseReference(_shareUrl, provider: MetadataProviderId.jmcomic),
        throwsFormatException,
      );
      expect(
        () =>
            api.parseReference(_shareUrl, provider: MetadataProviderId.ehentai),
        throwsFormatException,
      );
    });
  });

  group('installed Picacg source metadata', () {
    test(
      'requires the precise installed source, details callback and account',
      () async {
        var calls = 0;
        Future<Res<ComicDetails>> load(String id) async {
          calls++;
          return Res(_details());
        }

        for (final source in [
          null,
          _Source(),
          _Source(key: 'another-source', loadComicInfo: load),
        ]) {
          final api = withSource(source);
          expect(api.picComicSourceAvailable, isFalse);
          await expectLater(
            api.fetch(api.parseReference(_shareUrl)),
            throwsA(
              isA<MetadataProviderException>().having(
                (error) => error.message,
                'message',
                'Install the Picacg comic source before using PicComic metadata.',
              ),
            ),
          );
        }
        final api = withSource(_Source(logged: false, loadComicInfo: load));
        expect(api.picComicSourceAvailable, isTrue);
        await expectLater(
          api.fetch(api.parseReference(_shareUrl)),
          throwsA(
            isA<MetadataProviderException>().having(
              (error) => error.message,
              'message',
              'Sign in to the Picacg comic source before using PicComic metadata.',
            ),
          ),
        );
        expect(calls, 0);
      },
    );

    test(
      'loads raw details by exact ID and maps metadata without reading pages',
      () async {
        final calls = <String>[];
        final api = withSource(
          _Source(
            loadComicInfo: (id) async {
              calls.add(id);
              return Res(_details());
            },
          ),
        );
        final result = await api.fetch(api.parseReference(_shareUrl));
        expect(calls, [_id]);
        expect(result.reference.sourceUrl, _shareUrl);
        expect(result.title, 'Field Notes');
        expect(result.authors, ['Sample Artist']);
        expect(result.tags, {
          'author': ['Sample Artist'],
          'group': ['Sample Team'],
          'category': ['Art'],
          'tags': ['Landscape'],
        });
        expect(result.description, 'An original sketchbook.');
        expect(result.pageCount, 12);
        expect(result.coverUrl, _coverUrl);
      },
    );

    test(
      'does not expose source errors and rejects mismatched or empty details',
      () async {
        for (final load in <LoadComicFunc>[
          (_) async => const Res.error('Authorization: secret-token'),
          (_) async => throw StateError('password=secret-password'),
          (_) async => throw const MetadataProviderException('secret-token'),
          (_) async => Res(_details(id: 'aaaaaaaaaaaaaaaaaaaaaaaa')),
          (_) async => Res(_details(title: '   ')),
        ]) {
          final api = withSource(_Source(loadComicInfo: load));
          await expectLater(
            api.fetch(api.parseReference(_shareUrl)),
            throwsA(
              isA<MetadataProviderException>().having(
                (error) => error.message,
                'message is safe',
                allOf(isNot(contains('secret')), isNot(contains('password='))),
              ),
            ),
          );
        }
      },
    );

    test('maps source timeouts to the existing safe timeout message', () async {
      final api = withSource(
        _Source(
          loadComicInfo: (_) async {
            throw TimeoutException('secret request URL');
          },
        ),
      );
      await expectLater(
        api.fetch(api.parseReference(_shareUrl)),
        throwsA(
          isA<MetadataProviderException>().having(
            (error) => error.message,
            'message',
            'The metadata request timed out.',
          ),
        ),
      );
    });

    test(
      'drops unsafe thumbnails while retaining valid text metadata',
      () async {
        for (final cover in [
          'http://cdn.example/static/cover.jpg',
          'https://user:secret@cdn.example/static/cover.jpg',
          'https://127.0.0.1/static/cover.jpg',
          'https://localhost./static/cover.jpg',
          'https://library.internal/static/cover.jpg',
          'https://cdn.example/static/',
          'https://cdn.example/static/../cover.jpg',
          'https://cdn.example/static/%2fprivate.jpg',
          'https://cdn.example/static/%255cprivate.jpg',
          'https://cdn.example/static/%FF.jpg',
          'https://cdn.example/static/cover.jpg?token=secret',
          'https://cdn.example/static/cover.jpg#fragment',
        ]) {
          final api = withSource(
            _Source(
              loadComicInfo: (_) async {
                return Res(_details(cover: cover));
              },
            ),
          );
          final result = await api.fetch(api.parseReference(_shareUrl));
          expect(result.title, 'Field Notes');
          expect(result.coverUrl, isNull, reason: cover);
        }
      },
    );
  });

  group('PicComic service binding and covers', () {
    late Directory directory;
    late MetadataStore store;
    late MetadataProviders api;
    late MetadataService service;
    late _CoverAdapter adapter;
    late Uint8List png;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('venera-piccomic-');
      store = MetadataStore(
        databasePath: '${directory.path}/metadata.db',
        coverDirectory: '${directory.path}/covers',
      );
      api = withSource(_Source(loadComicInfo: (_) async => Res(_details())));
      png = Uint8List.fromList(
        image.encodePng(image.Image(width: 2, height: 3)),
      );
      adapter = _CoverAdapter(
        (_) => ResponseBody.fromBytes(
          png,
          200,
          headers: {
            Headers.contentTypeHeader: ['image/png'],
          },
        ),
      );
      service = MetadataService.withDependencies(
        gateway: api,
        store: store,
        coverDio: Dio()..httpClientAdapter = adapter,
      );
    });

    tearDown(() {
      store.dispose();
      directory.deleteSync(recursive: true);
    });

    test(
      'connection tests use the supplied reference without saving anything',
      () async {
        expect(service.picComicSourceAvailable, isTrue);
        await service.testConnection(
          MetadataProviderId.piccomic,
          picComicReference: _shareUrl,
        );
        expect(File(store.databasePath).existsSync(), isFalse);
        expect(adapter.requests, isEmpty);
        await expectLater(
          service.testConnection(MetadataProviderId.piccomic),
          throwsFormatException,
        );
        expect(File(store.databasePath).existsSync(), isFalse);
      },
    );

    test(
      'persists a PicComic binding and cover while preserving original reading identity',
      () async {
        final original = ComicDetails.fromJson({
          'sourceKey': 'local',
          'comicId': 'sample-pdf',
          'title': 'Original PDF',
          'cover': 'original.png',
          'maxPage': 3,
          'tags': {
            'original': ['kept'],
          },
          'chapters': {'one': 'One'},
          'externalIds': {'bangumi': '123'},
        });
        final result = await service.fetch(
          _shareUrl,
          provider: MetadataProviderId.piccomic,
        );
        final saved = await service.save(
          sourceKey: original.sourceKey,
          comicId: original.id,
          result: result,
          cacheCover: true,
        );
        expect(saved.coverError, isNull);
        expect(saved.binding.coverPath, isNotNull);
        final request = adapter.requests.single;
        expect(request.uri.toString(), _coverUrl);
        expect(request.headers['User-Agent'], 'okhttp/3.8.1');
        expect(
          request.headers.keys.map((key) => key.toLowerCase()),
          isNot(anyOf(contains('cookie'), contains('authorization'))),
        );
        final applied = service.applyDetails(original);
        expect(applied.title, 'Field Notes');
        expect(applied.maxPage, 3);
        expect(applied.chapters, same(original.chapters));
        expect(applied.externalIds, {'bangumi': '123', 'piccomic': _id});
        store.dispose();
        store = MetadataStore(
          databasePath: '${directory.path}/metadata.db',
          coverDirectory: '${directory.path}/covers',
        );
        service = MetadataService.withDependencies(gateway: api, store: store);
        final binding = service.find('local', 'sample-pdf')!;
        expect(binding.result.reference.provider, MetadataProviderId.piccomic);
        expect(await service.loadBindingCover(binding), png);
        expect(service.applyDetails(original).title, 'Field Notes');
        await service.remove('local', 'sample-pdf');
        expect(service.applyDetails(applied).title, 'Original PDF');
        expect(store.coverFile(binding.coverPath!).existsSync(), isFalse);
      },
    );

    test(
      'PicComic cover redirects stay on the original public static origin',
      () async {
        final result = await service.fetch(_shareUrl);
        for (final location in [
          'https://other.example/static/cover.png',
          'https://cdn.example/account/cover.png',
          'http://cdn.example/static/cover.png',
        ]) {
          adapter = _CoverAdapter(
            (_) => ResponseBody.fromString(
              '',
              302,
              headers: {
                'location': [location],
              },
            ),
          );
          service = MetadataService.withDependencies(
            gateway: api,
            store: store,
            coverDio: Dio()..httpClientAdapter = adapter,
          );
          await expectLater(
            service.loadCover(result),
            throwsA(isA<MetadataCoverException>()),
          );
          expect(adapter.requests, hasLength(1));
        }
        adapter = _CoverAdapter((options) {
          if (options.uri.path.endsWith('field-notes.jpg')) {
            return ResponseBody.fromString(
              '',
              302,
              headers: {
                'location': ['/static/covers/redirected.png'],
              },
            );
          }
          return ResponseBody.fromBytes(
            png,
            200,
            headers: {
              Headers.contentTypeHeader: ['image/png'],
            },
          );
        });
        service = MetadataService.withDependencies(
          gateway: api,
          store: store,
          coverDio: Dio()..httpClientAdapter = adapter,
        );
        expect(await service.loadCover(result), png);
        expect(adapter.requests, hasLength(2));
      },
    );

    test(
      'PicComic cover validation keeps existing image and size limits',
      () async {
        final result = await service.fetch(_shareUrl);
        for (final response in [
          ResponseBody.fromString(
            '<html>challenge</html>',
            200,
            headers: {
              Headers.contentTypeHeader: ['text/html'],
            },
          ),
          ResponseBody.fromString(
            'not a PNG',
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
          service = MetadataService.withDependencies(
            gateway: api,
            store: store,
            coverDio: Dio()..httpClientAdapter = _CoverAdapter((_) => response),
          );
          await expectLater(
            service.loadCover(result),
            throwsA(isA<MetadataCoverException>()),
          );
        }
      },
    );
  });
}
