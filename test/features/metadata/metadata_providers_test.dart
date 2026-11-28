import 'dart:async';
import '../../support/metadata_module_fixtures.dart';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_plus/features/metadata/metadata_models.dart';
import 'package:venera_plus/features/metadata/metadata_module.dart';
import 'package:venera_plus/features/metadata/metadata_providers.dart';

const _ehUrl = 'https://e-hentai.org/g/123/abcdef1234/';
const _jmUrl = 'https://18comic.vip/album/456/';

Map<String, dynamic> _ehEntry({String? cover}) => {
  'gid': 123,
  'token': 'abcdef1234',
  'title': 'Field Notes &amp; Rain',
  'title_jpn': '雨の日の記録',
  'uploader': 'Not the author',
  'thumb': cover ?? 'https://ehgt.org/t/cover.jpg',
  'filecount': '24',
  'tags': [
    'artist:Sample Artist',
    'artist:Sample Artist',
    'group:Sample Circle',
    'language:japanese',
    'other:landscape',
  ],
};

String _jmHtml({String id = '456', String title = 'Travel &amp; Sketches'}) =>
    '''
<!doctype html><html><body>
<h1 id="book-name">$title</h1>
<span class="number">識別碼：JM$id</span>
<span itemprop="author" data-type="author">
  <a>Sample Artist</a><a>Sample Artist</a><a>Second Artist</a>
</span>
<span itemprop="genre" data-type="tags"><a>Landscape</a><a>Watercolour</a></span>
<span itemprop="author" data-type="works"><a>Travel Journal</a></span>
<span itemprop="author" data-type="actor"><a>Traveller</a></span>
<span class="pagecount">頁數:36</span>
<h2>敘述：Notes from a <b>quiet</b> journey.</h2>
</body></html>
''';

