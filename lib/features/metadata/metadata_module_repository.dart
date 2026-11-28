import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dio/dio.dart';
import 'package:path/path.dart' as path;

import 'metadata_module.dart';
import 'metadata_module_runtime.dart';

export 'metadata_module.dart';

/// Installs only a selected adapter and keeps its last verified version.
/// The index is from one configured publisher; script URLs always use a commit.
class MetadataModuleRepository implements MetadataModuleLoader {
  MetadataModuleRepository({
    required Directory directory,
    required Dio dio,
    void Function(MetadataModule)? validateModule,
  }) : _directory = directory,
       _dio = dio,
       _validateModule =
           validateModule ?? const MetadataModuleRuntime().validate;

  static const apiVersion = 1;
  static final indexUri = Uri.parse(
    'https://raw.githubusercontent.com/sanshanhyo/Venera-Plus/'
    'refs/heads/metadata-modules/metadata-modules/index.json',
  );
  static const _maximumIndexBytes = 64 * 1024;
  static const _maximumScriptBytes = 256 * 1024;
  static const _maximumCacheBytes = 2 * 1024 * 1024;
  static const _downloadFailure = MetadataModuleException(
    'Metadata module download failed. Please try again.',
  );
  static const _invalidPackage = MetadataModuleException(
    'Invalid metadata module package.',
  );
  static const _notInstalled = MetadataModuleException(
    'Please install this metadata plugin first.',
  );
  static const _moduleIds = ['ehentai', 'jmcomic'];
  static final _commitPattern = RegExp(r'^[a-f0-9]{40}$');
  static final _digestPattern = RegExp(r'^[a-f0-9]{64}$');

  final Directory _directory;
  final Dio _dio;
  final void Function(MetadataModule) _validateModule;
  final _operations = <String, Future<void>>{};
  final _pending = <String, ({bool update, Future<MetadataModule> task})>{};
  final _verified = <String, MetadataModule>{};

  @override
  Future<List<MetadataModuleCatalogItem>> catalog() async {
    try {
      final index = jsonDecode(
        await _downloadText(indexUri, _maximumIndexBytes),
      );
      if (index is! Map ||
          index['schemaVersion'] is! int ||
          index['schemaVersion'] != 1 ||
          index['modules'] is! List) {
        throw _invalidPackage;
      }
      final entries = <String, MetadataModuleCatalogItem>{};
      for (final value in index['modules'] as List) {
        final entry = _ModuleEntry.parse(value);
        if (entries.containsKey(entry.id)) throw _invalidPackage;
        entries[entry.id] = entry.toCatalogItem();
      }
      return List.unmodifiable(entries.values);
    } on MetadataModuleException {
      rethrow;
    } on FormatException {
      throw _invalidPackage;
    } catch (_) {
      throw _downloadFailure;
    }
  }

  @override
  Future<List<MetadataModule>> installed() async {
    final modules = <MetadataModule>[];
    for (final id in _moduleIds) {
      final module = await _readCached(id);
      if (module != null) modules.add(module);
    }
    return List.unmodifiable(modules);
  }

  @override
  Future<MetadataModule> install(String id) {
    _checkId(id);
    return _fetchShared(id, update: false);
  }

  /// Normal reading is local-only, including when a cache has been damaged.
  @override
  Future<MetadataModule> load(String id) async {
    _checkId(id);
    final cached = await _readCached(id);
    if (cached != null) return cached;
    throw _notInstalled;
  }

  @override
  Future<MetadataModule> update(String id) {
    _checkId(id);
    return _fetchShared(id, update: true);
  }

  @override
  Future<void> uninstall(String id) {
    _checkId(id);
    // An installation requested after this removal must run after it, rather
    // than reuse an earlier installation that is about to be removed.
    _pending.remove(id);
    return _serialize(id, () async {
      try {
        final file = _cacheFile(id);
        if (await file.exists()) await file.delete();
        _verified.remove(id);
      } catch (_) {
        throw const MetadataModuleException(
          'Metadata plugin could not be removed. Please try again.',
        );
      }
    });
  }

