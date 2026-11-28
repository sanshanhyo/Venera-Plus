import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;
import 'package:uuid/uuid.dart';
import 'package:venera_plus/features/metadata/metadata_models.dart';
import 'package:venera_plus/network/proxy.dart';

/// A separate client deliberately has no account cookies or application network
/// interceptors. Redirects are inspected by callers before making another request.
Dio createMetadataDio() {
  final dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      sendTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 20),
      followRedirects: false,
      maxRedirects: 0,
    ),
  );
  dio.httpClientAdapter = _MetadataHttpAdapter();
  return dio;
}

class _MetadataHttpAdapter implements HttpClientAdapter {
  final _adapters = <String, IOHttpClientAdapter>{};
  bool _closed = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (_closed) throw StateError('Metadata client is closed');
    final proxy = await getProxy();
    final directive = _proxyDirective(proxy);
    final adapter = _adapters.putIfAbsent(
      directive,
      () => IOHttpClientAdapter(
        createHttpClient: () => HttpClient()..findProxy = (_) => directive,
      ),
    );
    return adapter.fetch(
      options.copyWith(followRedirects: false, maxRedirects: 0),
      requestStream,
      cancelFuture,
    );
  }

  static String _proxyDirective(String? proxy) {
    if (proxy == null || proxy.trim().isEmpty) return 'DIRECT';
    final value = proxy.trim();
    final uri = Uri.tryParse(value.contains('://') ? value : 'http://$value');
    if (uri == null ||
        !const {'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        !uri.hasPort ||
        uri.port <= 0 ||
        uri.port > 65535 ||
        uri.userInfo.isNotEmpty ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const MetadataProviderException(
        'Metadata requests require an HTTP proxy with a host and port.',
      );
    }
    return 'PROXY ${uri.host}:${uri.port}';
  }

  @override
  void close({bool force = false}) {
    _closed = true;
    for (final adapter in _adapters.values) {
      adapter.close(force: force);
    }
    _adapters.clear();
  }
}

class MetadataProviderException implements Exception {
  const MetadataProviderException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// Explicit-reference metadata only. No filename search or gallery-page images
/// are requested. JM's HTML fields follow JMComic-Crawler-Python v2.7.10; see
/// third_party_notices/jmcomic_metadata.txt for its MIT notice.
class MetadataProviders implements MetadataGateway {
  MetadataProviders({
    Dio? dio,
    Uri? ehApiUri,
    Uri? jmBaseUri,
    Uri? jmCoverBaseUri,
    this.picComicCredentials = const PicComicCredentials.empty(),
    DateTime Function()? picComicClock,
    String Function()? picComicNonce,
    this.requestInterval = const Duration(seconds: 2),
  }) : _dio = dio ?? createMetadataDio(),
       ehApiUri = normalizeEhApiUrl((ehApiUri ?? defaultEhApiUri).toString()),
       jmBaseUri = _origin(jmBaseUri ?? defaultJmBaseUri),
       jmCoverBaseUri = _origin(jmCoverBaseUri ?? defaultJmCoverBaseUri),
       _picComicClock = picComicClock ?? DateTime.now,
       _picComicNonce = picComicNonce ?? _newPicComicNonce;

  static final defaultJmBaseUri = Uri.parse('https://18comic.vip');
  static final defaultJmCoverBaseUri = Uri.parse(
    'https://cdn-msp.jmapiproxy1.cc',
  );
  static final defaultEhApiUri = Uri.parse('https://api.e-hentai.org/api.php');
  static final _picComicApiUri = Uri.parse('https://picaapi.picacomic.com/');
  static const _maximumResponseBytes = 4 * 1024 * 1024;
  static final _ehPath = RegExp(r'^/g/([1-9][0-9]*)/([a-fA-F0-9]{10})/?$');
  static final _jmPath = RegExp(r'^/album/([1-9][0-9]*)/?$');
  static final _jmId = RegExp(r'^(?:[jJ][mM])?([1-9][0-9]*)$');
  static final _picComicId = RegExp(r'^[a-fA-F0-9]{24}$');
  static final _picComicShareUri = RegExp(
    r'^(?:pika://comic/[a-f0-9]{24}/?|https?://pika/comic/[a-f0-9]{24}/?)$',
    caseSensitive: false,
  );
  static final _picComicPath = RegExp(r'^/comic/([a-fA-F0-9]{24})/?$');
  static final _pikaComicPath = RegExp(r'^/([a-fA-F0-9]{24})/?$');
  static final _wrappedHtml = RegExp(
    r'''const\s+html\s*=\s*base64DecodeUtf8\("([A-Za-z0-9+/=\r\n]+)"\)''',
  );

