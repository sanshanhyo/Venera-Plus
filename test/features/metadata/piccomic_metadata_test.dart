import 'dart:async';
import 'dart:convert';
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

const _id = '0123456789abcdef01234567';
const _shareUrl = 'pika://comic/$_id/';
const _coverUrl = 'https://cdn.example/static/covers/field-notes.jpg';
// These credentials are synthetic test inputs, with no live-service access.
const _credentials = PicComicCredentials(
  apiKey: 'TEST-API-KEY',
  signingKey: 'test-signing-key',
  userToken: 'test-user-token',
);
const _applicationCredentials = PicComicCredentials(
  apiKey: 'TEST-API-KEY',
  signingKey: 'test-signing-key',
  userToken: '',
);
const _account = 'sample-account@example.test';
const _password = ' sample-password ';
const _loginToken = 'new-user-token';

Map<String, Object?> _comic({
  String id = _id,
  String title = '  Field Notes  ',
  String fileServer = 'https://cdn.example',
  String coverPath = 'covers/field-notes.jpg',
}) => {
  '_id': id,
  'title': title,
  'author': '  Sample Artist  ',
  'tags': ['Landscape', ' Landscape ', 'Art'],
  'thumb': {'fileServer': fileServer, 'path': coverPath},
  'description': 'Not part of the requested metadata.',
  'pagesCount': 999,
  'epsCount': 22,
  'categories': ['Not imported'],
  'chineseTeam': 'Not imported',
};

ResponseBody _reply({
  Map<String, Object?>? comic,
  int status = 200,
  int code = 200,
}) => ResponseBody.fromString(
  jsonEncode({
    'code': code,
    'message': 'test-signing-key test-user-token TEST-API-KEY',
    'data': {'comic': comic ?? _comic()},
  }),
  status,
  headers: {
    Headers.contentTypeHeader: ['application/json'],
    if (status == 302) 'location': ['https://other.example/comics/$_id'],
  },
);

ResponseBody _loginReply({
  int status = 200,
  int code = 200,
  Object? token = _loginToken,
}) => ResponseBody.fromString(
  jsonEncode({
    'code': code,
    'message': '$_account $_password ${_credentials.signingKey}',
    'data': {'token': token},
  }),
  status,
  headers: {
    Headers.contentTypeHeader: ['application/json'],
    if (status == 302) 'location': ['https://other.example/auth/sign-in'],
  },
);

class _Adapter implements HttpClientAdapter {
  _Adapter(this.respond);

  FutureOr<ResponseBody> Function(RequestOptions) respond;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return await respond(options);
  }

  @override
  void close({bool force = false}) {}
}

MetadataProviders _api(
  _Adapter adapter, {
  PicComicCredentials credentials = _credentials,
  bool deterministic = true,
}) => MetadataProviders(
  dio: Dio()..httpClientAdapter = adapter,
  picComicCredentials: credentials,
  picComicClock: deterministic
      ? () => DateTime.fromMillisecondsSinceEpoch(1700000000000, isUtc: true)
      : null,
  picComicNonce: deterministic
      ? () => '00112233445566778899aabbccddeeff'
      : null,
  requestInterval: Duration.zero,
);

Map<String, dynamic> _headers(RequestOptions request) => {
  for (final header in request.headers.entries)
    header.key.toLowerCase(): header.value,
};

Matcher get _safeProviderError => isA<MetadataProviderException>().having(
  (error) => error.toString(),
  'contains no credentials',
  allOf(
    isNot(contains(_credentials.apiKey)),
    isNot(contains(_credentials.signingKey)),
    isNot(contains(_credentials.userToken)),
  ),
);

