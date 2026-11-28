import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:venera_plus/foundation/app.dart';
import 'package:venera_plus/features/metadata/metadata_models.dart';

import 'metadata_module.dart';
import 'metadata_module_repository.dart';
import 'metadata_module_runtime.dart';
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
/// are requested. Site-specific requests and parsing run in downloaded modules.
/// The host keeps validation, transport and cover access under its control.
class MetadataProviders implements MetadataGateway {
  MetadataProviders({
    Dio? dio,
    Uri? ehApiUri,
    Uri? jmBaseUri,
    Uri? jmCoverBaseUri,
    MetadataModuleLoader? moduleLoader,
    MetadataModuleRuntime? moduleRuntime,
    this.requestInterval = const Duration(seconds: 2),
  }) : _dio = dio ?? createMetadataDio(),
       _moduleLoader = moduleLoader,
       _moduleRuntime = moduleRuntime ?? const MetadataModuleRuntime(),
       ehApiUri = normalizeEhApiUrl((ehApiUri ?? defaultEhApiUri).toString()),
       jmBaseUri = _origin(jmBaseUri ?? defaultJmBaseUri),
       jmCoverBaseUri = _origin(jmCoverBaseUri ?? defaultJmCoverBaseUri);

  static final defaultJmBaseUri = Uri.parse('https://18comic.vip');
  static final defaultJmCoverBaseUri = Uri.parse(
    'https://cdn-msp.jmapiproxy1.cc',
  );
  static final defaultEhApiUri = Uri.parse('https://api.e-hentai.org/api.php');
  static const _maximumResponseBytes = 4 * 1024 * 1024;
  static final _ehPath = RegExp(r'^/g/([1-9][0-9]*)/([a-fA-F0-9]{10})/?$');
  static final _jmPath = RegExp(r'^/album/([1-9][0-9]*)/?$');
  static final _jmId = RegExp(r'^(?:[jJ][mM])?([1-9][0-9]*)$');
  final Dio _dio;
  MetadataModuleLoader? _moduleLoader;
  final MetadataModuleRuntime _moduleRuntime;