void main() {
  group('service connection checks', () {
    test(
      'EH validates the gdata protocol at the configured endpoint',
      () async {
        final adapter = _QueueAdapter([
          _Reply.json({'error': 'gdata request needs a gidlist'}),
          _Reply.json({
            'gmetadata': [_ehEntry()],
          }),
        ]);
        final api = MetadataProviders(
          moduleLoader: FixtureMetadataModuleLoader(),
          dio: Dio()..httpClientAdapter = adapter,
          ehApiUri: Uri.parse('https://metadata.example/api/v1'),
        );
        await api.testConnection(MetadataProviderId.ehentai);
        expect(
          adapter.requests.single.uri.toString(),
          'https://metadata.example/api/v1',
        );
        expect(adapter.requests.single.method, 'POST');
        expect(jsonDecode(adapter.requests.single.data as String), {
          'method': 'gdata',
          'gidlist': [],
          'namespace': 1,
        });
        final result = await api.fetch(api.parseReference(_ehUrl));
        expect(result.title, 'Field Notes & Rain');
        expect(
          adapter.requests.last.uri.toString(),
          'https://metadata.example/api/v1',
        );
      },
    );

    test('EH rejects arbitrary JSON, API errors and HTML challenges', () async {
      for (final reply in [
        _Reply.json({'ok': true}),
        _Reply.json({'error': 'service unavailable'}),
        _Reply.html('<html><body>Verify access</body></html>'),
      ]) {
        await expectLater(
          _with(
            _QueueAdapter([reply]),
          ).testConnection(MetadataProviderId.ehentai),
          throwsA(isA<MetadataProviderException>()),
        );
      }
    });

    test('JMComic tests only the configured homepage', () async {
      final adapter = _QueueAdapter([
        _Reply.html(
          '<!doctype html><html><body><h1>JMComic</h1></body></html>',
        ),
      ]);
      final api = MetadataProviders(
        moduleLoader: FixtureMetadataModuleLoader(),
        dio: Dio()..httpClientAdapter = adapter,
        jmBaseUri: Uri.parse('https://jm.example'),
      );
      await api.testConnection(MetadataProviderId.jmcomic);
      expect(adapter.requests.single.uri.toString(), 'https://jm.example/');
      expect(adapter.requests.single.method, 'GET');
    });

    test(
      'connection checks preserve HTTP status failures and reject challenges',
      () async {
        for (final status in [301, 403, 429, 500]) {
          await expectLater(
            _with(
              _QueueAdapter([_Reply(status, 'error', {})]),
            ).testConnection(MetadataProviderId.jmcomic),
            throwsA(
              isA<MetadataProviderException>().having(
                (error) => error.statusCode,
                'status',
                status,
              ),
            ),
          );
        }
        await expectLater(
          _with(
            _QueueAdapter([
              _Reply.html(
                '<html><body><form id="challenge-form">Verify</form></body></html>',
              ),
            ]),
          ).testConnection(MetadataProviderId.jmcomic),
          throwsA(isA<MetadataProviderException>()),
        );
      },
    );

    test('EH endpoint validation keeps paths and rejects unsafe addresses', () {
      expect(
        MetadataProviders.normalizeEhApiUrl(''),
        MetadataProviders.defaultEhApiUri,
      );
      expect(
        MetadataProviders.normalizeEhApiUrl(
          ' https://api.example/v1/api.php ',
        ).path,
        '/v1/api.php',
      );
      for (final url in [
        'http://api.example/api.php',
        'https://localhost/api.php',
        'https://127.0.0.1/api.php',
        'https://[::1]/api.php',
        'https://user:password@api.example/api.php',
        'https://api.example:8443/api.php',
        'https://api.example/api.php#fragment',
        'https://api.example/api.php?secret=1',
      ]) {
        expect(
          () => MetadataProviders.normalizeEhApiUrl(url),
          throwsFormatException,
          reason: url,
        );
      }
    });
  }, skip: metadataTestRuntimeSkip);

  group('explicit metadata references', () {
    final api = MetadataProviders(dio: Dio(), requestInterval: Duration.zero);

    test('normalizes gallery links and requires ID plus gallery token', () {
      final reference = api.parseReference(
        ' https://e-hentai.org/g/123/ABCDEF1234/?p=1#top ',
      );
      expect(reference.provider, MetadataProviderId.ehentai);
      expect(reference.id, '123');
      expect(reference.token, 'abcdef1234');
      expect(reference.sourceUrl, _ehUrl);
      expect(
        () => api.parseReference('123', provider: MetadataProviderId.ehentai),
        throwsFormatException,
      );
    });

    test('accepts an ExHentai link without promising authenticated access', () {
      expect(
        api.parseReference('https://exhentai.org/g/123/abcdef1234/').sourceUrl,
        'https://exhentai.org/g/123/abcdef1234/',
      );
    });

    test('recognizes JM IDs and configured album links', () {
      for (final input in ['456', 'JM456', 'jm456', _jmUrl]) {
        final reference = api.parseReference(input);
        expect(reference.provider, MetadataProviderId.jmcomic);
        expect(reference.id, '456');
        expect(reference.sourceUrl, _jmUrl);
      }
      expect(
        () => api.parseReference(_ehUrl, provider: MetadataProviderId.jmcomic),
        throwsFormatException,
      );
    });

    test('rejects unrelated URLs, credentials, invalid paths and schemes', () {
      for (final input in [
        'http://e-hentai.org/g/123/abcdef1234/',
        'https://e-hentai.org.evil.example/g/123/abcdef1234/',
        'https://e-hentai.org@evil.example/g/123/abcdef1234/',
        'https://name:password@e-hentai.org/g/123/abcdef1234/',
        'https://e-hentai.org:8443/g/123/abcdef1234/',
        'https://e-hentai.org/g/0/abcdef1234/',
        'https://e-hentai.org/g/123/short/',
        'https://e-hentai.org/g/123/abcdef1234/extra',
        'https://e-hentai.org/s/abcdef1234/123-1',
        'https://18comic.vip.evil.example/album/456/',
        'https://18comic.vip/photo/456/',
        'https://18comic.vip/album/0/',
        'file:///album/456/',
        'javascript:alert(1)',
        'JM0',
        '99999999999999999999999999',
      ]) {
        expect(
          () => api.parseReference(input),
          throwsFormatException,
          reason: input,
        );
      }
    });

    test('custom JM origins never silently replace a different input host', () {
      final custom = MetadataProviders(
        moduleLoader: FixtureMetadataModuleLoader(),
        dio: Dio(),
        jmBaseUri: Uri.parse('https://jm.example.test/'),
        jmCoverBaseUri: Uri.parse('https://images.example.test'),
      );
      expect(
        custom.parseReference('JM456').sourceUrl,
        'https://jm.example.test/album/456/',
      );
      expect(() => custom.parseReference(_jmUrl), throwsFormatException);
      for (final origin in [
        'http://jm.example.test',
        'https://localhost',
        'https://127.0.0.1',
        'https://[::1]',
        'https://192.168.1.1',
        'https://jm.example.test/api',
        'https://jm.example.test?key=value',
        'https://user:pass@jm.example.test',
        'https://jm.example.test:8443',
      ]) {
        expect(
          () => MetadataProviders.normalizeJmOrigin(origin),
          throwsFormatException,
          reason: origin,
        );
      }
    });

    test(
      'cover allowlists reject foreign, credentialed and non-HTTPS URLs',
      () {
        expect(
          api.isAllowedCoverUri(
            MetadataProviderId.ehentai,
            Uri.parse('https://ehgt.org/t/cover.jpg'),
          ),
          isTrue,
        );
        expect(
          api.isAllowedCoverUri(
            MetadataProviderId.ehentai,
            Uri.parse('https://s.exhentai.org/t/cover.jpg'),
          ),
          isTrue,
        );
        for (final url in [
          'http://ehgt.org/t/cover.jpg',
          'https://ehgt.org.evil.example/cover.jpg',
          'https://user:pass@ehgt.org/cover.jpg',
          'https://ehgt.org:8443/cover.jpg',
          'https://127.0.0.1/cover.jpg',
          'file:///tmp/cover.jpg',
        ]) {
          expect(
            api.isAllowedCoverUri(MetadataProviderId.ehentai, Uri.parse(url)),
            isFalse,
            reason: url,
          );
        }
        expect(
          api.isAllowedCoverUri(
            MetadataProviderId.jmcomic,
            Uri.parse('https://cdn-msp.jmapiproxy1.cc/media/albums/456.jpg'),
          ),
          isTrue,
        );
        expect(
          api.isAllowedCoverUri(
            MetadataProviderId.jmcomic,
            Uri.parse('https://18comic.vip/media/albums/456.jpg'),
          ),
          isFalse,
        );
      },
    );
  });

  group('E-Hentai metadata', () {
    test(
      'uses fixed API, validates identity and maps namespaced metadata',
      () async {
        final adapter = _QueueAdapter([
          _Reply.json({
            'gmetadata': [_ehEntry()],
          }),
        ]);
        final api = _with(adapter);
        final result = await api.fetch(api.parseReference(_ehUrl));

        expect(result.title, 'Field Notes & Rain');
        expect(result.authors, ['Sample Artist']);
        expect(result.tags['group'], ['Sample Circle']);
        expect(result.tags['language'], ['japanese']);
        expect(result.description, isEmpty);
        expect(result.coverUrl, 'https://ehgt.org/t/cover.jpg');
        expect(result.pageCount, 24);
        final request = adapter.requests.single;
        expect(request.uri.toString(), 'https://api.e-hentai.org/api.php');
        expect(request.method, 'POST');
        expect(jsonDecode(request.data as String), {
          'method': 'gdata',
          'gidlist': [
            [123, 'abcdef1234'],
          ],
          'namespace': 1,
        });
        expect(request.followRedirects, isFalse);
        expect(request.maxRedirects, 0);
        expect(
          request.headers.keys.map((key) => key.toLowerCase()),
          isNot(contains('cookie')),
        );
        expect(
          request.headers.keys.map((key) => key.toLowerCase()),
          isNot(contains('authorization')),
        );
      },
    );

    test(
      'missing optional fields preserve an empty result rather than inventing data',
      () async {
        final entry = _ehEntry()
          ..remove('tags')
          ..remove('thumb')
          ..remove('filecount')
          ..['gid'] = '123'
          ..['uploader'] = null;
        final api = _with(
          _QueueAdapter([
            _Reply.json({
              'gmetadata': [entry],
            }),
          ]),
        );
        final result = await api.fetch(api.parseReference(_ehUrl));
        expect(result.authors, isEmpty);
        expect(result.tags, isEmpty);
        expect(result.coverUrl, isNull);
        expect(result.pageCount, isNull);
        expect(result.description, isEmpty);
      },
    );

    test(
      'keeps 18 digit gallery identifiers exact across the JS boundary',
      () async {
        const id = '999999999999999999';
        final adapter = _QueueAdapter([
          _Reply.json({
            'gmetadata': [
              {..._ehEntry(), 'gid': int.parse(id)},
            ],
          }),
        ]);
        final api = _with(adapter);
        final result = await api.fetch(
          api.parseReference('https://e-hentai.org/g/$id/abcdef1234/'),
        );
        expect(result.reference.id, id);
        final request =
            jsonDecode(adapter.requests.single.data as String) as Map;
        expect((request['gidlist'] as List).single[0], int.parse(id));
      },
    );

    test('foreign cover URLs are not handed to the downloader', () async {
      final api = _with(
        _QueueAdapter([
          _Reply.json({
            'gmetadata': [_ehEntry(cover: 'http://localhost/private')],
          }),
        ]),
      );
      expect((await api.fetch(api.parseReference(_ehUrl))).coverUrl, isNull);
    });

    test(
      'rejects wrong identities, API errors and malformed API responses',
      () async {
        for (final payload in [
          {
            'gmetadata': [_ehEntry()..['gid'] = 999],
          },
          {
            'gmetadata': [_ehEntry()..['token'] = 'ffffffff00'],
          },
          {
            'gmetadata': [
              {'gid': 123, 'error': 'Key missing'},
            ],
          },
          {'gmetadata': []},
          {
            'gmetadata': [_ehEntry(), _ehEntry()],
          },
          {
            'gmetadata': [_ehEntry()..remove('title')],
          },
          {'error': 'Unavailable'},
          <Object>[],
        ]) {
          final api = _with(_QueueAdapter([_Reply.json(payload)]));
          await expectLater(
            api.fetch(api.parseReference(_ehUrl)),
            throwsA(isA<MetadataProviderException>()),
          );
        }
      },
    );

    test(
      'does not trust hand-built references or request their URLs',
      () async {
        final adapter = _QueueAdapter([]);
        final api = _with(adapter);
        await expectLater(
          api.fetch(
            const MetadataReference(
              provider: MetadataProviderId.ehentai,
              id: '999',
              token: 'abcdef1234',
              sourceUrl: _ehUrl,
            ),
          ),
          throwsFormatException,
        );
        expect(adapter.requests, isEmpty);
      },
    );
  }, skip: metadataTestRuntimeSkip);

  group('JMComic metadata', () {
    test(
      'parses independent detail information and builds only a cover URL',
      () async {
        final adapter = _QueueAdapter([_Reply.html(_jmHtml())]);
        final api = _with(adapter);
        final result = await api.fetch(api.parseReference('JM456'));

        expect(result.title, 'Travel & Sketches');
        expect(result.authors, ['Sample Artist', 'Second Artist']);
        expect(result.tags, {
          'tags': ['Landscape', 'Watercolour'],
          'series': ['Travel Journal'],
          'character': ['Traveller'],
        });
        expect(result.pageCount, 36);
        expect(result.description, 'Notes from a quiet journey.');
        expect(
          result.coverUrl,
          'https://cdn-msp.jmapiproxy1.cc/media/albums/456.jpg',
        );
        expect(adapter.requests, hasLength(1));
        expect(adapter.requests.single.uri.toString(), _jmUrl);
        expect(adapter.requests.single.method, 'GET');
      },
    );

    test(
      'decodes the upstream static Base64 HTML wrapper without running JavaScript',
      () async {
        final payload = base64Encode(utf8.encode(_jmHtml(title: '山と旅')));
        final api = _with(
          _QueueAdapter([
            _Reply.html(
              '<script>const html = base64DecodeUtf8("$payload"); arbitraryCode();</script>',
            ),
          ]),
        );
        expect((await api.fetch(api.parseReference('456'))).title, '山と旅');
      },
    );

    test('rejects challenges, unrelated pages and a different comic', () async {
      for (final body in [
        '<html>Please enable JavaScript and complete the challenge</html>',
        '<h1 id="book-name">An unrelated page</h1>',
        _jmHtml(id: '999'),
        _jmHtml(title: ''),
      ]) {
        final api = _with(_QueueAdapter([_Reply.html(body)]));
        await expectLater(
          api.fetch(api.parseReference('456')),
          throwsA(isA<MetadataProviderException>()),
        );
      }
    });
  }, skip: metadataTestRuntimeSkip);

  group('module request permissions', () {
    test(
      'rejects changed request destinations and bodies before networking',
      () async {
        for (final request in [
          {
            'method': 'POST',
            'url': 'https://foreign.example/api.php',
            'body': '{}',
          },
          {'method': 'GET', 'url': 'https://api.e-hentai.org/api.php'},
          {
            'method': 'POST',
            'url': 'https://api.e-hentai.org/api.php',
            'body':
                '{"method":"gdata","gidlist":[[999,"abcdef1234"]],"namespace":1}',
          },
          {
            'method': 'POST',
            'url': 'https://api.e-hentai.org/api.php',
            'body':
                '{"method":"gdata","gidlist":[[123,"abcdef1234"]],"namespace":1}',
            'referer': 'https://foreign.example',
          },
        ]) {
          final adapter = _QueueAdapter([]);
          final api = MetadataProviders(
            dio: Dio()..httpClientAdapter = adapter,
            moduleLoader: _ScriptModuleLoader(request: request),
            requestInterval: Duration.zero,
          );
          await expectLater(
            api.fetch(api.parseReference(_ehUrl)),
            throwsA(isA<MetadataProviderException>()),
          );
          expect(adapter.requests, isEmpty);
        }
      },
    );

    test(
      'does not surface arbitrary module errors or pass another source config',
      () async {
        final loader = _ScriptModuleLoader(
          request: {
            'method': 'POST',
            'url': 'https://api.e-hentai.org/api.php',
            'body':
                '{"method":"gdata","gidlist":[[123,"abcdef1234"]],"namespace":1}',
          },
          parse: {'error': 'PRIVATE site response'},
          rejectJmConfiguration: true,
        );
        final adapter = _QueueAdapter([
          _Reply.json({'unused': true}),
        ]);
        final api = MetadataProviders(
          dio: Dio()..httpClientAdapter = adapter,
          moduleLoader: loader,
          requestInterval: Duration.zero,
        );
        await expectLater(
          api.fetch(api.parseReference(_ehUrl)),
          throwsA(
            isA<MetadataProviderException>().having(
              (error) => error.message,
              'safe error',
              'Invalid metadata module package.',
            ),
          ),
        );
        expect(adapter.requests, hasLength(1));
      },
    );
  }, skip: metadataTestRuntimeSkip);

  group('metadata transport', () {
    test('does not follow redirects or expose raw server errors', () async {
      for (final status in [302, 403, 404, 429, 500]) {
        final adapter = _QueueAdapter([
          _Reply(status, 'private server diagnostic', {
            'location': ['https://other.example/private'],
          }),
        ]);
        final api = _with(adapter);
        await expectLater(
          api.fetch(api.parseReference(_ehUrl)),
          throwsA(
            isA<MetadataProviderException>()
                .having((error) => error.statusCode, 'statusCode', status)
                .having(
                  (error) => error.message,
                  'message',
                  isNot(contains('private server diagnostic')),
                ),
          ),
        );
        expect(adapter.requests, hasLength(1));
        expect(adapter.requests.single.followRedirects, isFalse);
      }
    });

    test('limits response size before parsing', () async {
      final api = _with(
        _QueueAdapter([
          _Reply(200, '{}', {
            'content-length': ['5242880'],
          }),
        ]),
      );
      await expectLater(
        api.fetch(api.parseReference(_ehUrl)),
        throwsA(
          isA<MetadataProviderException>().having(
            (error) => error.message,
            'message',
            contains('too large'),
          ),
        ),
      );
    });

    test(
      'serializes requests and releases the queue after a failure',
      () async {
        final gate = Completer<void>();
        final adapter = _QueueAdapter([
          _Reply(403, 'denied', {}),
          _Reply.json({
            'gmetadata': [_ehEntry()],
          }),
        ], firstRequestGate: gate.future);
        final api = _with(adapter);
        final first = api.fetch(api.parseReference(_ehUrl));
        final firstAssertion = expectLater(
          first,
          throwsA(isA<MetadataProviderException>()),
        );
        final second = api.fetch(api.parseReference(_ehUrl));
        try {
          await adapter.firstRequestStarted.future.timeout(
            const Duration(seconds: 5),
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(adapter.requests, hasLength(1));
        } finally {
          // Always release the barrier, including when the assertion fails, so
          // both request futures can settle instead of timing out the suite.
          gate.complete();
        }
        await firstAssertion;
        expect((await second).title, 'Field Notes & Rain');
        expect(adapter.requests, hasLength(2));
      },
    );

    test('factory creates a cookie-free client with redirects disabled', () {
      final dio = createMetadataDio();
      expect(
        dio.options.headers.keys.map((key) => key.toLowerCase()),
        isNot(contains('cookie')),
      );
      expect(dio.options.followRedirects, isFalse);
      expect(dio.options.maxRedirects, 0);
      dio.close();
    });
  }, skip: metadataTestRuntimeSkip);
}

MetadataProviders _with(_QueueAdapter adapter) {
  final dio = Dio()..httpClientAdapter = adapter;
  return MetadataProviders(
    dio: dio,
    moduleLoader: FixtureMetadataModuleLoader(),
    requestInterval: Duration.zero,
  );
}

class _Reply {
  _Reply(this.status, this.body, this.headers);

  _Reply.json(Object value)
    : this(200, jsonEncode(value), {
        'content-type': ['application/json'],
      });

  _Reply.html(String value)
    : this(200, value, {
        'content-type': ['text/html; charset=utf-8'],
      });

  final int status;
  final String body;
  final Map<String, List<String>> headers;
}

class _QueueAdapter implements HttpClientAdapter {
  _QueueAdapter(Iterable<_Reply> replies, {this.firstRequestGate})
    : replies = Queue.of(replies);

  final Queue<_Reply> replies;
  final Future<void>? firstRequestGate;
  final requests = <RequestOptions>[];
  final firstRequestStarted = Completer<void>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (requests.length == 1) {
      firstRequestStarted.complete();
      await firstRequestGate;
    }
    final reply = replies.removeFirst();
    return ResponseBody.fromString(
      reply.body,
      reply.status,
      headers: reply.headers,
    );
  }

  @override
  void close({bool force = false}) {}
}

