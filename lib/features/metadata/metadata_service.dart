import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as image;
import 'package:venera_plus/features/comic_source/comic_source.dart';
import 'package:venera_plus/network/images.dart';

import 'metadata_models.dart';
import 'metadata_providers.dart';
import 'metadata_store.dart';

void configureMetadataCoverLoading([MetadataService? service]) {
  ImageDownloader.configureThumbnailBytesOverride((url, cancelToken) async {
    if (!url.startsWith('$metadataCoverScheme:')) return null;
    return (service ?? MetadataService()).loadCoverKey(
      url,
      cancelToken: cancelToken,
    );
  });
}

class MetadataCoverException implements Exception {
  const MetadataCoverException(this.message);
  final String message;
  @override
  String toString() => message;
}

class MetadataService {
  MetadataService.withDependencies({
    required MetadataGateway gateway,
    required this.store,
    Dio? coverDio,
    Dio? connectionDio,
    Dio? providerDio,
    MetadataGateway Function(Uri, Uri)? gatewayFactory,
  }) : _gateway = gateway,
       _coverDio = coverDio ?? createMetadataDio(),
       _connectionDio = connectionDio,
       _providerDio = providerDio,
       _gatewayFactory = gatewayFactory;

  static MetadataService? _instance;

  /// Installs a client for integration tests using the real [MetadataStore.app].
  /// The previous client can be restored after a test; production defaults stay
  /// on the regular per-application-store constructor path.
  @visibleForTesting
  static MetadataService? installForTesting(MetadataService? service) {
    final previous = _instance;
    _instance = service;
    return previous;
  }

  factory MetadataService() {
    final store = MetadataStore.app;
    if (_instance?.store != store) {
      _instance?._coverDio.close(force: true);
      final eh = store.preference('ehApiUrl');
      final base = store.preference('jmBaseUrl');
      final cover = store.preference('jmCoverBaseUrl');
      _instance = MetadataService.withDependencies(
        gateway: MetadataProviders(
          ehApiUri: eh == null ? null : Uri.tryParse(eh),
          jmBaseUri: base == null ? null : Uri.tryParse(base),
          jmCoverBaseUri: cover == null ? null : Uri.tryParse(cover),
          picComicCredentials: _storedPicComicCredentials(store),
        ),
        store: store,
      );
    }
    return _instance!;
  }

  final MetadataStore store;
  MetadataGateway _gateway;
  final Dio _coverDio;
  final MetadataGateway Function(Uri, Uri)? _gatewayFactory;
  final Dio? _connectionDio;
  final Dio? _providerDio;
  Future<void> _writes = Future<void>.value();
  int _coverSequence = 0;

  static const maximumCoverBytes = 8 * 1024 * 1024;
  static const _maximumCoverPixels = 16 * 1024 * 1024;

  MetadataBinding? find(String sourceKey, String comicId) =>
      store.find(sourceKey, comicId);

  ComicDetails applyDetails(ComicDetails details) =>
      store.applyDetails(details);

  static PicComicCredentials _storedPicComicCredentials(MetadataStore store) =>
      PicComicCredentials(
        apiKey: store.preference('picComicApiKey') ?? '',
        signingKey: store.preference('picComicSigningKey') ?? '',
        userToken: store.preference('picComicUserToken') ?? '',
      );

  PicComicCredentials get picComicCredentials =>
      _storedPicComicCredentials(store);

  String get ehApiUrl =>
      store.preference('ehApiUrl') ??
      MetadataProviders.defaultEhApiUri.toString();

  MetadataGateway _configuredGateway(
    Uri eh,
    Uri base,
    Uri cover, {
    PicComicCredentials? picComicCredentials,
  }) =>
      _gatewayFactory?.call(base, cover) ??
      MetadataProviders(
        dio: _providerDio,
        ehApiUri: eh,
        jmBaseUri: base,
        jmCoverBaseUri: cover,
        picComicCredentials: picComicCredentials ?? this.picComicCredentials,
      );

