import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:venera_plus/features/metadata/metadata_module.dart';

/// Test modules come from this checkout, never from a network repository.
/// Android smoke builds receive these same bytes through test-only dart-defines.
class FixtureMetadataModuleLoader implements MetadataModuleLoader {
  final loads = <String>[];
  final updates = <String>[];

  @override
  Future<MetadataModule> load(String id) async {
    loads.add(id);
    return module(id);
  }

  @override
  Future<MetadataModule> update(String id) async {
    updates.add(id);
    return module(id);
  }

  static MetadataModule module(String id) {
    final encoded = switch (id) {
      'ehentai' => const String.fromEnvironment('METADATA_TEST_EHENTAI_MODULE'),
      'jmcomic' => const String.fromEnvironment('METADATA_TEST_JMCOMIC_MODULE'),
      _ => throw ArgumentError.value(id),
    };
    final source = encoded.isNotEmpty
        ? utf8.decode(base64Decode(encoded))
        : File('metadata-modules/$id.js').readAsStringSync();
    return MetadataModule(
      id: id,
      version: 1,
      source: source,
      sha256: sha256.convert(utf8.encode(source)).toString(),
      ref: '0000000000000000000000000000000000000000',
    );
  }
}

bool metadataTestRuntimeAvailable() {
  FlutterQjs? runtime;
  try {
    runtime = FlutterQjs(timeout: 500, memoryLimit: 8 * 1024 * 1024);
    runtime.evaluate('1 + 1');
    return true;
  } catch (_) {
    if (const bool.fromEnvironment('CI_REQUIRE_QUICKJS') ||
        Platform.environment['CI_REQUIRE_QUICKJS'] == 'true') {
      rethrow;
    }
    return false;
  } finally {
    runtime?.close();
    runtime?.port.close();
  }
}

final metadataTestRuntimeSkip = metadataTestRuntimeAvailable()
    ? false
    : 'Requires the pinned QuickJS native library for metadata modules.';
