import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_plus/features/metadata/metadata_module_repository.dart';

const _source = '''globalThis.MetadataModule = {
  buildRequest: input => ({method: 'GET', url: 'https://example.org/'}),
  parseResponse: input => ({title: 'Fixture'})
};''';
const _ref = '0123456789abcdef0123456789abcdef01234567';

Map<String, Object> _entry({
  String id = 'ehentai',
  int version = 1,
  int apiVersion = 1,
  String source = _source,
  String? digest,
}) => {
  'id': id,
  'version': version,
  'apiVersion': apiVersion,
  'ref': _ref,
  'sha256': digest ?? sha256.convert(utf8.encode(source)).toString(),
};

String _index(List<Object> entries) =>
    jsonEncode({'schemaVersion': 1, 'modules': entries});

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('metadata-modules-test-');
  });
  tearDown(() => directory.delete(recursive: true));

  MetadataModuleRepository repository(
    _Adapter adapter, {
    void Function(MetadataModule)? validator,
  }) => MetadataModuleRepository(
    directory: directory,
    dio: Dio()..httpClientAdapter = adapter,
    validateModule: validator ?? (_) {},
  );

  test(
    'catalog downloads only the index and never installs a script',
    () async {
      final adapter = _Adapter([
        _Reply(_index([_entry(), _entry(id: 'jmcomic', version: 2)])),
      ]);
      final loader = repository(adapter);
      final items = await loader.catalog();
      expect(items.map((item) => (item.id, item.version)), [
        ('ehentai', 1),
        ('jmcomic', 2),
      ]);
      expect(adapter.requests.single.uri, MetadataModuleRepository.indexUri);
      expect(await loader.installed(), isEmpty);
      expect(directory.listSync(), isEmpty);
    },
  );

  test(
    'uninstalled reads and updates stay local and require installation',
    () async {
      final adapter = _Adapter([]);
      final loader = repository(adapter);
      for (final id in ['ehentai', 'jmcomic']) {
        await expectLater(
          loader.load(id),
          throwsA(
            isA<MetadataModuleException>().having(
              (error) => error.message,
              'message',
              'Please install this metadata plugin first.',
            ),
          ),
        );
        await expectLater(
          loader.update(id),
          throwsA(isA<MetadataModuleException>()),
        );
      }
      expect(await loader.installed(), isEmpty);
      expect(adapter.requests, isEmpty);
      expect(directory.listSync(), isEmpty);
    },
  );

  test(
    'explicit installation downloads one immutable script and caches it',
    () async {
      final adapter = _Adapter([
        _Reply(_index([_entry(), _entry(id: 'jmcomic')])),
        const _Reply(_source),
      ]);
      var validations = 0;
      final loader = repository(adapter, validator: (_) => validations++);
      final module = await loader.install('ehentai');
      expect(module.source, _source);
      expect(module.version, 1);
      expect(validations, 1);
      expect(adapter.requests.map((request) => request.uri.toString()), [
        'https://raw.githubusercontent.com/sanshanhyo/Venera-Plus/'
            'refs/heads/metadata-modules/metadata-modules/index.json',
        'https://raw.githubusercontent.com/sanshanhyo/Venera-Plus/'
            '$_ref/metadata-modules/ehentai.js',
      ]);
      expect(
        adapter.requests.every((request) => !request.followRedirects),
        isTrue,
      );
      expect(await loader.load('ehentai'), same(module));
      expect(await loader.install('ehentai'), same(module));
      expect(adapter.requests, hasLength(2));
      final offline = _Adapter([]);
      expect((await repository(offline).load('ehentai')).source, _source);
      expect(offline.requests, isEmpty);
      expect(await File('${directory.path}/jmcomic.json').exists(), isFalse);
    },
  );

  test('simultaneous installation shares the download', () async {
    final gate = Completer<void>();
    final adapter = _Adapter([
      _Reply(_index([_entry()])),
      const _Reply(_source),
    ], gate: gate.future);
    final loader = repository(adapter);
    final first = loader.install('ehentai');
    final second = loader.install('ehentai');
    await adapter.started.future;
    gate.complete();
    final results = await Future.wait([first, second]);
    expect(results[0], same(results[1]));
    expect(adapter.requests, hasLength(2));
  });

  test(
    'installed plugins reopen offline and uninstall independently',
    () async {
      final adapter = _Adapter([
        _Reply(_index([_entry(), _entry(id: 'jmcomic')])),
        const _Reply(_source),
        _Reply(_index([_entry(), _entry(id: 'jmcomic')])),
        const _Reply(_source),
      ]);
      final loader = repository(adapter);
      await loader.install('ehentai');
      await loader.install('jmcomic');
      final offline = _Adapter([]);
      final reopened = repository(offline);
      expect((await reopened.installed()).map((module) => module.id), [
        'ehentai',
        'jmcomic',
      ]);
      expect((await reopened.load('ehentai')).version, 1);
      await reopened.uninstall('ehentai');
      expect((await reopened.installed()).single.id, 'jmcomic');
      await expectLater(
        reopened.load('ehentai'),
        throwsA(isA<MetadataModuleException>()),
      );
      expect((await reopened.load('jmcomic')).version, 1);
      expect(await File('${directory.path}/ehentai.json').exists(), isFalse);
      expect(offline.requests, isEmpty);
    },
  );

  test(
    'uninstall waits for an in-flight installation before removing it',
    () async {
      final gate = Completer<void>();
      final adapter = _Adapter([
        _Reply(_index([_entry()])),
        const _Reply(_source),
      ], gate: gate.future);
      final loader = repository(adapter);
      final installation = loader.install('ehentai');
      await adapter.started.future;
      final removal = loader.uninstall('ehentai');
      gate.complete();
      await installation;
      await removal;
      expect(await loader.installed(), isEmpty);
      expect(directory.listSync(), isEmpty);
    },
  );

  test('checksum and invalid source never replace a verified cache', () async {
    final first = _Adapter([
      _Reply(_index([_entry()])),
      const _Reply(_source),
    ]);
    var rejectSource = false;
    final loader = repository(
      first,
      validator: (_) {
        if (rejectSource) throw const FormatException('Downloaded response');
      },
    );
    final original = await loader.install('ehentai');
    final originalBytes = await File(
      '${directory.path}/ehentai.json',
    ).readAsBytes();
    first.replies.addAll([
      _Reply(_index([_entry(version: 2)])),
      const _Reply('corrupted script'),
    ]);
    await expectLater(
      loader.update('ehentai'),
      throwsA(isA<MetadataModuleException>()),
    );
    expect(await loader.load('ehentai'), same(original));
    expect(
      await File('${directory.path}/ehentai.json').readAsBytes(),
      originalBytes,
    );

    const nextSource = 'valid hash but invalid module interface';
    first.replies.addAll([
      _Reply(_index([_entry(version: 2, source: nextSource)])),
      const _Reply(nextSource),
    ]);
    rejectSource = true;
    await expectLater(
      loader.update('ehentai'),
      throwsA(isA<MetadataModuleException>()),
    );
    expect(await loader.load('ehentai'), same(original));
    expect(
      await File('${directory.path}/ehentai.json').readAsBytes(),
      originalBytes,
    );
    expect(directory.listSync().whereType<File>(), hasLength(1));
  });

  test('updates reject rollback and same-version content changes', () async {
    final adapter = _Adapter([
      _Reply(_index([_entry(version: 2)])),
      const _Reply(_source),
    ]);
    final loader = repository(adapter);
    await loader.install('ehentai');
    for (final entry in [
      _entry(version: 1),
      _entry(version: 2, source: 'changed'),
    ]) {
      adapter.replies.add(_Reply(_index([entry])));
      await expectLater(
        loader.update('ehentai'),
        throwsA(isA<MetadataModuleException>()),
      );
    }
    expect((await loader.load('ehentai')).version, 2);
    expect(adapter.requests, hasLength(4));
  });

  test(
    'completed update installs atomically while pending update leaves cache usable',
    () async {
      final adapter = _Adapter([
        _Reply(_index([_entry()])),
        const _Reply(_source),
      ]);
      final loader = repository(adapter);
      final first = await loader.install('ehentai');
      const next = '$_source\n// version two';
      final gate = Completer<void>();
      adapter.gate = gate.future;
      adapter.replies.addAll([
        _Reply(_index([_entry(version: 2, source: next)])),
        const _Reply(next),
      ]);
      final update = loader.update('ehentai');
      expect(await loader.load('ehentai'), same(first));
      gate.complete();
      final second = await update;
      expect(second.version, 2);
      expect((await repository(_Adapter([])).load('ehentai')).source, next);
      expect(directory.listSync().whereType<File>(), hasLength(1));
    },
  );

  test(
    'malformed, unsupported and redirected packages fail before installing',
    () async {
      final cases = <_Reply>[
        const _Reply('not json'),
        _Reply(_index([_entry(), _entry()])),
        _Reply(_index([_entry(apiVersion: 2)])),
        _Reply(
          _index([
            {..._entry(), 'id': '../escape'},
          ]),
        ),
        _Reply(
          _index([
            {..._entry(), 'ref': 'main'},
          ]),
        ),
        _Reply(
          _index([
            {..._entry(), 'version': 0},
          ]),
        ),
        const _Reply('', status: 302),
        _Reply('x' * (64 * 1024 + 1)),
      ];
      for (final reply in cases) {
        final adapter = _Adapter([reply]);
        await expectLater(
          repository(adapter).install('ehentai'),
          throwsA(isA<MetadataModuleException>()),
        );
        expect(adapter.requests, hasLength(1));
        expect(directory.listSync(), isEmpty);
      }
    },
  );

  test(
    'tampered cache needs explicit reinstallation and failures leave no file',
    () async {
      final adapter = _Adapter([
        _Reply(_index([_entry()])),
        const _Reply(_source),
      ]);
      final installed = repository(adapter);
      await installed.install('ehentai');
      final cache = File('${directory.path}/ehentai.json');
      final value =
          jsonDecode(await cache.readAsString()) as Map<String, dynamic>;
      value['source'] = 'tampered';
      await cache.writeAsString(jsonEncode(value));
      final fresh = _Adapter([
        _Reply(_index([_entry()])),
        const _Reply(_source),
      ]);
      await expectLater(
        installed.load('ehentai'),
        throwsA(isA<MetadataModuleException>()),
      );
      expect(await installed.installed(), isEmpty);
      expect(fresh.requests, isEmpty);
      expect((await repository(fresh).install('ehentai')).source, _source);
      expect(fresh.requests, hasLength(2));
      final failure = _Adapter([
        const _Reply('private server text', status: 503),
      ]);
      await expectLater(
        repository(failure).install('jmcomic'),
        throwsA(
          isA<MetadataModuleException>().having(
            (error) => error.message,
            'safe message',
            'Metadata module download failed. Please try again.',
          ),
        ),
      );
      expect(await File('${directory.path}/jmcomic.json').exists(), isFalse);
    },
  );

  test('invalid module identifiers never become paths or requests', () async {
    final adapter = _Adapter([]);
    final loader = repository(adapter);
    for (final id in ['../ehentai', '', 'piccomic', 'EHentai']) {
      await expectLater(
        loader.load(id),
        throwsA(isA<MetadataModuleException>()),
      );
      expect(() => loader.update(id), throwsA(isA<MetadataModuleException>()));
    }
    expect(adapter.requests, isEmpty);
    expect(directory.listSync(), isEmpty);
  });
}

class _Reply {
  const _Reply(this.text, {this.status = 200});

  final String text;
  final int status;
}

class _Adapter implements HttpClientAdapter {
  _Adapter(Iterable<_Reply> replies, {this.gate}) : replies = Queue.of(replies);

  final Queue<_Reply> replies;
  Future<void>? gate;
  final requests = <RequestOptions>[];
  final started = Completer<void>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (!started.isCompleted) started.complete();
    await gate;
    final reply = replies.removeFirst();
    return ResponseBody.fromString(reply.text, reply.status);
  }

  @override
  void close({bool force = false}) {}
}