  Future<void> configurePicComic(PicComicCredentials credentials) =>
      _serialize(() async {
        credentials.validate(allowEmpty: true);
        final gateway = _configuredGateway(
          Uri.parse(ehApiUrl),
          Uri.parse(jmBaseUrl),
          Uri.parse(jmCoverBaseUrl),
          picComicCredentials: credentials,
        );
        store.savePreferences({
          'picComicApiKey': credentials.apiKey,
          'picComicSigningKey': credentials.signingKey,
          'picComicUserToken': credentials.userToken,
        });
        _gateway = gateway;
      });

  /// Returns a token-filled draft. Only [configurePicComic] saves credentials.
  Future<PicComicCredentials> loginPicComic({
    required String account,
    required String password,
    required PicComicCredentials credentials,
  }) async {
    credentials.validateApplication();
    final dio = _connectionDio ?? createMetadataDio();
    try {
      final token = await MetadataProviders(
        dio: dio,
        picComicCredentials: credentials,
      ).loginPicComic(account: account, password: password);
      return PicComicCredentials(
        apiKey: credentials.apiKey,
        signingKey: credentials.signingKey,
        userToken: token,
      );
    } finally {
      if (_connectionDio == null) dio.close(force: true);
    }
  }

  Future<void> configureEh({String? apiUrl}) => _serialize(() async {
    final uri = MetadataProviders.normalizeEhApiUrl(apiUrl ?? '');
    final gateway = _configuredGateway(
      uri,
      Uri.parse(jmBaseUrl),
      Uri.parse(jmCoverBaseUrl),
    );
    store.savePreferences({'ehApiUrl': uri.toString()});
    _gateway = gateway;
  });

  /// Checks draft settings without saving preferences or creating a binding.
  Future<void> testConnection(
    MetadataProviderId provider, {
    String? ehApiUrl,
    String? jmBaseUrl,
    String? jmCoverBaseUrl,
    String? picComicReference,
    PicComicCredentials? picComicCredentials,
  }) async {
    if (provider == MetadataProviderId.piccomic) {
      final credentials = picComicCredentials ?? this.picComicCredentials;
      credentials.validate();
      final dio = _connectionDio ?? createMetadataDio();
      try {
        await MetadataProviders(
          dio: dio,
          picComicCredentials: credentials,
        ).testConnection(provider, picComicReference: picComicReference);
      } finally {
        if (_connectionDio == null) dio.close(force: true);
      }
      return;
    }
    final eh = MetadataProviders.normalizeEhApiUrl(ehApiUrl ?? this.ehApiUrl);
    final base = MetadataProviders.normalizeJmOrigin(
      jmBaseUrl ?? this.jmBaseUrl,
    );
    final cover = MetadataProviders.normalizeJmOrigin(
      jmCoverBaseUrl ?? this.jmCoverBaseUrl,
    );
    final dio = _connectionDio ?? createMetadataDio();
    try {
      await MetadataProviders(
        dio: dio,
        ehApiUri: eh,
        jmBaseUri: base,
        jmCoverBaseUri: cover,
      ).testConnection(provider);
    } finally {
      if (_connectionDio == null) dio.close(force: true);
    }
  }

  String get jmBaseUrl =>
      store.preference('jmBaseUrl') ??
      MetadataProviders.defaultJmBaseUri.toString();

  String get jmCoverBaseUrl =>
      store.preference('jmCoverBaseUrl') ??
      MetadataProviders.defaultJmCoverBaseUri.toString();

  Future<void> configureJm({
    required String baseUrl,
    required String coverBaseUrl,
  }) => _serialize(() async {
    final base = MetadataProviders.normalizeJmOrigin(baseUrl);
    final cover = MetadataProviders.normalizeJmOrigin(coverBaseUrl);
    final gateway = _configuredGateway(Uri.parse(ehApiUrl), base, cover);
    store.savePreferences({
      'jmBaseUrl': base.toString(),
      'jmCoverBaseUrl': cover.toString(),
    });
    _gateway = gateway;
  });

