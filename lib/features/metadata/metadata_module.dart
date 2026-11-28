/// A verified version of one metadata adapter. No account state is exposed to it.
class MetadataModule {
  const MetadataModule({
    required this.id,
    required this.version,
    required this.source,
    this.ref = '',
    this.sha256 = '',
  });

  final String id;
  final int version;
  final String source;
  final String ref;
  final String sha256;
}

/// A module listed by the publisher. Listing does not install its script.
class MetadataModuleCatalogItem {
  const MetadataModuleCatalogItem({
    required this.id,
    required this.version,
    this.apiVersion = 1,
    this.ref = '',
    this.sha256 = '',
  });

  final String id;
  final int version;
  final int apiVersion;
  final String ref;
  final String sha256;
}

abstract interface class MetadataModuleLoader {
  Future<List<MetadataModuleCatalogItem>> catalog();

  Future<List<MetadataModule>> installed();

  Future<MetadataModule> install(String id);

  Future<MetadataModule> load(String id);

  Future<MetadataModule> update(String id);

  Future<void> uninstall(String id);
}

/// Messages are fixed translation keys, never script or server output.
class MetadataModuleException implements Exception {
  const MetadataModuleException(this.message);

  final String message;

  @override
  String toString() => message;
}
