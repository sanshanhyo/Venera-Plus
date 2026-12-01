import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:venera_plus/foundation/app.dart';
import 'package:venera_plus/network/remote_storage/remote_storage.dart';

import 'cloud_home_models.dart';

class CloudHomeCachedCover {
  const CloudHomeCachedCover({
    required this.entry,
    required this.kind,
    required this.cacheKey,
    required this.contentDigest,
    this.comicEntry,
    this.fileCount,
  });

  final RemoteEntry entry;
  final RemoteEntry? comicEntry;
  final CloudHomeItemKind kind;
  final String cacheKey;
  final String contentDigest;
  final int? fileCount;
}

/// Associates a versioned shelf entry with managed thumbnail bytes. The file
/// contains an opaque cache key, so temporary signed cover URLs stay out of it.
class CloudHomeCoverCache {
  CloudHomeCoverCache({String? directoryPath}) : _directoryPath = directoryPath;

  final String? _directoryPath;
  static final _writeTails = <String, Future<void>>{};
  String get _root => _directoryPath ?? '${App.dataPath}/cloud_home_covers';

  static String entryVersion(RemoteEntry entry) => jsonEncode([
    entry.path,
    entry.isDirectory,
    entry.size,
    entry.modifiedAt,
    entry.eTag,
  ]);

  static String thumbnailKey(
    String sourceKey,
    RemoteEntry entry,
    RemoteEntry? comicEntry,
  ) =>
      'cloud-home-cover:${sha256.convert(utf8.encode(jsonEncode([sourceKey, entryVersion(entry), entryVersion(comicEntry ?? entry)])))}';

  File _file(String sourceKey, String path) {
    final scopeHash = sha256.convert(utf8.encode(sourceKey));
    final pathHash = sha256.convert(utf8.encode(path));
    return File('$_root/$scopeHash/$pathHash.json');
  }

  Future<CloudHomeCachedCover?> read(
    String sourceKey,
    RemoteEntry entry,
  ) async {
    try {
      final value = jsonDecode(
        await _file(sourceKey, entry.path).readAsString(),
      );
      if (value is! Map || value['version'] != 1) return null;
      final stored = _readEntry(value['entry']);
      if (stored == null || stored.path != entry.path) {
        return null;
      }
      final target = value['comicEntry'] == null
          ? null
          : _readEntry(value['comicEntry']);
      if (value['comicEntry'] != null &&
          (target == null ||
              !stored.isDirectory ||
              !normalizeRemoteDirectory(
                target.path,
              ).startsWith(normalizeRemoteDirectory(stored.path)))) {
        return null;
      }
      final kind = CloudHomeItemKind.values
          .where((kind) => kind.name == value['kind'])
          .firstOrNull;
      if (kind == null ||
          kind == CloudHomeItemKind.directory ||
          kind == CloudHomeItemKind.unsupported ||
          value['cacheKey'] != thumbnailKey(sourceKey, stored, target) ||
          value['contentDigest'] is! String ||
          !RegExp(
            r'^[0-9a-f]{64}$',
          ).hasMatch(value['contentDigest'] as String)) {
        return null;
      }
      return CloudHomeCachedCover(
        entry: stored,
        comicEntry: target,
        kind: kind,
        cacheKey: value['cacheKey'] as String,
        contentDigest: value['contentDigest'] as String,
        fileCount: (value['fileCount'] as num?)?.toInt(),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> write(
    String sourceKey,
    CloudHomeCachedCover value, {
    required bool Function() isCurrent,
  }) {
    final file = _file(sourceKey, value.entry.path);
    return _serialize(file.path, () async {
      if (!isCurrent()) return;
      await file.parent.create(recursive: true);
      final temporary = File('${file.path}.tmp');
      try {
        await temporary.writeAsString(
          jsonEncode({
            'version': 1,
            'entry': _entryJson(value.entry),
            if (value.comicEntry != null)
              'comicEntry': _entryJson(value.comicEntry!),
            'kind': value.kind.name,
            'cacheKey': value.cacheKey,
            'contentDigest': value.contentDigest,
            'fileCount': value.fileCount,
          }),
          flush: true,
        );
        if (isCurrent()) await temporary.rename(file.path);
      } finally {
        if (await temporary.exists()) await temporary.delete();
      }
    });
  }

  Future<void> remove(String sourceKey, String path) {
    final file = _file(sourceKey, path);
    return _serialize(file.path, () async {
      if (await file.exists()) await file.delete();
    });
  }

  Future<void> _serialize(String path, Future<void> Function() action) {
    final previous = _writeTails[path] ?? Future<void>.value();
    late final Future<void> next;
    next = previous
        .catchError((Object _) {})
        .then((_) => action())
        .whenComplete(() {
          if (identical(_writeTails[path], next)) _writeTails.remove(path);
        });
    _writeTails[path] = next;
    return next;
  }

  static Map<String, Object?> _entryJson(RemoteEntry entry) => {
    'name': entry.name,
    'path': entry.path,
    'isDirectory': entry.isDirectory,
    'size': entry.size,
    'modifiedAt': entry.modifiedAt,
    'eTag': entry.eTag,
  };

  static RemoteEntry? _readEntry(Object? value) {
    if (value is! Map ||
        value['name'] is! String ||
        value['path'] is! String ||
        value['isDirectory'] is! bool) {
      return null;
    }
    return RemoteEntry(
      name: value['name'] as String,
      path: value['path'] as String,
      isDirectory: value['isDirectory'] as bool,
      size: (value['size'] as num?)?.toInt(),
      modifiedAt: (value['modifiedAt'] as num?)?.toInt(),
      eTag: value['eTag'] as String?,
    );
  }
}