  final Dio _dio;
  final Uri ehApiUri;
  final Uri jmBaseUri;
  final Uri jmCoverBaseUri;
  final PicComicCredentials picComicCredentials;
  final DateTime Function() _picComicClock;
  final String Function() _picComicNonce;
  final String _picComicAppUuid = const Uuid().v4();
  final Duration requestInterval;
  Future<void> _tail = Future<void>.value();
  DateTime? _lastRequestAt;

  static String _newPicComicNonce() => const Uuid().v4().replaceAll('-', '');

  static Uri normalizeEhApiUrl(String input) {
    final value = input.trim();
    if (value.isEmpty) return defaultEhApiUri;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        !_isHttpsUri(uri) ||
        _isPrivateHost(uri.host) ||
        uri.hasQuery ||
        uri.hasFragment ||
        value.contains('\\')) {
      throw const FormatException('Use a public HTTPS API URL.');
    }
    return uri;
  }

  static Uri normalizeJmOrigin(String input) {
    final uri = Uri.tryParse(input.trim());
    if (uri == null) {
      throw const FormatException('Use a public HTTPS origin without a path.');
    }
    return _origin(uri);
  }

  static Uri _origin(Uri uri) {
    if (!_isHttpsUri(uri) ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasQuery ||
        uri.hasFragment ||
        _isPrivateHost(uri.host)) {
      throw const FormatException('Use a public HTTPS origin without a path.');
    }
    return Uri(scheme: 'https', host: uri.host);
  }

  static bool _isHttpsUri(Uri uri) =>
      uri.scheme == 'https' &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      (!uri.hasPort || uri.port == 443);

  static bool _isPrivateHost(String host) {
    final value = host.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
    return value == 'localhost' ||
        value.endsWith('.localhost') ||
        value.endsWith('.local') ||
        value.endsWith('.internal') ||
        value.endsWith('.lan') ||
        value.endsWith('.home') ||
        !value.contains('.') ||
        RegExp(r'^[0-9.]+$').hasMatch(value) ||
        InternetAddress.tryParse(value) != null;
  }

  static String _id(String id) {
    final number = int.tryParse(id);
    if (number == null || number <= 0 || id.length > 18) {
      throw const FormatException('Invalid comic ID.');
    }
    return number.toString();
  }

  @override
  MetadataReference parseReference(
    String input, {
    MetadataProviderId? provider,
  }) {
    final value = input.trim();
    if (provider == null || provider == MetadataProviderId.piccomic) {
      final picComic = _parsePicComicReference(value);
      if (picComic != null) return picComic;
      if (provider == MetadataProviderId.piccomic) {
        throw const FormatException(
          'Enter a PicComic ID or a pika comic share link.',
        );
      }
    }
    if (provider == null || provider == MetadataProviderId.jmcomic) {
      final match = _jmId.firstMatch(value);
      if (match != null) {
        final id = _id(match[1]!);
        return MetadataReference(
          provider: MetadataProviderId.jmcomic,
          id: id,
          sourceUrl: jmBaseUri.resolve('/album/$id/').toString(),
        );
      }
    }

    final uri = Uri.tryParse(value);
    if (uri == null || !_isHttpsUri(uri) || value.contains('\\')) {
      throw const FormatException(
        'Enter an HTTPS gallery link or a JMComic ID.',
      );
    }
    final host = uri.host.toLowerCase();
    if ((provider == null || provider == MetadataProviderId.ehentai) &&
        const {'e-hentai.org', 'exhentai.org'}.contains(host)) {
      final match = _ehPath.firstMatch(uri.path);
      if (match == null) {
        throw const FormatException('Use a complete E-Hentai gallery link.');
      }
      final id = _id(match[1]!);
      final token = match[2]!.toLowerCase();
      return MetadataReference(
        provider: MetadataProviderId.ehentai,
        id: id,
        token: token,
        sourceUrl: 'https://$host/g/$id/$token/',
      );
    }
    if ((provider == null || provider == MetadataProviderId.jmcomic) &&
        host == jmBaseUri.host) {
      final match = _jmPath.firstMatch(uri.path);
      if (match != null) {
        final id = _id(match[1]!);
        return MetadataReference(
          provider: MetadataProviderId.jmcomic,
          id: id,
          sourceUrl: jmBaseUri.resolve('/album/$id/').toString(),
        );
      }
    }
    throw const FormatException(
      'Use an E-Hentai gallery link, a JMComic ID, or the configured JMComic album URL.',
    );
  }