Matcher get _safeLoginError => allOf(
  _safeProviderError,
  isA<MetadataProviderException>().having(
    (error) => error.toString(),
    'contains no account or password',
    allOf(isNot(contains(_account)), isNot(contains(_password.trim()))),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  group('independent PicComic API', () {
    test(
      'requires complete safe credentials before making any request',
      () async {
        final adapter = _Adapter((_) => _reply());
        for (final credentials in [
          const PicComicCredentials.empty(),
          const PicComicCredentials(
            apiKey: 'test',
            signingKey: '',
            userToken: '',
          ),
          const PicComicCredentials(
            apiKey: 'test\r\nInjected: value',
            signingKey: 'test',
            userToken: 'test',
          ),
          const PicComicCredentials(
            apiKey: 'test',
            signingKey: 'test\u0000key',
            userToken: 'test',
          ),
          const PicComicCredentials(
            apiKey: 'test',
            signingKey: 'test',
            userToken: 'token with whitespace',
          ),
        ]) {
          final api = _api(adapter, credentials: credentials);
          await expectLater(
            api.fetch(api.parseReference(_shareUrl)),
            throwsFormatException,
          );
        }
        expect(adapter.requests, isEmpty);
        expect(_credentials.toString(), 'PicComicCredentials(redacted)');
      },
    );

    test(
      'signs login without an old user token and preserves password bytes',
      () async {
        final adapter = _Adapter((_) => _loginReply());
        final api = _api(adapter);
        final token = await api.loginPicComic(
          account: '  $_account  ',
          password: _password,
        );
        expect(token, _loginToken);
        final request = adapter.requests.single;
        expect(
          request.uri.toString(),
          'https://picaapi.picacomic.com/auth/sign-in',
        );
        expect(request.method, 'POST');
        expect(request.data, {'email': _account, 'password': _password});
        expect(request.followRedirects, isFalse);
        expect(request.maxRedirects, 0);
        final headers = _headers(request);
        expect(headers['api-key'], _credentials.apiKey);
        expect(headers['time'], '1700000000');
        expect(headers['nonce'], '00112233445566778899aabbccddeeff');
        // Independently calculated for POST auth/sign-in with synthetic keys.
        expect(
          headers['signature'],
          '0fc1e6f1b4014b29a1215bc2019b005a2c637128b6ae5c6511a47fc40d9675c4',
        );
        expect(headers.containsKey('authorization'), isFalse);
        expect(headers.containsKey('cookie'), isFalse);
      },
    );

    test('requires only application credentials for login', () async {
      final adapter = _Adapter((_) => _loginReply());
      final api = _api(adapter, credentials: _applicationCredentials);
      expect(
        await api.loginPicComic(account: _account, password: _password),
        _loginToken,
      );
      await expectLater(
        api.fetch(api.parseReference(_shareUrl)),
        throwsFormatException,
      );
      for (final (account, password) in [('', _password), (_account, '')]) {
        await expectLater(
          api.loginPicComic(account: account, password: password),
          throwsFormatException,
        );
      }
      for (final credentials in [
        const PicComicCredentials.empty(),
        const PicComicCredentials(
          apiKey: 'test\r\nInjected: value',
          signingKey: 'test',
          userToken: '',
        ),
      ]) {
        await expectLater(
          _api(
            adapter,
            credentials: credentials,
          ).loginPicComic(account: _account, password: _password),
          throwsFormatException,
        );
      }
      expect(adapter.requests, hasLength(1));
    });

    test(
      'rejects login failures and redirects without leaking credentials',
      () async {
        for (final response in [
          _loginReply(status: 400),
          _loginReply(status: 401),
          _loginReply(status: 403),
          _loginReply(status: 302),
          _loginReply(status: 429),
          _loginReply(code: 400),
          _loginReply(code: 401),
          _loginReply(code: 500),
          _loginReply(token: null),
          _loginReply(token: ''),
          _loginReply(token: 'invalid\r\ntoken'),
          _loginReply(token: 'invalid token'),
          _loginReply(token: 123),
          ResponseBody.fromString('{"code":200,"data":null}', 200),
          ResponseBody.fromString('$_account $_password', 200),
        ]) {
          final adapter = _Adapter((_) => response);
          await expectLater(
            _api(adapter).loginPicComic(account: _account, password: _password),
            throwsA(_safeLoginError),
          );
          expect(adapter.requests, hasLength(1));
          expect(adapter.requests.single.uri.host, 'picaapi.picacomic.com');
        }
        for (final type in [
          DioExceptionType.connectionTimeout,
          DioExceptionType.unknown,
        ]) {
          final adapter = _Adapter((request) {
            throw DioException(
              requestOptions: request,
              type: type,
              error: MetadataProviderException(
                '$_account $_password ${_credentials.signingKey}',
              ),
            );
          });
          await expectLater(
            _api(adapter).loginPicComic(account: _account, password: _password),
            throwsA(_safeLoginError),
          );
        }
      },
    );

    test(
      'signs exactly one comic request and maps only the four requested fields',
      () async {
        final adapter = _Adapter((_) => _reply());
        final api = _api(adapter);
        final result = await api.fetch(api.parseReference(_shareUrl));
        final request = adapter.requests.single;
        expect(
          request.uri.toString(),
          'https://picaapi.picacomic.com/comics/$_id',
        );
        expect(request.method, 'GET');
        expect(request.data, isNull);
        expect(request.followRedirects, isFalse);
        expect(request.maxRedirects, 0);
        final headers = _headers(request);
        expect(headers['accept'], 'application/vnd.picacomic.com.v1+json');
        expect(headers['api-key'], _credentials.apiKey);
        expect(headers['authorization'], _credentials.userToken);
        expect(headers['time'], '1700000000');
        expect(headers['nonce'], '00112233445566778899aabbccddeeff');
        // Independently computed HMAC-SHA256 vector with synthetic credentials.
        expect(
          headers['signature'],
          '02fff2a79de82893c81a4bfe7c8e1e97b9edc10b855089dc2ed22d9b0aeb3747',
        );
        expect(headers['app-uuid'], matches(RegExp(r'^[a-f0-9-]{36}$')));
        expect(headers.containsKey('cookie'), isFalse);
        expect(result.reference.sourceUrl, _shareUrl);
        expect(result.title, 'Field Notes');
        expect(result.authors, ['Sample Artist']);
        expect(result.tags, {
          'tags': ['Landscape', 'Art'],
        });
        expect(result.description, isEmpty);
        expect(result.pageCount, isNull);
        expect(result.coverUrl, _coverUrl);
        final persisted = jsonEncode(result.toJson());
        for (final secret in [
          _credentials.apiKey,
          _credentials.signingKey,
          _credentials.userToken,
        ]) {
          expect(persisted, isNot(contains(secret)));
        }
      },
    );

    test('generates a fresh nonce for each independent request', () async {
      final adapter = _Adapter((_) => _reply());
      final api = _api(adapter, deterministic: false);
      await api.fetch(api.parseReference(_shareUrl));
      await api.fetch(api.parseReference(_shareUrl));
      final first = _headers(adapter.requests.first);
      final second = _headers(adapter.requests.last);
      expect(first['nonce'], matches(RegExp(r'^[a-f0-9]{32}$')));
      expect(second['nonce'], isNot(first['nonce']));
      expect(second['signature'], isNot(first['signature']));
      expect(second['app-uuid'], first['app-uuid']);
    });

    test('rejects HTTP failures and never follows an API redirect', () async {
      for (final status in [302, 400, 401, 403, 404, 429, 500]) {
        final adapter = _Adapter((_) => _reply(status: status));
        final api = _api(adapter);
        await expectLater(
          api.fetch(api.parseReference(_shareUrl)),
          throwsA(_safeProviderError),
        );
        expect(adapter.requests, hasLength(1));
        expect(adapter.requests.single.uri.host, 'picaapi.picacomic.com');
      }
    });

    test(
      'checks JSON success and identity without exposing server error messages',
      () async {
        final badComic = _comic()
          ..['tags'] = [
            {'secret': 'test-user-token'},
          ];
        for (final response in [
          _reply(code: 401),
          _reply(code: 403),
          _reply(code: 500),
          _reply(comic: _comic(id: 'aaaaaaaaaaaaaaaaaaaaaaaa')),
          _reply(comic: _comic(title: '  ')),
          _reply(comic: badComic),
          ResponseBody.fromString('{"code":200,"data":null}', 200),
          ResponseBody.fromString('<html>test-user-token</html>', 200),
        ]) {
          final api = _api(_Adapter((_) => response));
          await expectLater(
            api.fetch(api.parseReference(_shareUrl)),
            throwsA(_safeProviderError),
          );
        }
      },
    );

    test(
      'redacts transport failures including nested provider exceptions',
      () async {
        for (final type in [
          DioExceptionType.connectionTimeout,
          DioExceptionType.unknown,
        ]) {
          final adapter = _Adapter((request) {
            throw DioException(
              requestOptions: request,
              type: type,
              error: MetadataProviderException(
                '${_credentials.apiKey} ${_credentials.signingKey} ${_credentials.userToken}',
              ),
            );
          });
          final api = _api(adapter);
          await expectLater(
            api.fetch(api.parseReference(_shareUrl)),
            throwsA(_safeProviderError),
          );
        }
      },
    );

    test(
      'discards unsafe cover fields while retaining text metadata',
      () async {
        for (final (server, path) in [
          ('http://cdn.example', 'cover.jpg'),
          ('https://user:secret@cdn.example', 'cover.jpg'),
          ('https://127.0.0.1', 'cover.jpg'),
          ('https://localhost.', 'cover.jpg'),
          ('https://library.internal', 'cover.jpg'),
          ('https://cdn.example?secret=value', 'cover.jpg'),
          ('https://cdn.example', ''),
          ('https://cdn.example', '../cover.jpg'),
          ('https://cdn.example', '%2fprivate.jpg'),
          ('https://cdn.example', '%255cprivate.jpg'),
          ('https://cdn.example', '%FF.jpg'),
          ('https://cdn.example', 'cover.jpg?token=secret'),
          ('https://cdn.example', 'cover.jpg#fragment'),
        ]) {
          final api = _api(
            _Adapter(
              (_) => _reply(
                comic: _comic(fileServer: server, coverPath: path),
              ),
            ),
          );
          final result = await api.fetch(api.parseReference(_shareUrl));
          expect(result.title, 'Field Notes');
          expect(result.coverUrl, isNull, reason: '$server $path');
        }
      },
    );
  });

  group('PicComic configuration, bindings and covers', () {
    late Directory directory;
    late MetadataStore store;
    late _Adapter metadataAdapter;
    late _Adapter coverAdapter;
    late Dio metadataDio;
    late MetadataProviders api;
    late MetadataService service;
    late Uint8List png;

    MetadataService makeService() => MetadataService.withDependencies(
      gateway: api,
      store: store,
      coverDio: Dio()..httpClientAdapter = coverAdapter,
      connectionDio: metadataDio,
      providerDio: metadataDio,
    );

    setUp(() {
      directory = Directory.systemTemp.createTempSync('venera-piccomic-');
      store = MetadataStore(
        databasePath: '${directory.path}/metadata.db',
        coverDirectory: '${directory.path}/covers',
      );
      metadataAdapter = _Adapter((_) => _reply());
      metadataDio = Dio()..httpClientAdapter = metadataAdapter;
      api = _api(metadataAdapter);
      png = Uint8List.fromList(
        image.encodePng(image.Image(width: 2, height: 3)),
      );
      coverAdapter = _Adapter(
        (_) => ResponseBody.fromBytes(
          png,
          200,
          headers: {
            Headers.contentTypeHeader: ['image/png'],
          },
        ),
      );
      service = makeService();
    });

    tearDown(() {
      store.dispose();
      directory.deleteSync(recursive: true);
    });

    test(
      'login returns a token-filled draft without saving account details',
      () async {
        metadataAdapter.respond = (_) => _loginReply();
        final draft = await service.loginPicComic(
          account: _account,
          password: _password,
          credentials: _applicationCredentials,
        );
        expect(draft.apiKey, _credentials.apiKey);
        expect(draft.signingKey, _credentials.signingKey);
        expect(draft.userToken, _loginToken);
        expect(service.picComicCredentials.isEmpty, isTrue);
        expect(File(store.databasePath).existsSync(), isFalse);
        expect(service.find('local', 'sample-pdf'), isNull);
        expect(coverAdapter.requests, isEmpty);

        await service.configurePicComic(_credentials);
        await service.loginPicComic(
          account: _account,
          password: _password,
          credentials: _applicationCredentials,
        );
        expect(service.picComicCredentials.userToken, _credentials.userToken);
        metadataAdapter.respond = (_) => _loginReply(status: 401);
        await expectLater(
          service.loginPicComic(
            account: _account,
            password: _password,
            credentials: _applicationCredentials,
          ),
          throwsA(_safeLoginError),
        );
        expect(service.picComicCredentials.userToken, _credentials.userToken);

        await service.configurePicComic(draft);
        expect(service.picComicCredentials.userToken, _loginToken);
        final rows = store.preference('picComicUserToken');
        expect(rows, _loginToken);
        final database = File(store.databasePath).readAsBytesSync();
        final contents = latin1.decode(database);
        expect(contents, isNot(contains(_account)));
        expect(contents, isNot(contains(_password.trim())));
      },
    );

    test(
      'saves credentials atomically, retains them across other settings and clears all three',
      () async {
        expect(service.picComicCredentials.isEmpty, isTrue);
        await service.configurePicComic(_credentials);
        await expectLater(
          service.configurePicComic(
            const PicComicCredentials(
              apiKey: 'different',
              signingKey: '',
              userToken: '',
            ),
          ),
          throwsFormatException,
        );
        expect(service.picComicCredentials.apiKey, _credentials.apiKey);
        expect(service.picComicCredentials.signingKey, _credentials.signingKey);
        expect(service.picComicCredentials.userToken, _credentials.userToken);
        store.dispose();
        store = MetadataStore(
          databasePath: '${directory.path}/metadata.db',
          coverDirectory: '${directory.path}/covers',
        );
        service = makeService();
        expect(service.picComicCredentials.isComplete, isTrue);
        await service.configureEh(apiUrl: 'https://metadata.example/api.php');
        await service.configureJm(
          baseUrl: 'https://jm.example',
          coverBaseUrl: 'https://covers.example',
        );
        await service.fetch(_shareUrl);
        expect(
          _headers(metadataAdapter.requests.single)['authorization'],
          _credentials.userToken,
        );
        expect(service.find('local', 'sample-pdf'), isNull);
        await service.configurePicComic(const PicComicCredentials.empty());
        expect(service.picComicCredentials.isEmpty, isTrue);
        await expectLater(service.fetch(_shareUrl), throwsFormatException);
        expect(metadataAdapter.requests, hasLength(1));
      },
    );

    test(
      'tests draft credentials and references without saving preferences or a binding',
      () async {
        await service.testConnection(
          MetadataProviderId.piccomic,
          picComicReference: _shareUrl,
          picComicCredentials: _credentials,
        );
        expect(
          _headers(metadataAdapter.requests.single)['authorization'],
          _credentials.userToken,
        );
        expect(service.picComicCredentials.isEmpty, isTrue);
        expect(File(store.databasePath).existsSync(), isFalse);
        expect(coverAdapter.requests, isEmpty);
        metadataAdapter.respond = (_) => _reply(status: 401);
        await expectLater(
          service.testConnection(
            MetadataProviderId.piccomic,
            picComicReference: _shareUrl,
            picComicCredentials: _credentials,
          ),
          throwsA(_safeProviderError),
        );
        expect(File(store.databasePath).existsSync(), isFalse);
        await expectLater(
          service.testConnection(
            MetadataProviderId.piccomic,
            picComicReference: _shareUrl,
          ),
          throwsFormatException,
        );
        expect(metadataAdapter.requests, hasLength(2));
      },
    );

    test(
      'persists text and cached cover without credentials or changing the original reading data',
      () async {
        await service.configurePicComic(_credentials);
        final original = ComicDetails.fromJson({
          'sourceKey': 'local',
          'comicId': 'sample-pdf',
          'title': 'Original PDF',
          'cover': 'original.png',
          'description': 'Original description',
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
        final request = coverAdapter.requests.single;
        expect(request.uri.toString(), _coverUrl);
        expect(_headers(request)['user-agent'], 'okhttp/3.8.1');
        for (final key in [
          'cookie',
          'authorization',
          'api-key',
          'signature',
          'nonce',
          'time',
        ]) {
          expect(_headers(request).containsKey(key), isFalse, reason: key);
        }
        final applied = service.applyDetails(original);
        expect(applied.title, 'Field Notes');
        expect(applied.description, 'Original description');
        expect(applied.maxPage, 3);
        expect(applied.chapters, same(original.chapters));
        expect(applied.externalIds, {'bangumi': '123', 'piccomic': _id});
        final persisted = jsonEncode(saved.binding.result.toJson());
        for (final secret in [
          _credentials.apiKey,
          _credentials.signingKey,
          _credentials.userToken,
        ]) {
          expect(persisted, isNot(contains(secret)));
        }
        store.dispose();
        store = MetadataStore(
          databasePath: '${directory.path}/metadata.db',
          coverDirectory: '${directory.path}/covers',
        );
        service = makeService();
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
      'old PicComic bindings remain readable after the request implementation changes',
      () {
        final oldResult = MetadataResult.fromJson({
          'reference': {
            'provider': 'piccomic',
            'id': _id,
            'sourceUrl': _shareUrl,
          },
          'title': 'Previously saved',
          'authors': ['Author'],
          'tags': {
            'category': ['Art'],
          },
          'description': 'Old description',
          'pageCount': 12,
          'coverUrl': _coverUrl,
          'fetchedAt': '2026-11-28T00:00:00Z',
        });
        expect(oldResult.reference.provider, MetadataProviderId.piccomic);
        expect(oldResult.title, 'Previously saved');
        expect(oldResult.pageCount, 12);
      },
    );

    test(
      'cover redirects remain on the original public static origin',
      () async {
        final result = await service.fetch(_shareUrl);
        for (final location in [
          'https://other.example/static/cover.png',
          'https://cdn.example/account/cover.png',
          'http://cdn.example/static/cover.png',
        ]) {
          coverAdapter = _Adapter(
            (_) => ResponseBody.fromString(
              '',
              302,
              headers: {
                'location': [location],
              },
            ),
          );
          service = makeService();
          await expectLater(
            service.loadCover(result),
            throwsA(isA<MetadataCoverException>()),
          );
          expect(coverAdapter.requests, hasLength(1));
        }
        coverAdapter = _Adapter((options) {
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
        service = makeService();
        expect(await service.loadCover(result), png);
        expect(coverAdapter.requests, hasLength(2));
        for (final request in coverAdapter.requests) {
          expect(_headers(request).containsKey('authorization'), isFalse);
          expect(_headers(request).containsKey('api-key'), isFalse);
        }
      },
    );

    test('cover validation retains image decoding and size limits', () async {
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
        coverAdapter = _Adapter((_) => response);
        service = makeService();
        await expectLater(
          service.loadCover(result),
          throwsA(isA<MetadataCoverException>()),
        );
      }
    });
  });
}