  Future<MetadataResult> fetch(String input, {MetadataProviderId? provider}) {
    final reference = _gateway.parseReference(input, provider: provider);
    return _gateway.fetch(reference);
  }

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final result = _writes.then((_) => operation());
    _writes = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<MetadataSaveResult> save({
    required String sourceKey,
    required String comicId,
    required MetadataResult result,
    required bool cacheCover,
  }) => _serialize(() async {
    if (result.title.trim().isEmpty) {
      throw const FormatException('The metadata title is empty');
    }
    final old = store.find(sourceKey, comicId);
    String? path;
    String? coverError;
    if (cacheCover && result.coverUrl?.isNotEmpty == true) {
      try {
        final bytes = await loadCover(result);
        final identity = jsonEncode([
          sourceKey,
          comicId,
          DateTime.now().microsecondsSinceEpoch,
          _coverSequence++,
        ]);
        path = '${sha256.convert(utf8.encode(identity))}.cover';
        final file = store.coverFile(path);
        await file.parent.create(recursive: true);
        final temporary = File('${file.path}.tmp');
        try {
          await temporary.writeAsBytes(bytes, flush: true);
          await temporary.rename(file.path);
        } finally {
          if (await temporary.exists()) await temporary.delete();
        }
      } catch (error) {
        if (path != null) await _deleteCover(path);
        path = null;
        coverError = error is MetadataCoverException
            ? error.message
            : 'The cover could not be cached. Metadata was saved locally.';
      }
    }
    final binding = MetadataBinding(
      sourceKey: sourceKey,
      comicId: comicId,
      result: result,
      cacheCover: cacheCover,
      coverPath: path,
      updatedAt: DateTime.now(),
    );
    try {
      store.save(binding);
    } catch (_) {
      if (path != null) await _deleteCover(path);
      rethrow;
    }
    if (old?.coverPath != null && old!.coverPath != path) {
      await _deleteCover(old.coverPath!);
    }
    return MetadataSaveResult(binding: binding, coverError: coverError);
  });

  Future<void> remove(String sourceKey, String comicId) => _serialize(() async {
    final old = store.find(sourceKey, comicId);
    store.remove(sourceKey, comicId);
    if (old?.coverPath != null) await _deleteCover(old!.coverPath!);
  });

  Future<void> _deleteCover(String path) async {
    try {
      final file = store.coverFile(path);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // A cleanup failure must not roll back a committed metadata change.
    }
  }

  Future<Uint8List> loadBindingCover(
    MetadataBinding binding, {
    CancelToken? cancelToken,
  }) async {
    _checkCoverCancellation(cancelToken);
    final path = binding.coverPath;
    if (path != null) {
      final file = store.coverFile(path);
      if (await file.exists()) {
        final bytes = await file.readAsBytes();
        _checkCoverCancellation(cancelToken);
        if (bytes.isNotEmpty && bytes.length <= maximumCoverBytes) return bytes;
      }
    }
    // This fallback remains memory-only, including when an old cache was removed.
    return loadCover(binding.result, cancelToken: cancelToken);
  }

  Future<Uint8List> loadCoverKey(String key, {CancelToken? cancelToken}) async {
    _checkCoverCancellation(cancelToken);
    final binding = store.bindingForCoverKey(key);
    if (binding == null) {
      throw const MetadataCoverException(
        'The metadata cover is no longer bound.',
      );
    }
    return loadBindingCover(binding, cancelToken: cancelToken);
  }

  static void _checkCoverCancellation(CancelToken? token) {
    if (token?.isCancelled == true) throw token!.cancelError!;
  }