  static MetadataReference? _parsePicComicReference(String input) {
    String? id;
    if (_picComicId.hasMatch(input)) {
      id = input;
    } else {
      // Uri normalises explicit default ports away, so validate the original
      // share syntax before inspecting its parsed host and path.
      if (!_picComicShareUri.hasMatch(input)) return null;
      final uri = Uri.tryParse(input);
      if (uri == null ||
          uri.userInfo.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment ||
          input.contains('\\')) {
        return null;
      }
      if (uri.scheme == 'pika' && uri.host == 'comic' && !uri.hasPort) {
        id = _pikaComicPath.firstMatch(uri.path)?[1];
      } else if (const {'http', 'https'}.contains(uri.scheme) &&
          uri.host == 'pika' &&
          !uri.hasPort) {
        id = _picComicPath.firstMatch(uri.path)?[1];
      }
    }
    if (id == null) return null;
    id = id.toLowerCase();
    return MetadataReference(
      provider: MetadataProviderId.piccomic,
      id: id,
      sourceUrl: 'pika://comic/$id/',
    );
  }

  /// The single-comic response supplies a public CDN address. Download it
  /// separately from the authenticated API, on HTTPS and within /static/.
  static bool isAllowedPicComicCoverUri(Uri uri) {
    if (!_isHttpsUri(uri) ||
        _isPrivateHost(uri.host) ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.toString().contains('\\') ||
        !uri.path.startsWith('/static/')) {
      return false;
    }
    final path = uri.path.substring('/static/'.length);
    if (path.isEmpty) return false;
    try {
      return path.split('/').every((segment) {
        final decoded = Uri.decodeComponent(segment);
        return decoded.isNotEmpty &&
            decoded != '.' &&
            decoded != '..' &&
            !decoded.contains('/') &&
            !decoded.contains('\\') &&
            !decoded.contains('%') &&
            !decoded.contains(RegExp(r'[\x00-\x1f\x7f]'));
      });
    } on FormatException {
      return false;
    }
  }

  @override
  bool isAllowedCoverUri(MetadataProviderId provider, Uri uri) {
    if (!_isHttpsUri(uri) || uri.hasFragment) return false;
    final host = uri.host.toLowerCase();
    return switch (provider) {
      MetadataProviderId.ehentai =>
        host == 'ehgt.org' ||
            host.endsWith('.ehgt.org') ||
            host == 's.exhentai.org',
      MetadataProviderId.jmcomic => host == jmCoverBaseUri.host,
      MetadataProviderId.piccomic => isAllowedPicComicCoverUri(uri),
    };
  }

  @override
  Future<MetadataResult> fetch(MetadataReference reference) async {
    final verified = parseReference(
      reference.sourceUrl,
      provider: reference.provider,
    );
    if (verified.id != reference.id || verified.token != reference.token) {
      throw const FormatException(
        'The comic reference does not match its URL.',
      );
    }
    final previous = _tail;
    final completer = Completer<void>();
    _tail = completer.future;
    await previous;
    try {
      final last = _lastRequestAt;
      if (last != null) {
        final remaining = requestInterval - DateTime.now().difference(last);
        if (remaining > Duration.zero) await Future<void>.delayed(remaining);
      }
      _lastRequestAt = DateTime.now();
      return switch (verified.provider) {
        MetadataProviderId.ehentai => await _fetchEh(verified),
        MetadataProviderId.jmcomic => await _fetchJm(verified),
        MetadataProviderId.piccomic => await _fetchPicComic(verified),
      };
    } finally {
      completer.complete();
    }
  }