  Future<T> _serialize<T>(String id, Future<T> Function() operation) {
    final previous = _operations[id] ?? Future<void>.value();
    final task = previous.then((_) => operation());
    final tail = task.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _operations[id] = tail;
    unawaited(
      tail.then((_) {
        if (identical(_operations[id], tail)) _operations.remove(id);
      }),
    );
    return task;
  }

  Future<MetadataModule> _fetchShared(String id, {required bool update}) {
    final pending = _pending[id];
    if (pending != null && pending.update == update) return pending.task;
    final task = _serialize(id, () async {
      final previous = await _readCached(id);
      if (!update && previous != null) return previous;
      if (update && previous == null) throw _notInstalled;
      return _downloadAndInstall(id, previous);
    });
    _pending[id] = (update: update, task: task);
    return task.whenComplete(() {
      if (identical(_pending[id]?.task, task)) _pending.remove(id);
    });
  }

  Future<MetadataModule> _downloadAndInstall(
    String id,
    MetadataModule? previous,
  ) async {
    try {
      final entries = await catalog();
      final entry = entries.where((entry) => entry.id == id).firstOrNull;
      if (entry == null) throw _invalidPackage;
      if (entry.apiVersion != apiVersion) {
        throw const MetadataModuleException(
          'Metadata module requires a newer app version.',
        );
      }
      if (previous != null) {
        if (entry.version < previous.version ||
            (entry.version == previous.version &&
                entry.sha256 != previous.sha256)) {
          throw _invalidPackage;
        }
        if (entry.version == previous.version) return previous;
      }
      final source = await _downloadText(
        Uri.https(
          'raw.githubusercontent.com',
          '/sanshanhyo/Venera-Plus/${entry.ref}/metadata-modules/$id.js',
        ),
        _maximumScriptBytes,
      );
      if (_digest(source) != entry.sha256) throw _invalidPackage;
      final module = MetadataModule(
        id: id,
        version: entry.version,
        source: source,
        ref: entry.ref,
        sha256: entry.sha256,
      );
      _validateModule(module);
      await _writeCached(module);
      _verified[id] = module;
      return module;
    } on MetadataModuleException {
      rethrow;
    } on FormatException {
      throw _invalidPackage;
    } catch (_) {
      throw _downloadFailure;
    }
  }

  Future<String> _downloadText(Uri uri, int maximumBytes) async {
    final cancellation = CancelToken();
    return _readResponse(uri, maximumBytes, cancellation).timeout(
      const Duration(seconds: 40),
      onTimeout: () {
        cancellation.cancel();
        throw _downloadFailure;
      },
    );
  }

