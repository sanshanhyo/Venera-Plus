import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_plus/features/metadata/metadata_module.dart';
import 'package:venera_plus/features/metadata/metadata_module_runtime.dart';

const _runtime = MetadataModuleRuntime();
const _emptyModule = MetadataModule(
  id: 'ehentai',
  version: 1,
  source: '''globalThis.MetadataModule = {
    buildRequest: input => ({}), parseResponse: input => ({})
  };''',
);

MetadataModule _module(String expression) => MetadataModule(
  id: 'ehentai',
  version: 1,
  source:
      '''globalThis.MetadataModule = {
    buildRequest: input => ($expression), parseResponse: input => ({})
  };''',
);

bool _nativeAvailable() {
  try {
    _runtime.validate(_emptyModule);
    return true;
  } catch (_) {
    if (const bool.fromEnvironment('CI_REQUIRE_QUICKJS')) rethrow;
    return false;
  }
}

void main() {
  final available = _nativeAvailable();
  group(
    'isolated metadata JavaScript',
    () {
      test('has only parsing helpers and isolates globals between calls', () {
        final module = _module('''{
        host: Object.keys(MetadataHost).sort(),
        http: typeof fetch,
        accountBridge: typeof sendMessage,
        count: globalThis.count = (globalThis.count || 0) + 1
      }''');
        for (var index = 0; index < 3; index++) {
          final result = _runtime.invoke(module, 'buildRequest', {});
          expect(result, {
            'host': [
              'decodeBase64',
              'decodeEntities',
              'decodeJson',
              'selectHtml',
            ],
            'http': 'undefined',
            'accountBridge': 'undefined',
            'count': 1,
          });
        }
      });

      test(
        'decodes large integer JSON without rounding or altering quoted text',
        () {
          final result = _runtime.invoke(
            _module('{value: MetadataHost.decodeJson(input.text)}'),
            'buildRequest',
            {
              'text':
                  r'{"gid":999999999999999999,"small":123,"negative":-999999999999999999,"text":"a\\\"123","n":1.5}',
            },
          );
          expect(result['value'], {
            'gid': '999999999999999999',
            'small': 123,
            'negative': '-999999999999999999',
            'text': 'a\\"123',
            'n': 1.5,
          });
        },
      );

      test('HTML and strict base64 helpers return plain data', () {
        final result = _runtime.invoke(
          _module('''{
          nodes: MetadataHost.selectHtml(input.text, '#title'),
          entities: MetadataHost.decodeEntities('Field &amp; Rain'),
          decoded: MetadataHost.decodeBase64(input.encoded)
        }'''),
          'buildRequest',
          {
            'text': '<h1 id="title">Field &amp; Rain</h1><p>Next</p>',
            'encoded': base64Encode(utf8.encode('画廊')),
          },
        );
        expect(result['entities'], 'Field & Rain');
        expect(result['decoded'], '画廊');
        expect(result['nodes'], [
          {
            'text': 'Field & Rain',
            'attributes': {'id': 'title'},
            'nextText': 'Next',
          },
        ]);
        expect(
          () => _runtime.invoke(
            _module('{value: MetadataHost.decodeBase64(input.encoded)}'),
            'buildRequest',
            {'encoded': '/w=='},
          ),
          throwsA(isA<MetadataModuleException>()),
        );
      });

      test(
        'requires a synchronous module interface and redacts script failures',
        () {
          for (final source in [
            'globalThis.MetadataModule = {};',
            '''globalThis.MetadataModule = {
              buildRequest: async input => ({}), parseResponse: input => ({})
            };''',
            '''globalThis.MetadataModule = {
              buildRequest: input => ({}), async parseResponse(input) { return {}; }
            };''',
            '''globalThis.MetadataModule = {
              *buildRequest(input) { yield {}; }, parseResponse: input => ({})
            };''',
            '''globalThis.MetadataModule = {
              buildRequest: input => ({}), async *parseResponse(input) { yield {}; }
            };''',
            'throw new Error("downloaded private page");',
            'not valid JavaScript <',
          ]) {
            expect(
              () => _runtime.validate(
                MetadataModule(id: 'ehentai', version: 1, source: source),
              ),
              throwsA(
                isA<MetadataModuleException>().having(
                  (error) => error.message,
                  'safe message',
                  'Metadata module could not run.',
                ),
              ),
            );
          }
          for (final expression in [
            'Promise.resolve({})',
            '[]',
            'null',
            '({value: undefined}).value',
          ]) {
            expect(
              () => _runtime.invoke(_module(expression), 'buildRequest', {}),
              throwsA(isA<MetadataModuleException>()),
            );
          }
        },
      );

      test('bounds script execution and helper calls', () {
        final looping = MetadataModule(
          id: 'ehentai',
          version: 1,
          source: 'while(true) {}',
        );
        expect(
          () => _runtime.validate(looping),
          throwsA(isA<MetadataModuleException>()),
        );
        final tooManyCalls = MetadataModule(
          id: 'ehentai',
          version: 1,
          source: '''globalThis.MetadataModule = {
          buildRequest(input) {
            for(let i=0;i<100;i++) MetadataHost.decodeEntities('text');
            return {};
          },
          parseResponse: input => ({})
        };''',
        );
        expect(
          () => _runtime.invoke(tooManyCalls, 'buildRequest', {}),
          throwsA(isA<MetadataModuleException>()),
        );
      });

      test('actual EH module retains 18 digit identity and probe contract', () {
        final module = MetadataModule(
          id: 'ehentai',
          version: 1,
          source: File('metadata-modules/ehentai.js').readAsStringSync(),
        );
        final input = <String, dynamic>{
          'operation': 'fetch',
          'reference': {'id': '999999999999999999', 'token': 'abcdef1234'},
          'config': {'ehApiUrl': 'https://api.e-hentai.org/api.php'},
        };
        final request = _runtime.invoke(module, 'buildRequest', input);
        expect(
          request['body'],
          contains('[[999999999999999999,"abcdef1234"]]'),
        );
        final result = _runtime.invoke(module, 'parseResponse', {
          ...input,
          'text':
              '{"gmetadata":[{"gid":999999999999999999,"token":"abcdef1234",'
              '"title":"Field &amp; Rain","tags":["artist:Painter"],"filecount":"24"}]}',
        });
        expect(result['title'], 'Field & Rain');
        expect(result['authors'], ['Painter']);
        expect(result['pageCount'], '24');
        expect(
          _runtime.invoke(module, 'parseResponse', {
            'operation': 'probe',
            'text': '{"error":"gdata request needs a gidlist"}',
          }),
          {'connected': true},
        );
      });

      test(
        'actual JM module parses static base64 but never executes page scripts',
        () {
          final module = MetadataModule(
            id: 'jmcomic',
            version: 1,
            source: File('metadata-modules/jmcomic.js').readAsStringSync(),
          );
          const page = '''<html><body>
        <script>throw new Error('page script must not run');</script>
        <h1 id="book-name">Sketches &amp; Walks</h1>
        <span class="number">識別碼：JM456</span>
        <span itemprop="author" data-type="author"><a>Painter</a></span>
        <span class="pagecount">頁數:3</span>
      </body></html>''';
          final result = _runtime.invoke(module, 'parseResponse', {
            'operation': 'fetch',
            'reference': {
              'id': '456',
              'sourceUrl': 'https://18comic.vip/album/456/',
            },
            'config': {'jmCoverBaseUrl': 'https://cdn.example'},
            'text':
                'const html = base64DecodeUtf8("${base64Encode(utf8.encode(page))}")',
          });
          expect(result['title'], 'Sketches & Walks');
          expect(result['authors'], ['Painter']);
          expect(
            result['coverUrl'],
            'https://cdn.example/media/albums/456.jpg',
          );
          expect(result['pageCount'], '3');
        },
      );
    },
    skip: available ? false : 'flutter_qjs native library is unavailable',
  );
}