  /// Checks service access without creating or changing a metadata binding.
  /// PicComic uses a supplied comic reference and its configured credentials.
  Future<void> testConnection(
    MetadataProviderId provider, {
    String? picComicReference,
  }) async {
    if (provider == MetadataProviderId.piccomic) {
      final reference = parseReference(
        picComicReference ?? '',
        provider: provider,
      );
      await fetch(reference);
      return;
    }
    if (provider == MetadataProviderId.ehentai) {
      final text = await _requestText(
        ehApiUri,
        method: 'POST',
        data: {'method': 'gdata', 'gidlist': [], 'namespace': 1},
      );
      Object? decoded;
      try {
        decoded = jsonDecode(text);
      } on FormatException {
        throw const MetadataProviderException(
          'Invalid E-Hentai metadata response.',
        );
      }
      // The empty-list response exercises gdata without retrieving a gallery.
      if (decoded is! Map ||
          decoded['error'] != 'gdata request needs a gidlist') {
        throw const MetadataProviderException(
          'Invalid E-Hentai metadata response.',
        );
      }
      return;
    }
    final text = await _requestText(
      jmBaseUri.resolve('/'),
      method: 'GET',
      referer: jmBaseUri.toString(),
    );
    final document = html.parse(text);
    // A successful status with an empty body or a challenge is not a usable
    // website connection. This does not promise that album metadata is readable.
    if (document.body?.text.trim().isEmpty != false ||
        !RegExp(
          r'<(?:html|body|head)\b',
          caseSensitive: false,
        ).hasMatch(text) ||
        document.querySelector('#challenge-form, #cf-challenge-running') !=
            null) {
      throw const MetadataProviderException(
        'The metadata source returned an invalid website response.',
      );
    }
  }

  Map<String, String> _picComicHeaders(
    Uri uri, {
    required String method,
    bool includeAuthorization = true,
  }) {
    final timestamp = (_picComicClock().millisecondsSinceEpoch ~/ 1000)
        .toString();
    final nonce = _picComicNonce();
    if (!RegExp(r'^[a-fA-F0-9]{32}$').hasMatch(nonce)) {
      throw const MetadataProviderException(
        'Unable to prepare the PicComic request.',
      );
    }
    // The protocol is documented against pica-go; all credential material is
    // supplied by the user. See third_party_notices/piccomic_metadata.txt.
    final message =
        '${uri.path.substring(1)}$timestamp$nonce$method${picComicCredentials.apiKey}'
            .toLowerCase();
    final signature = Hmac(
      sha256,
      utf8.encode(picComicCredentials.signingKey),
    ).convert(utf8.encode(message)).toString();
    return {
      'Accept': 'application/vnd.picacomic.com.v1+json',
      'api-key': picComicCredentials.apiKey,
      if (includeAuthorization) 'authorization': picComicCredentials.userToken,
      'time': timestamp,
      'nonce': nonce,
      'signature': signature,
      'app-channel': '2',
      'app-version': '2.2.1.2.3.3',
      'app-uuid': _picComicAppUuid,
      'app-platform': 'android',
      'app-build-version': '44',
      'Content-Type': 'application/json; charset=UTF-8',
      'User-Agent': 'okhttp/3.8.1',
      'image-quality': 'original',
    };
  }