class _ScriptModuleLoader implements MetadataModuleLoader {
  _ScriptModuleLoader({
    required this.request,
    this.parse = const {},
    this.rejectJmConfiguration = false,
  });

  final Map<String, Object?> request;
  final Map<String, Object?> parse;
  final bool rejectJmConfiguration;

  @override
  Future<List<MetadataModuleCatalogItem>> catalog() async => const [
    MetadataModuleCatalogItem(id: 'ehentai', version: 1),
    MetadataModuleCatalogItem(id: 'jmcomic', version: 1),
  ];

  @override
  Future<List<MetadataModule>> installed() async => [
    await load('ehentai'),
    await load('jmcomic'),
  ];

  @override
  Future<MetadataModule> install(String id) => load(id);

  @override
  Future<MetadataModule> load(String id) async => MetadataModule(
    id: id,
    version: 1,
    source:
        """
      globalThis.MetadataModule = {
        buildRequest(input) {
          if ($rejectJmConfiguration && ('jmBaseUrl' in input.config || 'jmCoverBaseUrl' in input.config)) {
            return {error: 'PRIVATE configuration passed'};
          }
          return ${jsonEncode(request)};
        },
        parseResponse() { return ${jsonEncode(parse)}; }
      };
    """,
  );

  @override
  Future<MetadataModule> update(String id) => load(id);

  @override
  Future<void> uninstall(String id) async {}
}