  Future<String> _readResponse(
    Uri uri,
    int maximumBytes,
    CancelToken cancellation,
  ) async {
    // URI construction is private and fixed to the expected GitHub publisher.
    final response = await _dio.getUri<ResponseBody>(
      uri,
      cancelToken: cancellation,
      options: Options(
        responseType: ResponseType.stream,
        followRedirects: false,
        maxRedirects: 0,
        sendTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 20),
        validateStatus: (_) => true,
        headers: const {'Accept': 'text/plain, application/json'},
      ),
    );
    final body = response.data;
    if (body == null) throw _downloadFailure;
    if (response.statusCode != 200) {
      await body.stream.listen((_) {}).cancel();
      throw _downloadFailure;
    }
    final declaredLength = int.tryParse(
      response.headers.value(Headers.contentLengthHeader) ?? '',
    );
    if (declaredLength != null && declaredLength > maximumBytes) {
      await body.stream.listen((_) {}).cancel();
      throw _invalidPackage;
    }
    final bytes = <int>[];
    await for (final chunk in body.stream.timeout(
      const Duration(seconds: 20),
    )) {
      if (bytes.length + chunk.length > maximumBytes) throw _invalidPackage;
      bytes.addAll(chunk);
    }
    if (bytes.isEmpty) throw _invalidPackage;
    return utf8.decode(bytes);
  }

  Future<MetadataModule?> _readCached(String id) async {
    MetadataModule? valid;
    try {
      final file = _cacheFile(id);
      if (!await file.exists() || await file.length() > _maximumCacheBytes) {
        return null;
      }
      final value = jsonDecode(await file.readAsString());
      final entry = _ModuleEntry.parse(value);
      if (entry.id != id || entry.apiVersion != apiVersion) return null;
      final source = (value as Map)['source'];
      if (source is! String ||
          source.isEmpty ||
          utf8.encode(source).length > _maximumScriptBytes ||
          _digest(source) != entry.sha256) {
        return null;
      }
      final verified = _verified[id];
      if (verified != null &&
          verified.version == entry.version &&
          verified.ref == entry.ref &&
          verified.sha256 == entry.sha256 &&
          verified.source == source) {
        valid = verified;
        return verified;
      }
      final module = MetadataModule(
        id: id,
        version: entry.version,
        source: source,
        ref: entry.ref,
        sha256: entry.sha256,
      );
      _validateModule(module);
      _verified[id] = module;
      valid = module;
      return module;
    } catch (_) {
      // Reinstallation is explicit; displaying existing bindings stays offline.
      return null;
    } finally {
      if (valid == null) _verified.remove(id);
    }
  }

  Future<void> _writeCached(MetadataModule module) async {
    await _directory.create(recursive: true);
    final destination = _cacheFile(module.id);
    final suffix = Random.secure().nextInt(1 << 32).toRadixString(16);
    final temporary = File('${destination.path}.$suffix.tmp');
    try {
      await temporary.writeAsString(
        jsonEncode({
          'id': module.id,
          'version': module.version,
          'apiVersion': apiVersion,
          'ref': module.ref,
          'sha256': module.sha256,
          'source': module.source,
        }),
        flush: true,
      );
      // One file contains both source and its version/digest, so a reader never
      // observes a new manifest paired with an old script after a partial update.
      await temporary.rename(destination.path);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

  File _cacheFile(String id) => File(path.join(_directory.path, '$id.json'));

  static void _checkId(String id) {
    if (id != 'ehentai' && id != 'jmcomic') throw _invalidPackage;
  }

  static String _digest(String source) =>
      crypto.sha256.convert(utf8.encode(source)).toString();
}

class _ModuleEntry {
  const _ModuleEntry({
    required this.id,
    required this.version,
    required this.apiVersion,
    required this.ref,
    required this.sha256,
  });

  factory _ModuleEntry.parse(Object? value) {
    if (value is! Map) throw MetadataModuleRepository._invalidPackage;
    final id = value['id'];
    final version = value['version'];
    final apiVersion = value['apiVersion'];
    final ref = value['ref'];
    final sha256 = value['sha256'];
    if ((id != 'ehentai' && id != 'jmcomic') ||
        version is! int ||
        version <= 0 ||
        apiVersion is! int ||
        apiVersion <= 0 ||
        ref is! String ||
        !MetadataModuleRepository._commitPattern.hasMatch(ref) ||
        sha256 is! String ||
        !MetadataModuleRepository._digestPattern.hasMatch(sha256)) {
      throw MetadataModuleRepository._invalidPackage;
    }
    return _ModuleEntry(
      id: id as String,
      version: version,
      apiVersion: apiVersion,
      ref: ref,
      sha256: sha256,
    );
  }

  final String id;
  final int version;
  final int apiVersion;
  final String ref;
  final String sha256;

  MetadataModuleCatalogItem toCatalogItem() => MetadataModuleCatalogItem(
    id: id,
    version: version,
    apiVersion: apiVersion,
    ref: ref,
    sha256: sha256,
  );
}