  MetadataModuleLoader get _modules =>
      _moduleLoader ??= MetadataModuleRepository(
        directory: Directory('${App.dataPath}/metadata_modules'),
        dio: createMetadataDio(),
      );
  final Uri ehApiUri;
  final Uri jmBaseUri;
  final Uri jmCoverBaseUri;
  final Duration requestInterval;
  Future<void> _tail = Future<void>.value();
  DateTime? _lastRequestAt;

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
    final value = host.toLowerCase();
    return value == 'localhost' ||
        value.endsWith('.localhost') ||
        value.endsWith('.local') ||
        !value.contains('.') ||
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
    if (provider == MetadataProviderId.piccomic) {
      throw const FormatException(
        'This saved metadata source is no longer available.',
      );
    }
    final value = input.trim();
    if (provider != MetadataProviderId.ehentai) {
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
    if (provider != MetadataProviderId.jmcomic &&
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
    if (provider != MetadataProviderId.ehentai && host == jmBaseUri.host) {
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
      MetadataProviderId.piccomic => false,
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
      return await _fetchWithModule(verified);
    } finally {
      completer.complete();
    }
  }

  /// Tests the endpoint using the provider's cached or newly downloaded module.
  Future<void> testConnection(MetadataProviderId provider) async {
    final result = await _runModule(provider, operation: 'probe');
    if (result.length != 1 || result['connected'] != true) {
      throw const MetadataProviderException('Invalid metadata module package.');
    }
  }

  /// Explicit updates preserve the installed version when downloading fails.
  Future<void> updateModule(MetadataProviderId provider) async {
    _requireSupported(provider);
    try {
      await _modules.update(provider.name);
    } on MetadataModuleException catch (error) {
      throw MetadataProviderException(error.message);
    }
  }

  static void _requireSupported(MetadataProviderId provider) {
    if (!provider.isAvailable) {
      throw const MetadataProviderException(
        'This saved metadata source is no longer available.',
      );
    }
  }

  Map<String, String> _configuration(MetadataProviderId provider) =>
      provider == MetadataProviderId.ehentai
      ? {'ehApiUrl': ehApiUri.toString()}
      : {
          'jmBaseUrl': jmBaseUri.toString(),
          'jmCoverBaseUrl': jmCoverBaseUri.toString(),
        };

  Future<Map<String, dynamic>> _runModule(
    MetadataProviderId provider, {
    required String operation,
    MetadataReference? reference,
  }) async {
    _requireSupported(provider);
    try {
      final module = await _modules.load(provider.name);
      if (module.id != provider.name) {
        throw const MetadataProviderException(
          'Invalid metadata module package.',
        );
      }
      final input = <String, dynamic>{
        'operation': operation,
        'reference': reference == null
            ? null
            : {
                'id': reference.id,
                'token': reference.token,
                'sourceUrl': reference.sourceUrl,
              },
        'config': _configuration(provider),
      };
      final request = _moduleRuntime.invoke(module, 'buildRequest', input);
      _checkModuleError(request);
      _validateRequest(request, provider, reference);
      final text = await _requestText(
        Uri.parse(request['url'] as String),
        method: request['method'] as String,
        data: request['body'],
        referer: request['referer'] as String?,
      );
      final result = _moduleRuntime.invoke(module, 'parseResponse', {
        ...input,
        'text': text,
      });
      _checkModuleError(result);
      return result;
    } on MetadataModuleException catch (error) {
      throw MetadataProviderException(error.message);
    }
  }

  static const _moduleErrors = {
    'Invalid E-Hentai metadata response.',
    'E-Hentai could not return this gallery. Check the link and access rights.',
    'E-Hentai returned a different gallery.',
    'E-Hentai returned no gallery title.',
    'Invalid JMComic metadata response.',
    'JMComic returned an unavailable page or an unexpected comic.',
    'The metadata source returned an invalid website response.',
  };

  static void _checkModuleError(Map<String, dynamic> result) {
    if (!result.containsKey('error')) return;
    final error = result['error'];
    throw MetadataProviderException(
      result.length == 1 && _moduleErrors.contains(error)
          ? error as String
          : 'Invalid metadata module package.',
    );
  }

  /// A module describes one request. It cannot expand its network permissions.
  void _validateRequest(
    Map<String, dynamic> request,
    MetadataProviderId provider,
    MetadataReference? reference,
  ) {
    const keys = {'method', 'url', 'body', 'referer'};
    var valid = request.keys.every(keys.contains);
    if (provider == MetadataProviderId.ehentai) {
      valid =
          valid &&
          request['method'] == 'POST' &&
          request['url'] == ehApiUri.toString() &&
          !request.containsKey('referer');
      final body = request['body'];
      if (body is! String || body.length > 1024) {
        valid = false;
      } else {
        try {
          final decoded = jsonDecode(body);
          final galleries = decoded is Map ? decoded['gidlist'] : null;
          valid =
              valid &&
              decoded is Map &&
              decoded.length == 3 &&
              decoded['method'] == 'gdata' &&
              decoded['namespace'] == 1 &&
              galleries is List;
          if (reference == null) {
            valid = valid && galleries.isEmpty;
          } else {
            valid =
                valid &&
                galleries.length == 1 &&
                galleries.single is List &&
                (galleries.single as List).length == 2 &&
                (galleries.single as List)[0] is int &&
                (galleries.single as List)[0].toString() == reference.id &&
                (galleries.single as List)[1] == reference.token;
          }
        } on FormatException {
          valid = false;
        }
      }
    } else {
      valid =
          valid &&
          request['method'] == 'GET' &&
          request['url'] ==
              (reference?.sourceUrl ?? jmBaseUri.resolve('/').toString()) &&
          request['referer'] == jmBaseUri.toString() &&
          !request.containsKey('body');
    }
    if (!valid) {
      throw const MetadataProviderException('Invalid metadata module package.');
    }
  }

  Future<String> _requestText(
    Uri uri, {
    required String method,
    Object? data,
    String? referer,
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
      if (cause is MetadataProviderException) throw cause;
      throw MetadataProviderException(switch (error.type) {
        DioExceptionType.connectionTimeout ||
        DioExceptionType.sendTimeout ||
        DioExceptionType.receiveTimeout => 'The metadata request timed out.',
        _ => 'Unable to connect to the metadata source.',
      }, statusCode: error.response?.statusCode);
    }
  }

  Future<MetadataResult> _fetchWithModule(MetadataReference reference) async {
    final result = await _runModule(
      reference.provider,
      operation: 'fetch',
      reference: reference,
    );
    const keys = {
      'title',
      'authors',
      'tags',
      'description',
      'coverUrl',
      'pageCount',
    };
    final title = result['title'];
    final authors = result['authors'];
    final tags = result['tags'];
    final description = result['description'] ?? '';
    final cover = result['coverUrl'];
    final count = result['pageCount'];
    if (!result.keys.every(keys.contains) ||
        title is! String ||
        title.trim().isEmpty ||
        title.length > 32768 ||
        authors is! List ||
        authors.length > 512 ||
        authors.any((item) => item is! String || item.length > 32768) ||
        tags is! Map ||
        tags.length > 256 ||
        tags.entries.any(
          (entry) =>
              entry.key is! String ||
              (entry.key as String).trim().isEmpty ||
              (entry.key as String).length > 1024 ||
              entry.value is! List ||
              (entry.value as List).length > 1024 ||
              (entry.value as List).any(
                (value) => value is! String || value.length > 32768,
              ),
        ) ||
        description is! String ||
        (cover != null && cover is! String) ||
        (count != null && _positiveInt(count) == null)) {
      throw const MetadataProviderException('Invalid metadata module package.');
    }
    return MetadataResult(
      reference: reference,
      title: title,
      authors: List<String>.from(authors),
      tags: {
        for (final entry in tags.entries)
          entry.key as String: List<String>.from(entry.value as List),
      },
      description: description,
      coverUrl: _validatedCover(reference.provider, cover as String? ?? ''),
      pageCount: _positiveInt(count),
    );
  }

  String? _validatedCover(MetadataProviderId provider, String value) {
    if (value.isEmpty) return null;
    final uri = Uri.tryParse(value);
    return uri != null && isAllowedCoverUri(provider, uri)
        ? uri.toString()
        : null;
  }

  static int? _positiveInt(Object? value) {
    if (value is! int && value is! String) return null;
    final text = '$value';
    if (!RegExp(r'^[1-9][0-9]*$').hasMatch(text)) return null;
    return int.tryParse(text);
  }
}