  /// Exchanges an account and password for a user token without saving them.
  Future<String> loginPicComic({
    required String account,
    required String password,
  }) async {
    picComicCredentials.validateApplication();
    final email = account.trim();
    if (email.isEmpty || password.isEmpty) {
      throw const FormatException('Enter your PicComic account and password.');
    }
    final uri = _picComicApiUri.resolve('auth/sign-in');
    final String text;
    try {
      text = await _requestText(
        uri,
        method: 'POST',
        data: {'email': email, 'password': password},
        headers: _picComicHeaders(
          uri,
          method: 'POST',
          includeAuthorization: false,
        ),
      );
    } on MetadataProviderException catch (error) {
      if (const {400, 401, 403}.contains(error.statusCode)) {
        throw MetadataProviderException(
          'PicComic login failed. Check your account and application credentials.',
          statusCode: error.statusCode,
        );
      }
      rethrow;
    } catch (_) {
      throw const MetadataProviderException(
        'Unable to connect to the metadata source.',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      throw const MetadataProviderException('Invalid PicComic login response.');
    }
    if (decoded is! Map) {
      throw const MetadataProviderException('Invalid PicComic login response.');
    }
    if (decoded['code'] != 200) {
      // Login responses must not reflect account details into error messages.
      throw const MetadataProviderException(
        'PicComic login failed. Check your account and application credentials.',
      );
    }
    final data = decoded['data'];
    final token = data is Map ? data['token'] : null;
    if (token is! String) {
      throw const MetadataProviderException('Invalid PicComic login response.');
    }
    try {
      PicComicCredentials(
        apiKey: picComicCredentials.apiKey,
        signingKey: picComicCredentials.signingKey,
        userToken: token,
      ).validate();
    } on FormatException {
      throw const MetadataProviderException('Invalid PicComic login response.');
    }
    return token;
  }

  Future<MetadataResult> _fetchPicComic(MetadataReference reference) async {
    picComicCredentials.validate();
    final uri = _picComicApiUri.resolve('comics/${reference.id}');
    final String text;
    try {
      text = await _requestText(
        uri,
        method: 'GET',
        headers: _picComicHeaders(uri, method: 'GET'),
      );
    } on MetadataProviderException catch (error) {
      if (error.statusCode == 401 || error.statusCode == 403) {
        throw MetadataProviderException(
          'PicComic authorization failed. Check the API key, signing key and user token.',
          statusCode: error.statusCode,
        );
      }
      rethrow;
    } catch (_) {
      throw const MetadataProviderException(
        'Unable to connect to the metadata source.',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      throw const MetadataProviderException(
        'Invalid PicComic metadata response.',
      );
    }
    if (decoded is! Map) {
      throw const MetadataProviderException(
        'Invalid PicComic metadata response.',
      );
    }
    if (decoded['code'] != 200) {
      if (decoded['code'] == 401 || decoded['code'] == 403) {
        throw const MetadataProviderException(
          'PicComic authorization failed. Check the API key, signing key and user token.',
        );
      }
      // Server error messages can include reflected headers or credentials.
      throw const MetadataProviderException('PicComic returned an error.');
    }
    final data = decoded['data'];
    final comic = data is Map ? data['comic'] : null;
    if (comic is! Map ||
        comic['_id'] is! String ||
        (comic['_id'] as String).toLowerCase() != reference.id ||
        comic['title'] is! String ||
        (comic['author'] != null && comic['author'] is! String) ||
        comic['tags'] is! List ||
        (comic['tags'] as List).any((tag) => tag is! String)) {
      throw const MetadataProviderException(
        'Invalid PicComic metadata response.',
      );
    }
    final title = _normalizedText(comic['title'] as String);
    if (title.isEmpty) {
      throw const MetadataProviderException(
        'PicComic returned no comic title.',
      );
    }
    final author = _normalizedText(comic['author'] as String? ?? '');
    final tags = <String, List<String>>{};
    for (final tag in comic['tags'] as List) {
      _addTag(tags, 'tags', _normalizedText(tag as String));
    }
    return MetadataResult(
      reference: reference,
      title: title,
      authors: [if (author.isNotEmpty) author],
      tags: tags,
      coverUrl: _picComicCover(comic['thumb']),
    );
  }

  String? _picComicCover(Object? thumb) {
    if (thumb is! Map ||
        thumb['fileServer'] is! String ||
        thumb['path'] is! String) {
      return null;
    }
    final server = Uri.tryParse((thumb['fileServer'] as String).trim());
    if (server == null ||
        !_isHttpsUri(server) ||
        (server.path.isNotEmpty && server.path != '/') ||
        server.hasQuery ||
        server.hasFragment) {
      return null;
    }
    return _validatedCover(
      MetadataProviderId.piccomic,
      '${server.origin}/static/${thumb['path']}',
    );
  }

  Future<String> _requestText(
    Uri uri, {
    required String method,
    Object? data,
    String? referer,
    Map<String, String>? headers,
  }) async {
    final token = CancelToken();
    try {
      final response = await _dio.request<ResponseBody>(
        uri.toString(),
        data: data,
        cancelToken: token,
        options: Options(
          method: method,
          responseType: ResponseType.stream,
          followRedirects: false,
          maxRedirects: 0,
          validateStatus: (_) => true,
          headers: {
            'Accept': method == 'POST'
                ? 'application/json'
                : 'text/html,application/xhtml+xml',
            'User-Agent': 'Venera-Plus metadata',
            if (method == 'POST') 'Content-Type': 'application/json',
            'Referer': ?referer,
            ...?headers,
          },
        ),
      );
      final status = response.statusCode;
      if (status != 200) {
        token.cancel();
        throw MetadataProviderException(switch (status) {
          301 ||
          302 ||
          303 ||
          307 ||
          308 => 'The metadata site moved. Check the source address.',
          401 || 403 => 'The metadata source denied access.',
          404 => 'The comic was not found at this source.',
          429 => 'The metadata source is busy. Please try again later.',
          _ => 'The metadata source returned an error.',
        }, statusCode: status);
      }
      final length = int.tryParse(
        response.headers.value(Headers.contentLengthHeader) ?? '',
      );
      if (length != null && length > _maximumResponseBytes) {
        token.cancel();
        throw const MetadataProviderException(
          'The metadata response is too large.',
        );
      }
      final body = response.data;
      if (body == null) {
        throw const MetadataProviderException(
          'The metadata response is empty.',
        );
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in body.stream) {
        if (bytes.length + chunk.length > _maximumResponseBytes) {
          token.cancel();
          throw const MetadataProviderException(
            'The metadata response is too large.',
          );
        }
        bytes.add(chunk);
      }
      try {
        return utf8.decode(bytes.takeBytes());
      } on FormatException {
        throw const MetadataProviderException(
          'The metadata response is not valid text.',
        );
      }
    } on DioException catch (error) {
      final cause = error.error;
      if (cause is MetadataProviderException &&
          cause.message ==
              'Metadata requests require an HTTP proxy with a host and port.') {
        throw const MetadataProviderException(
          'Metadata requests require an HTTP proxy with a host and port.',
        );
      }
      throw MetadataProviderException(switch (error.type) {
        DioExceptionType.connectionTimeout ||
        DioExceptionType.sendTimeout ||
        DioExceptionType.receiveTimeout => 'The metadata request timed out.',
        _ => 'Unable to connect to the metadata source.',
      }, statusCode: error.response?.statusCode);
    }
  }

  Future<MetadataResult> _fetchEh(MetadataReference reference) async {
    final text = await _requestText(
      ehApiUri,
      method: 'POST',
      data: {
        'method': 'gdata',
        'gidlist': [
          [int.parse(reference.id), reference.token],
        ],
        'namespace': 1,
      },
    );
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      throw const MetadataProviderException(
        'Invalid E-Hentai metadata response.',
      );
    }
    if (decoded is! Map || decoded['gmetadata'] is! List) {
      throw const MetadataProviderException(
        'Invalid E-Hentai metadata response.',
      );
    }
    final entries = decoded['gmetadata'] as List;
    if (entries.length != 1 || entries.single is! Map) {
      throw const MetadataProviderException(
        'Invalid E-Hentai metadata response.',
      );
    }
    final entry = entries.single as Map;
    if (entry['error'] != null) {
      throw const MetadataProviderException(
        'E-Hentai could not return this gallery. Check the link and access rights.',
      );
    }
    if (_text(entry['gid']) != reference.id ||
        _text(entry['token']).toLowerCase() != reference.token) {
      throw const MetadataProviderException(
        'E-Hentai returned a different gallery.',
      );
    }
    final title = _decodeEntities(_text(entry['title']));
    if (title.isEmpty) {
      throw const MetadataProviderException(
        'E-Hentai returned no gallery title.',
      );
    }
    final tags = <String, List<String>>{};
    final rawTags = entry['tags'];
    if (rawTags is List) {
      for (final tag in rawTags.whereType<String>()) {
        final separator = tag.indexOf(':');
        final namespace = separator < 0 ? 'other' : tag.substring(0, separator);
        final value = separator < 0 ? tag : tag.substring(separator + 1);
        _addTag(tags, namespace, _decodeEntities(value));
      }
    }
    return MetadataResult(
      reference: reference,
      title: title,
      authors: tags['artist'] ?? const [],
      tags: tags,
      coverUrl: _validatedCover(reference.provider, _text(entry['thumb'])),
      pageCount: _positiveInt(entry['filecount']),
    );
  }

  Future<MetadataResult> _fetchJm(MetadataReference reference) async {
    var text = await _requestText(
      Uri.parse(reference.sourceUrl),
      method: 'GET',
      referer: jmBaseUri.toString(),
    );
    final wrapped = _wrappedHtml.firstMatch(text);
    if (wrapped != null) {
      try {
        text = utf8.decode(
          base64.decode(wrapped[1]!.replaceAll(RegExp(r'\s'), '')),
        );
      } on FormatException {
        throw const MetadataProviderException(
          'Invalid JMComic metadata response.',
        );
      }
    }
    final document = html.parse(text);
    final id = document
        .querySelectorAll('span.number')
        .map((element) {
          return RegExp(
            r'(?:：|:)\s*JM([1-9][0-9]*)\b',
            caseSensitive: false,
          ).firstMatch(element.text)?[1];
        })
        .whereType<String>()
        .firstOrNull;
    final title = _normalizedText(
      document.querySelector('#book-name')?.text ?? '',
    );
    if (id != reference.id || title.isEmpty) {
      throw const MetadataProviderException(
        'JMComic returned an unavailable page or an unexpected comic.',
      );
    }
    final tags = <String, List<String>>{};
    final authors = _links(
      document,
      'span[itemprop="author"][data-type="author"] a',
    );
    for (final (selector, namespace) in const [
      ('span[itemprop="genre"][data-type="tags"] a', 'tags'),
      ('span[itemprop="author"][data-type="works"] a', 'series'),
      ('span[itemprop="author"][data-type="actor"] a', 'character'),
    ]) {
      for (final value in _links(document, selector)) {
        _addTag(tags, namespace, value);
      }
    }
    final description = document
        .querySelectorAll('h2')
        .map((element) {
          final match = RegExp(
            r'[叙敘]述\s*[：:]\s*([\s\S]*)',
          ).firstMatch(element.text);
          return match == null ? null : _normalizedText(match[1]!);
        })
        .whereType<String>()
        .firstOrNull;
    final count = document
        .querySelectorAll('span.pagecount')
        .map((element) {
          return RegExp(r'[:：]\s*([0-9]+)').firstMatch(element.text)?[1];
        })
        .whereType<String>()
        .firstOrNull;
    return MetadataResult(
      reference: reference,
      title: title,
      authors: authors,
      tags: tags,
      description: description ?? '',
      pageCount: _positiveInt(count),
      coverUrl: jmCoverBaseUri
          .resolve('/media/albums/${reference.id}.jpg')
          .toString(),
    );
  }

  String? _validatedCover(MetadataProviderId provider, String value) {
    if (value.isEmpty) return null;
    final uri = Uri.tryParse(value);
    return uri != null && isAllowedCoverUri(provider, uri)
        ? uri.toString()
        : null;
  }

  static String _text(Object? value) =>
      value is String || value is num ? '$value'.trim() : '';

  static String _normalizedText(String value) =>
      value.replaceAll(RegExp(r'\s+'), ' ').trim();

  static String _decodeEntities(String value) =>
      _normalizedText(html.parseFragment(value).text ?? '');

  static int? _positiveInt(Object? value) {
    final number = int.tryParse(_text(value));
    return number != null && number > 0 ? number : null;
  }

  static List<String> _links(Document document, String selector) => document
      .querySelectorAll(selector)
      .map((element) => _normalizedText(element.text))
      .where((value) => value.isNotEmpty)
      .toSet()
      .toList();

  static void _addTag(
    Map<String, List<String>> tags,
    String namespace,
    String value,
  ) {
    final key = namespace.trim();
    final normalized = value.trim();
    if (key.isEmpty || normalized.isEmpty) return;
    final values = tags.putIfAbsent(key, () => []);
    if (!values.contains(normalized)) values.add(normalized);
  }
}