  static Future<Uint8List> _readCoverBody(
    ResponseBody body,
    CancelToken? cancelToken,
  ) async {
    _checkCoverCancellation(cancelToken);
    final bytes = BytesBuilder(copy: false);
    final finished = Completer<void>();
    final subscription = body.stream.listen(
      (chunk) {
        if (finished.isCompleted) return;
        if (bytes.length + chunk.length > maximumCoverBytes) {
          finished.completeError(
            const MetadataCoverException('The cover is too large to cache.'),
          );
        } else {
          bytes.add(chunk);
        }
      },
      onError: (Object error, StackTrace stack) {
        if (!finished.isCompleted) finished.completeError(error, stack);
      },
      onDone: () {
        if (!finished.isCompleted) finished.complete();
      },
    );
    try {
      await (cancelToken == null
          ? finished.future
          : Future.any<void>([
              finished.future,
              cancelToken.whenCancel.then<void>((error) => throw error),
            ]));
      _checkCoverCancellation(cancelToken);
      return bytes.takeBytes();
    } finally {
      await subscription.cancel();
    }
  }

  /// Download a validated image without using the application's disk cache or
  /// source cookie jars. All redirect destinations are checked before requests.
  Future<Uint8List> loadCover(
    MetadataResult result, {
    CancelToken? cancelToken,
  }) async {
    _checkCoverCancellation(cancelToken);
    var uri = Uri.tryParse(result.coverUrl ?? '');
    if (uri == null) {
      throw const MetadataCoverException('No cover is available.');
    }
    final picComicCover =
        result.reference.provider == MetadataProviderId.piccomic;
    final originalUri = uri;
    try {
      for (var redirects = 0; redirects <= 3; redirects++) {
        _checkCoverCancellation(cancelToken);
        if (!_gateway.isAllowedCoverUri(result.reference.provider, uri!) ||
            (picComicCover &&
                (!MetadataProviders.isAllowedPicComicCoverUri(uri) ||
                    uri.origin != originalUri.origin))) {
          throw const MetadataCoverException(
            'The cover address is not allowed.',
          );
        }
        final response = await _coverDio.getUri<ResponseBody>(
          uri,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.stream,
            followRedirects: false,
            maxRedirects: 0,
            validateStatus: (_) => true,
            headers: picComicCover ? {'User-Agent': 'okhttp/3.8.1'} : null,
          ),
        );
        final status = response.statusCode ?? 0;
        final body = response.data;
        if (status >= 300 && status < 400) {
          await body?.stream.listen(null).cancel();
          final location = response.headers.value('location');
          if (redirects == 3 || location == null) {
            throw const MetadataCoverException(
              'The cover redirect could not be followed.',
            );
          }
          uri = uri.resolve(location);
          continue;
        }
        if (status != 200 || body == null) {
          await body?.stream.listen(null).cancel();
          throw const MetadataCoverException('The cover request failed.');
        }
        final mime = response.headers
            .value(Headers.contentTypeHeader)
            ?.split(';')
            .first
            .trim()
            .toLowerCase();
        if (!const {
          'image/jpeg',
          'image/png',
          'image/webp',
          'image/gif',
        }.contains(mime)) {
          await body.stream.listen(null).cancel();
          throw const MetadataCoverException(
            'The cover response is not a supported image.',
          );
        }
        if (body.contentLength > maximumCoverBytes) {
          await body.stream.listen(null).cancel();
          throw const MetadataCoverException(
            'The cover is too large to cache.',
          );
        }
        final buffer = await _readCoverBody(body, cancelToken);
        _checkCoverCancellation(cancelToken);
        final decoder = image.findDecoderForData(buffer);
        final info = decoder?.startDecode(buffer);
        if (info == null ||
            info.width <= 0 ||
            info.height <= 0 ||
            info.width * info.height > _maximumCoverPixels ||
            decoder!.decodeFrame(0) == null) {
          throw const MetadataCoverException(
            'The cover image could not be decoded.',
          );
        }
        _checkCoverCancellation(cancelToken);
        return buffer;
      }
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) rethrow;
      throw const MetadataCoverException('The cover could not be loaded.');
    } on MetadataCoverException {
      rethrow;
    } catch (_) {
      throw const MetadataCoverException('The cover could not be loaded.');
    }
    throw const MetadataCoverException('The cover could not be loaded.');
  }
}
