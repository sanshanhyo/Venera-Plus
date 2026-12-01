import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:venera_plus/features/comic_source/comic_source.dart';
import 'package:venera_plus/features/comic_storage/comic_storage.dart';
import 'package:venera_plus/features/metadata/metadata.dart';
import 'package:venera_plus/features/remote_library/remote_library.dart';
import 'package:venera_plus/foundation/appdata.dart';
import 'package:venera_plus/foundation/cache_manager.dart';
import 'package:venera_plus/network/images.dart';
import 'package:venera_plus/network/remote_storage/remote_storage.dart';

import 'cloud_home_cache.dart';
import 'cloud_home_cover_cache.dart';
import 'cloud_home_models.dart';
import 'cloud_home_source.dart';

export 'cloud_home_models.dart';
export 'cloud_home_source.dart'
    show
        homeRemoteLocationSetting,
        homeRemoteLibraryMountSetting,
        readCloudHomeMount;

const _overridesSetting = 'homeRemoteDirectoryOverrides';

@immutable
class CloudHomeImportProgress {
  const CloudHomeImportProgress({
    required this.total,
    required this.completed,
    required this.failed,
  });

  final int total;
  final int completed;
  final int failed;

  bool get isRunning => completed < total;
}

/// Direct-directory home browser. The view owns screen pagination and asks
/// [preload] for its visible and next screen, rather than recursively indexing
/// the library. Reading IDs come from the imported library, preserving legacy
/// relative IDs and the library's existing history/favourite identities.
class CloudHomeController extends ChangeNotifier {
  CloudHomeController({
    RemoteStorageAccounts? accounts,
    CloudHomeDirectoryCache? cache,
    CloudHomeCoverCache? coverCache,
    RemoteFileStore Function(String accountId)? storeFactory,
    Future<String> Function(RemoteLibrary library)? ensureSource,
    Future<String?> Function(String sourceKey, String path)? preloadComic,
  }) : _accounts = accounts ?? RemoteStorageAccounts.instance,
       _cache = cache ?? CloudHomeDirectoryCache(),
       _coverCache = coverCache ?? CloudHomeCoverCache(),
       _storeFactory = storeFactory,
       _ensureSource = ensureSource,
       _preloadComic = preloadComic {
    _metadataStore = MetadataStore.appOrNull;
    _metadataStore?.addListener(_metadataChanged);
  }

  MetadataStore? _metadataStore;

  final RemoteStorageAccounts _accounts;
  final CloudHomeDirectoryCache _cache;
  final CloudHomeCoverCache _coverCache;
  final RemoteFileStore Function(String)? _storeFactory;
  final Future<String> Function(RemoteLibrary)? _ensureSource;
  final Future<String?> Function(String, String)? _preloadComic;
  final _work = _CloudHomeWorkQueue(maxConcurrent: 2);
  // Reader inspection/cover rendering can be slow. It must never occupy the
  // directory-listing slots needed by foreground navigation.
  final _detailWork = _CloudHomeWorkQueue(maxConcurrent: 1);
  final _memory = <String, CloudHomeDirectorySnapshot>{};
  final _listings = <String, _CloudHomeListing>{};
  final _kinds = <String, CloudHomeItemKind>{};
  final _comicEntries = <String, RemoteEntry>{};
  final _counts = <String, int>{};
  final _covers = <String, String>{};
  final _originalCovers = <String, String>{};
  final _detailsReady = <String, String>{};
  final _pendingCovers = <String, ({String version, String cover})>{};
  final _invalidatedDirectories = <String>{};
  final _cachedCoverRecords = <String, CloudHomeCachedCover>{};
  final _invalidatedCovers = <String>{};

  RemoteLocation? _location;
  CloudHomeLibraryMount? _mount;
  RemoteLibrary? _mountedLibrary;
  String? _activeLibraryRoot;
  RemoteFileStore? _store;
  String _sourceKey = '';
  String _directory = '/';
  List<CloudHomeItem> _items = const [];
  bool _isLoading = false;
  bool _isRefreshing = false;
  String? _error;
  DateTime? _refreshedAt;
  bool _initialized = false;
  bool _disposed = false;
  bool _writingLocation = false;
  int _bindingGeneration = 0;
  int _navigationGeneration = 0;
  int _preloadGeneration = 0;
  int _listingEpoch = 0;
  int _metadataGeneration = 0;
  int _importGeneration = 0;
  CloudHomeImportProgress? _importProgress;
  Future<void>? _importFuture;
  String? _preloadSignature;
  Object _bindingToken = Object();
  String _accountSignature = '';
  Future<void>? _initialization;

  RemoteLocation? get location => _location;
  CloudHomeLibraryMount? get mount {
    final value = _mount;
    final library = _mountedLibrary;
    if (value?.directory != null &&
        library != null &&
        !isDirectoryInCloudHomeLibrary(library, value!.directory!)) {
      // Editing a library's roots can invalidate a saved starting directory.
      // Expose its effective library-home fallback to the settings dialog.
      return CloudHomeLibraryMount(libraryId: value.libraryId);
    }
    return value;
  }

  RemoteLibrary? get mountedLibrary => _mountedLibrary;
  List<RemoteLibrary> get libraries {
    try {
      return RemoteComicLibraryRegistry.read();
    } catch (_) {
      return const [];
    }
  }

  List<String> get rootDirectories =>
      List.unmodifiable(_mountedLibrary?.directories ?? const []);
  bool get isVirtualLibraryRoot =>
      _mountedLibrary != null && _directory.isEmpty;
  bool get isLibraryRoot => isVirtualLibraryRoot;
  String get directory => _directory;
  List<CloudHomeItem> get items => _items;
  bool get isLoading => _isLoading;
  bool get isRefreshing => _isRefreshing;
  String? get error => _error;
  DateTime? get refreshedAt => _refreshedAt;
  String get sourceKey => _sourceKey;
  String get _coverScope =>
      jsonEncode([_sourceKey, _mountedLibrary?.accountId]);
  CloudHomeImportProgress? get importProgress => _importProgress;
  bool get canGoUp =>
      _mountedLibrary != null &&
      !isVirtualLibraryRoot &&
      _directory != _navigationRoot;
  CloudHomeItemKind get directoryKind =>
      !canGoUp ? CloudHomeItemKind.directory : _kind(_directory);

  Future<void> initialize() => _initialization ??= _initialize();

  Future<void> _initialize() async {
    if (_disposed) return;
    _initialized = true;
    appdata.settings.addListener(_settingsChanged);
    _accounts.addListener(_accountsChanged);
    var value = readCloudHomeMount();
    if (value == null) {
      final legacy = readCloudHomeLocation();
      if (legacy != null) {
        final candidates = _matchingLibraries(legacy);
        if (candidates.length == 1) {
          value = CloudHomeLibraryMount(
            libraryId: candidates.single.id,
            directory: legacy.directory,
          );
          await _writeMount(
            value,
            overrides: _legacyOverridesFor(legacy, candidates.single),
          );
        }
      }
    }
    await _applyBinding(value);
  }

  /// Compatibility for callers holding an old location. A location can only
  /// mount a uniquely matching imported library; it never creates a source.
  Future<void> bind(RemoteLocation value) async {
    value = value.normalized();
    final candidates = _matchingLibraries(value);
    if (candidates.length != 1) {
      throw ArgumentError('Select an imported comic library');
    }
    await bindLibrary(candidates.single.id, directory: value.directory);
  }

  List<RemoteLibrary> _matchingLibraries(RemoteLocation location) => [
    for (final library in libraries)
      if (library.accountId == location.accountId &&
          isDirectoryInCloudHomeLibrary(library, location.directory))
        library,
  ];

  RemoteLibrary? _findLibrary(String? id) {
    for (final library in libraries) {
      if (library.id == id) return library;
    }
    return null;
  }

  Future<void> bindLibrary(String libraryId, {String? directory}) async {
    final library = _findLibrary(libraryId);
    if (library == null) {
      throw ArgumentError('Comic library is unavailable');
    }
    final normalized = directory == null
        ? null
        : normalizeRemoteDirectory(directory);
    if (normalized != null &&
        !isDirectoryInCloudHomeLibrary(library, normalized)) {
      throw ArgumentError('Directory is outside the imported comic library');
    }
    final value = CloudHomeLibraryMount(
      libraryId: libraryId,
      directory: normalized,
    );
    await _writeMount(value);
    await _applyBinding(value, cacheCovers: true);
  }

  Future<void> setCurrentDirectoryAsHome() async {
    if (_mountedLibrary == null || isVirtualLibraryRoot) return;
    await bindLibrary(_mountedLibrary!.id, directory: _directory);
  }

  Map<String, dynamic>? _legacyOverridesFor(
    RemoteLocation location,
    RemoteLibrary library,
  ) {
    final raw = appdata.settings[_overridesSetting];
    if (raw is! Map) return null;
    final previous = raw[cloudHomeLibrary(location).sourceKey];
    if (previous is! Map) return null;
    final migrated = <String, dynamic>{};
    for (final entry in previous.entries) {
      if (entry.key is! String ||
          !CloudHomeDirectoryOverride.values.any(
            (value) => value.name == entry.value,
          )) {
        continue;
      }
      try {
        final path = normalizeRemoteDirectory(entry.key as String);
        if (isDirectoryInCloudHomeLibrary(library, path)) {
          migrated[path] = entry.value;
        }
      } on FormatException {
        // Invalid legacy paths must not escape the newly mounted library.
      }
    }
    if (migrated.isEmpty) return null;
    final existing = raw[library.sourceKey];
    return {
      for (final entry in raw.entries) '${entry.key}': entry.value,
      library.sourceKey: {
        ...migrated,
        if (existing is Map)
          for (final entry in existing.entries) '${entry.key}': entry.value,
      },
    };
  }

  Future<void> _writeMount(
    CloudHomeLibraryMount? value, {
    Map<String, dynamic>? overrides,
  }) async {
    _writingLocation = true;
    try {
      appdata.settings[homeRemoteLibraryMountSetting] = value?.toJson();
      // Stop the previous account/folder binding from being re-imported.
      appdata.settings[homeRemoteLocationSetting] = null;
      if (overrides != null) appdata.settings[_overridesSetting] = overrides;
      await appdata.saveData();
    } finally {
      _writingLocation = false;
    }
  }

  Future<void> unbind() async {
    await _writeMount(null);
    await _applyBinding(null);
  }

  void _settingsChanged() {
    if (_disposed || _writingLocation) return;
    final value = readCloudHomeMount();
    if (_mountKey(value) != _mountKey(_mount) ||
        _currentConfigurationSignature(value) != _accountSignature) {
      unawaited(
        _applyBinding(value, preserveDirectory: true, cacheCovers: true),
      );
    } else {
      _rebuildItems();
      // An unmounted settings dialog also needs to see newly imported libraries.
      _notify();
    }
  }

  void _accountsChanged() {
    if (_disposed || _mount == null) return;
    final signature = _currentConfigurationSignature(_mount);
    if (signature != _accountSignature) {
      unawaited(
        _applyBinding(_mount, preserveDirectory: true, cacheCovers: true),
      );
    }
  }

  String _currentConfigurationSignature(CloudHomeLibraryMount? mount) {
    final library = _findLibrary(mount?.libraryId);
    final account = library == null
        ? null
        : _accounts.account(library.accountId);
    return jsonEncode([
      library?.toJson(),
      if (account != null)
        [
          account.id,
          account.backend.name,
          account.driver,
          account.authorization,
        ],
    ]);
  }

  static String _mountKey(CloudHomeLibraryMount? value) =>
      value == null ? '' : jsonEncode(value.normalized().toJson());

  String get _navigationRoot {
    final library = _mountedLibrary;
    if (library == null) return '';
    final selected = _mount?.directory;
    if (selected != null && isDirectoryInCloudHomeLibrary(library, selected)) {
      return selected;
    }
    return library.directories.length == 1 ? library.directories.single : '';
  }

  bool allowsDirectory(String path) {
    final library = _mountedLibrary;
    return library != null && isDirectoryInCloudHomeLibrary(library, path);
  }

  String comicIdFor(String path) =>
      RemoteLibraryEngines.find(_sourceKey)?.comicIdForPath(path) ?? path;

  Future<List<RemoteEntry>> listLibraryDirectories(
    String libraryId, {
    String? directory,
  }) async {
    final library = _findLibrary(libraryId);
    if (library == null) throw ArgumentError('Comic library is unavailable');
    if (directory == null) return _rootEntries(library);
    final normalized = normalizeRemoteDirectory(directory);
    if (!isDirectoryInCloudHomeLibrary(library, normalized)) {
      throw ArgumentError('Directory is outside the imported comic library');
    }
    final store = (_storeFactory ?? _accounts.storeFor)(library.accountId);
    try {
      final entries = _directEntries(normalized, await store.list(normalized));
      return List.unmodifiable(
        entries.where(
          (entry) => entry.isDirectory && isVisibleCloudHomeEntry(entry),
        ),
      );
    } finally {
      await _releaseStore(store);
    }
  }

  static List<RemoteEntry> _rootEntries(RemoteLibrary library) => [
    for (final root in library.directories)
      RemoteEntry(
        name: root == '/'
            ? library.name
            : root.split('/').where((part) => part.isNotEmpty).last,
        path: root,
        isDirectory: true,
      ),
  ];

  Future<void> _applyBinding(
    CloudHomeLibraryMount? value, {
    bool preserveDirectory = false,
    bool cacheCovers = false,
  }) async {
    if (_disposed) return;
    final previousDirectory = _directory;
    final previousMount = _mount;
    final previousSourceKey = _sourceKey;
    final previousLibraryRoot = _activeLibraryRoot;
    final generation = ++_bindingGeneration;
    _cancelImport();
    _bindingToken = Object();
    _navigationGeneration++;
    _preloadGeneration++;
    _preloadSignature = null;
    _work.discardObsolete();
    _detailWork.discardObsolete();
    final oldStore = _store;
    _store = null;
    if (oldStore != null) {
      unawaited(_releaseStore(oldStore));
    }
    _mount = value?.normalized();
    _mountedLibrary = _findLibrary(_mount?.libraryId);
    _activeLibraryRoot = null;
    _directory = _navigationRoot;
    if (preserveDirectory &&
        _mountKey(previousMount) == _mountKey(_mount) &&
        previousSourceKey == _mountedLibrary?.sourceKey &&
        previousDirectory.isNotEmpty &&
        _isWithinRoot(previousDirectory)) {
      _directory = previousDirectory;
      if (_navigationRoot.isEmpty) {
        _activeLibraryRoot =
            previousLibraryRoot != null &&
                rootDirectories.contains(previousLibraryRoot) &&
                previousDirectory.startsWith(previousLibraryRoot)
            ? previousLibraryRoot
            : _libraryRootFor(previousDirectory);
      }
    }
    _location = _mountedLibrary == null
        ? null
        : RemoteLocation(
            accountId: _mountedLibrary!.accountId,
            directory: _navigationRoot.isEmpty ? '/' : _navigationRoot,
          );
    _sourceKey = _mountedLibrary?.sourceKey ?? '';
    _items = const [];
    _memory.clear();
    _listings.clear();
    _kinds.clear();
    _comicEntries.clear();
    _counts.clear();
    _covers.clear();
    _originalCovers.clear();
    _detailsReady.clear();
    _pendingCovers.clear();
    _invalidatedDirectories.clear();
    _cachedCoverRecords.clear();
    _invalidatedCovers.clear();
    _error = _mount != null && _mountedLibrary == null
        ? 'Comic library is unavailable'
        : null;
    _refreshedAt = null;
    _isLoading = _mountedLibrary != null;
    _isRefreshing = false;
    _accountSignature = _currentConfigurationSignature(_mount);
    _notify();
    if (_location == null) return;
    try {
      final library = _mountedLibrary!;
      _store = (_storeFactory ?? _accounts.storeFor)(library.accountId);
      final key =
          await (_ensureSource?.call(library) ??
              ensureImportedCloudHomeSource(library, accounts: _accounts));
      if (!_bindingIsCurrent(generation)) return;
      _sourceKey = key;
      if (isVirtualLibraryRoot) {
        _showLibraryRoot();
      } else {
        await _loadDirectory(_directory);
      }
      if (cacheCovers && _initialized && _bindingIsCurrent(generation)) {
        unawaited(cacheCurrentDirectory());
      }
    } catch (error) {
      if (!_bindingIsCurrent(generation)) return;
      // Even a temporarily unavailable account/source should retain its last
      // cached directory instead of replacing the home with an empty list.
      final cached = await _cache.read(_sourceKey, _directory);
      if (!_bindingIsCurrent(generation)) return;
      if (cached != null) _showSnapshot(cached);
      _error = '$error';
      _isLoading = false;
      _isRefreshing = false;
      _notify();
    }
  }

  Future<void> openDirectory(String path) async {
    if (_location == null || _disposed) return;
    path = normalizeRemoteDirectory(path);
    if (!_isWithinRoot(path)) {
      throw ArgumentError('Directory is outside the home folder');
    }
    if (_navigationRoot.isEmpty &&
        (_activeLibraryRoot == null || !path.startsWith(_activeLibraryRoot!))) {
      _activeLibraryRoot = _libraryRootFor(path);
    }
    await _loadDirectory(path);
  }

  String _libraryRootFor(String path) {
    final candidates =
        rootDirectories
            .where((root) => path == root || path.startsWith(root))
            .toList()
          ..sort((left, right) => right.length.compareTo(left.length));
    return candidates.first;
  }

  Future<void> goUp() async {
    if (!canGoUp) return;
    if (_navigationRoot.isEmpty && _directory == _activeLibraryRoot) {
      _showLibraryRoot();
      return;
    }
    final segments = _directory.split('/')..removeWhere((item) => item.isEmpty);
    segments.removeLast();
    await openDirectory('/${segments.join('/')}/');
  }

  Future<void> refresh() async {
    if (_disposed || _location == null) return;
    final binding = _bindingGeneration;
    final navigation = _navigationGeneration;
    final coverScope = _coverScope;
    final entries = List<CloudHomeItem>.of(_items);
    _cancelImport();
    _preloadGeneration++;
    _preloadSignature = null;
    _listingEpoch++;
    for (final item in entries) {
      _invalidatedCovers.add(item.path);
      _cachedCoverRecords.remove(item.path);
      _detailsReady.remove(item.path);
      _pendingCovers.remove(item.path);
      _covers.remove(item.path);
      try {
        await _coverCache.remove(coverScope, item.path);
      } catch (_) {
        // The in-memory invalidation still forces a fresh thumbnail attempt.
      }
      if (!_bindingIsCurrent(binding) || !_navigationIsCurrent(navigation)) {
        return;
      }
    }
    for (final item in _items.where((item) => item.isDirectory)) {
      final path = normalizeRemoteDirectory(item.path);
      _invalidatedDirectories.add(path);
      _memory.remove(path);
      _kinds.remove(path);
      _comicEntries.remove(path);
      _counts.remove(path);
      _covers.remove(item.path);
      _detailsReady.remove(item.path);
      _pendingCovers.remove(item.path);
    }
    if (_store == null) {
      await _applyBinding(_mount, preserveDirectory: true);
    } else if (isVirtualLibraryRoot) {
      _showLibraryRoot();
    } else {
      await _loadDirectory(_directory);
    }
  }

  bool _isWithinRoot(String path) {
    final root = _navigationRoot;
    return allowsDirectory(path) &&
        (root.isEmpty || path == root || path.startsWith(root));
  }

  void _showLibraryRoot() {
    final library = _mountedLibrary;
    if (library == null || _disposed) return;
    _cancelImport();
    _navigationGeneration++;
    _preloadGeneration++;
    _preloadSignature = null;
    _work.discardObsolete();
    _detailWork.discardObsolete();
    _directory = '';
    _activeLibraryRoot = null;
    _items = List.unmodifiable(
      cloudHomeItems(
        _rootEntries(library),
      ).map((item) => item.copyWith(bindingToken: _bindingToken)),
    );
    _isLoading = false;
    _isRefreshing = false;
    _error = null;
    _refreshedAt = null;
    _notify();
  }

  bool _bindingIsCurrent(int generation) =>
      !_disposed && generation == _bindingGeneration;

  bool _navigationIsCurrent(int generation) =>
      !_disposed && generation == _navigationGeneration;

  Future<void> _loadDirectory(String path) async {
    _cancelImport();
    final generation = ++_navigationGeneration;
    _preloadGeneration++;
    _preloadSignature = null;
    _work.discardObsolete();
    _detailWork.discardObsolete();
    _detailsReady.clear();
    _pendingCovers.clear();
    final sameDirectory = path == _directory;
    _directory = path;
    if (!sameDirectory) _items = const [];
    _error = null;
    _isLoading = _items.isEmpty;
    _isRefreshing = true;
    _refreshedAt = sameDirectory ? _refreshedAt : null;
    _notify();
    final cached = _memory[path] ?? await _cache.read(_sourceKey, path);
    if (!_navigationIsCurrent(generation)) return;
    if (cached != null) {
      _memory[path] = cached;
      _showSnapshot(cached);
      _isLoading = false;
      _notify();
    }
    try {
      final snapshot = await _list(path, foreground: true, refresh: true);
      if (!_navigationIsCurrent(generation)) return;
      _rememberKind(path, snapshot.entries);
      _showSnapshot(snapshot);
    } catch (error) {
      if (!_navigationIsCurrent(generation)) return;
      _error = '$error';
    } finally {
      if (_navigationIsCurrent(generation)) {
        _isLoading = false;
        _isRefreshing = false;
        _notify();
      }
    }
  }

  void _showSnapshot(CloudHomeDirectorySnapshot snapshot) {
    final previousEntries = {for (final item in _items) item.path: item.entry};
    for (final entry in snapshot.entries) {
      final cached = _cachedCoverRecords[entry.path];
      final previous = previousEntries[entry.path];
      if ((cached != null &&
              _entryVersion(cached.entry) != _entryVersion(entry)) ||
          (previous != null &&
              _entryVersion(previous) != _entryVersion(entry))) {
        _invalidatedCovers.add(entry.path);
        _cachedCoverRecords.remove(entry.path);
        _detailsReady.remove(entry.path);
        _pendingCovers.remove(entry.path);
        _covers.remove(entry.path);
      }
    }
    final previousDirectories = {
      for (final item in _items)
        if (item.isDirectory) item.path: item.entry,
    };
    for (final entry in snapshot.entries.where((entry) => entry.isDirectory)) {
      final previous = previousDirectories[entry.path];
      if (previous == null || _entryVersion(previous) == _entryVersion(entry)) {
        continue;
      }
      final path = normalizeRemoteDirectory(entry.path);
      _invalidatedDirectories.add(path);
      _listings.remove(path);
      _memory.remove(path);
      _kinds.remove(path);
      _comicEntries.remove(path);
      _counts.remove(path);
      _detailsReady.remove(entry.path);
      _pendingCovers.remove(entry.path);
    }
    _rememberKind(_directory, snapshot.entries);
    _refreshedAt = snapshot.at;
    _items = _decorate(snapshot.entries);
  }

  List<CloudHomeItem> _decorate(Iterable<RemoteEntry> entries) =>
      List.unmodifiable(
        cloudHomeItems(entries).map((item) {
          final comicEntry = item.isDirectory
              ? _comicEntryFor(item.path)
              : null;
          final binding = _metadataStore?.find(
            _sourceKey,
            comicIdFor(comicEntry?.path ?? item.path),
          );
          final cachedCover = _covers[item.path];
          return item.copyWith(
            kind: item.isDirectory ? _kind(item.path) : item.kind,
            fileCount: _counts[normalizeRemoteDirectory(item.path)],
            bindingToken: _bindingToken,
            comicEntry: comicEntry,
            displayName: binding?.result.title,
            cover: binding == null
                ? (cachedCover?.startsWith('$metadataCoverScheme:') == true
                      ? _originalCovers[item.path]
                      : cachedCover)
                : _metadataStore?.coverKey(binding) ?? cachedCover,
          );
        }),
      );

  void _metadataChanged() {
    if (_disposed) return;
    _metadataGeneration++;
    _detailsReady.clear();
    _pendingCovers.clear();
    _preloadSignature = null;
    _detailWork.discardObsolete();
    _rebuildItems();
  }

  void _rebuildItems() {
    final snapshot = _memory[_directory];
    if (snapshot == null) return;
    final updated = _decorate(snapshot.entries);
    final changed =
        updated.length != _items.length ||
        Iterable<int>.generate(updated.length).any(
          (index) =>
              updated[index].kind != _items[index].kind ||
              updated[index].name != _items[index].name ||
              updated[index].cover != _items[index].cover ||
              updated[index].comicPath != _items[index].comicPath ||
              (updated[index].comicEntry != null &&
                  _entryVersion(updated[index].comicEntry!) !=
                      _entryVersion(
                        _items[index].comicEntry ?? _items[index].entry,
                      )) ||
              updated[index].fileCount != _items[index].fileCount,
        );
    if (changed) {
      _items = updated;
      _notify();
    }
  }

  CloudHomeDirectoryOverride directoryOverride(String path) {
    final raw = appdata.settings[_overridesSetting];
    if (raw is! Map) return CloudHomeDirectoryOverride.automatic;
    final scope = raw[_sourceKey];
    final value = scope is Map ? scope[normalizeRemoteDirectory(path)] : null;
    return CloudHomeDirectoryOverride.values.firstWhere(
      (item) => item.name == value,
      orElse: () => CloudHomeDirectoryOverride.automatic,
    );
  }

  Future<void> setDirectoryOverride(
    String path,
    CloudHomeDirectoryOverride override,
  ) async {
    path = normalizeRemoteDirectory(path);
    if (!_isWithinRoot(path) || _isNavigationRoot(path)) return;
    final binding = _bindingGeneration;
    final sourceKey = _sourceKey;
    if (override == CloudHomeDirectoryOverride.comic) {
      CloudHomeDirectorySnapshot snapshot;
      try {
        snapshot = _memory[path] ?? await _list(path);
      } catch (_) {
        if (!_bindingIsCurrent(binding)) return;
        rethrow;
      }
      if (!_bindingIsCurrent(binding)) return;
      if (classifyCloudHomeDirectory(snapshot.entries, override: override) ==
          CloudHomeItemKind.directory) {
        throw const CloudHomeUnsupportedComicFolder();
      }
    }
    final raw = appdata.settings[_overridesSetting];
    final all = <String, dynamic>{
      if (raw is Map)
        for (final entry in raw.entries) '${entry.key}': entry.value,
    };
    final previous = all[sourceKey];
    final scope = <String, dynamic>{
      if (previous is Map)
        for (final entry in previous.entries) '${entry.key}': entry.value,
    };
    if (override == CloudHomeDirectoryOverride.automatic) {
      scope.remove(path);
    } else {
      scope[path] = override.name;
    }
    all[sourceKey] = scope;
    appdata.settings[_overridesSetting] = all;
    await appdata.saveData();
    _rebuildItems();
    _notify();
  }

  CloudHomeItemKind _kind(String path) {
    path = normalizeRemoteDirectory(path);
    if (_isNavigationRoot(path)) return CloudHomeItemKind.directory;
    final override = directoryOverride(path);
    if (override == CloudHomeDirectoryOverride.folder) {
      return CloudHomeItemKind.directory;
    }
    final snapshot = _memory[path];
    if (snapshot != null && override == CloudHomeDirectoryOverride.comic) {
      if (_comicEntries.containsKey(path)) {
        return _kinds[path] ?? CloudHomeItemKind.directory;
      }
      if (_kinds[path] == CloudHomeItemKind.imageComic) {
        return CloudHomeItemKind.imageComic;
      }
      return classifyCloudHomeDirectory(snapshot.entries, override: override);
    }
    if (override == CloudHomeDirectoryOverride.comic) {
      // Legacy overrides were file-browser labels. Do not make an unverified
      // mixed directory readable under the new chapter-collection semantics.
      return _kinds[path] ?? CloudHomeItemKind.directory;
    }
    return _kinds[path] ?? CloudHomeItemKind.directory;
  }

  bool _isNavigationRoot(String path) =>
      path == _navigationRoot ||
      (_navigationRoot.isEmpty &&
          (_activeLibraryRoot == null
              ? rootDirectories.contains(path)
              : path == _activeLibraryRoot));

  RemoteEntry? _comicEntryFor(String path) {
    path = normalizeRemoteDirectory(path);
    if (_isNavigationRoot(path) ||
        directoryOverride(path) == CloudHomeDirectoryOverride.folder) {
      return null;
    }
    return _comicEntries[path];
  }

  void _rememberKind(String path, List<RemoteEntry> entries) {
    path = normalizeRemoteDirectory(path);
    _kinds[path] = classifyCloudHomeDirectory(entries);
    _comicEntries.remove(path);
    if (_kinds[path] == CloudHomeItemKind.comicFile) {
      final comic = singleCloudHomeComicEntry(entries);
      if (comic != null) _comicEntries[path] = comic;
    }
    _counts[path] = entries
        .where(isVisibleCloudHomeEntry)
        .where(
          (entry) =>
              !entry.isDirectory &&
              (isCloudHomeComicFile(entry.name) ||
                  isComicImageFileName(entry.name)),
        )
        .length;
  }

  /// Warm at most two screens (up to 64 entries), with two directory requests
  /// and one low-priority detail/cover operation. Obsolete work is dropped on
  /// navigation; in-flight work
  /// may fill its old cache but is never published into the new directory.
  Future<void> preload({required int start, required int count}) async {
    if (_disposed || _location == null || _isLoading || count <= 0) return;
    final first = start.clamp(0, _items.length);
    final end = (first + count.clamp(0, 64)).clamp(first, _items.length);
    final targets = _items.sublist(first, end);
    final signature = jsonEncode([
      _navigationGeneration,
      first,
      end,
      for (final item in targets) _entryVersion(item.entry),
    ]);
    if (_preloadSignature == signature) return;
    _preloadSignature = signature;
    final preloadGeneration = ++_preloadGeneration;
    _work.discardObsolete();
    _detailWork.discardObsolete();
    final bindingGeneration = _bindingGeneration;
    final navigationGeneration = _navigationGeneration;
    bool current() =>
        _bindingIsCurrent(bindingGeneration) &&
        _navigationIsCurrent(navigationGeneration) &&
        preloadGeneration == _preloadGeneration;
    final imageProbeBudget = _CloudHomeProbeBudget(32);
    final completed = await Future.wait([
      for (final item in targets)
        _preloadItem(item, current, imageProbeBudget, visible: true).then(
          (_) {
            if (_bindingIsCurrent(bindingGeneration) &&
                _navigationIsCurrent(navigationGeneration)) {
              _rebuildItems();
            }
            return true;
          },
          onError: (Object _, StackTrace _) {
            if (_bindingIsCurrent(bindingGeneration) &&
                _navigationIsCurrent(navigationGeneration)) {
              _rebuildItems();
            }
            return false;
          },
        ),
    ]);
    if (current()) {
      // A later visibility/refresh event may retry this window. Publishing a
      // cover or metadata update never starts an automatic retry loop.
      if (completed.contains(false)) _preloadSignature = null;
      _rebuildItems();
    }
  }

  /// Caches the direct shelf entries after a mount/import. The producer keeps
  /// only one entry in flight, leaving foreground directory and visible-window
  /// work free to use the existing queues. It never recursively indexes folders.
  Future<void> cacheCurrentDirectory() {
    if (_disposed || _location == null || _isLoading || isVirtualLibraryRoot) {
      return Future.value();
    }
    final active = _importFuture;
    if (active != null) return active;
    final targets = List<CloudHomeItem>.of(
      _items.where((item) => item.isDirectory || item.isReadable),
    );
    final generation = ++_importGeneration;
    final binding = _bindingGeneration;
    final navigation = _navigationGeneration;
    final completion = Completer<void>();
    _importFuture = completion.future;
    _importProgress = CloudHomeImportProgress(
      total: targets.length,
      completed: 0,
      failed: 0,
    );
    bool current() =>
        generation == _importGeneration &&
        _bindingIsCurrent(binding) &&
        _navigationIsCurrent(navigation);
    _notify();
    unawaited(() async {
      var completed = 0;
      var failed = 0;
      try {
        for (final item in targets) {
          if (!current()) break;
          try {
            await _preloadItem(item, current, _CloudHomeProbeBudget(32));
          } catch (_) {
            if (current()) failed++;
          }
          if (!current()) break;
          completed++;
          _rebuildItems();
          _importProgress = CloudHomeImportProgress(
            total: targets.length,
            completed: completed,
            failed: failed,
          );
          _notify();
        }
      } finally {
        if (generation == _importGeneration) _importFuture = null;
        completion.complete();
      }
    }());
    return completion.future;
  }

  void _cancelImport() {
    _importGeneration++;
    _importFuture = null;
    _importProgress = null;
  }

  /// Resolves a tapped directory before navigation without waiting for covers
  /// or for the remainder of a background prefetch batch.
  Future<CloudHomeItem?> resolveItemForOpen(CloudHomeItem item) async {
    if (_disposed ||
        _location == null ||
        !identical(item.bindingToken, _bindingToken) ||
        !_items.any((current) => current.path == item.path)) {
      return null;
    }
    try {
      if (!_isWithinRoot(item.path)) return null;
    } on FormatException {
      return null;
    }
    if (!item.isDirectory || _isNavigationRoot(item.path)) return item;
    final binding = _bindingGeneration;
    final navigation = _navigationGeneration;
    final version = _entryVersion(item.entry);
    bool current() =>
        _bindingIsCurrent(binding) &&
        _navigationIsCurrent(navigation) &&
        _items.any(
          (candidate) =>
              candidate.path == item.path &&
              _entryVersion(candidate.entry) == version,
        );
    if (!current()) return null;
    try {
      await _resolveDirectory(
        item.path,
        current,
        _CloudHomeProbeBudget(32),
        foreground: true,
      );
    } on _CloudHomeObsolete {
      return null;
    }
    if (!current()) return null;
    _rebuildItems();
    return _decorate([item.entry]).single;
  }

  Future<void> _resolveDirectory(
    String path,
    bool Function() current,
    _CloudHomeProbeBudget imageProbeBudget, {
    bool foreground = false,
    bool refresh = false,
  }) async {
    final refreshListing =
        refresh ||
        _invalidatedDirectories.contains(normalizeRemoteDirectory(path));
    final snapshot = await _list(
      path,
      foreground: foreground,
      refresh: refreshListing,
      isCurrent: current,
    );
    if (!current()) return;
    _rememberKind(path, snapshot.entries);
    if (_isNavigationRoot(path)) return;
    final children = snapshot.entries.where(isVisibleCloudHomeEntry).toList();
    final directories = children.where((entry) => entry.isDirectory).toList();
    if (_kind(path) == CloudHomeItemKind.directory &&
        directoryOverride(path) == CloudHomeDirectoryOverride.automatic &&
        directories.isNotEmpty &&
        directories.length <= 16 &&
        children.every(
          (entry) => entry.isDirectory || isComicImageFileName(entry.name),
        ) &&
        directories.every(
          (entry) => RemoteLibrarySource.isChapterDirectoryName(entry.name),
        ) &&
        imageProbeBudget.take(directories.length)) {
      var allImageFolders = true;
      for (final child in directories) {
        final childSnapshot = await _list(
          child.path,
          foreground: foreground,
          refresh: refreshListing,
          isCurrent: current,
        );
        if (!current()) return;
        final contents = childSnapshot.entries.where(isVisibleCloudHomeEntry);
        if (contents.isEmpty ||
            contents.any(
              (entry) => entry.isDirectory || !isComicImageFileName(entry.name),
            )) {
          allImageFolders = false;
          break;
        }
      }
      if (allImageFolders) {
        _kinds[normalizeRemoteDirectory(path)] = CloudHomeItemKind.imageComic;
      }
    }
    if (_kind(path) != CloudHomeItemKind.directory ||
        directoryOverride(path) != CloudHomeDirectoryOverride.automatic ||
        children.length != 1 ||
        directories.length != 1 ||
        !imageProbeBudget.take(1)) {
      return;
    }
    final child = directories.single;
    await _resolveDirectory(
      child.path,
      current,
      imageProbeBudget,
      foreground: foreground,
      refresh: refreshListing,
    );
    if (!current()) return;
    final childKind = _kind(child.path);
    if (childKind == CloudHomeItemKind.directory ||
        childKind == CloudHomeItemKind.unsupported) {
      return;
    }
    final normalized = normalizeRemoteDirectory(path);
    _kinds[normalized] = childKind;
    _comicEntries[normalized] = _comicEntryFor(child.path) ?? child;
    _counts[normalized] = _counts[normalizeRemoteDirectory(child.path)] ?? 1;
  }

  static String _entryVersion(RemoteEntry entry) => jsonEncode([
    entry.path,
    entry.isDirectory,
    entry.size,
    entry.modifiedAt,
    entry.eTag,
  ]);

  Future<bool> _restoreCachedCover(
    CloudHomeItem item,
    bool Function() current,
  ) async {
    if (_invalidatedCovers.contains(item.path)) return false;
    final scope = _coverScope;
    if (item.isDirectory &&
        (_isNavigationRoot(item.path) ||
            directoryOverride(item.path) ==
                CloudHomeDirectoryOverride.folder)) {
      return false;
    }
    final record =
        _cachedCoverRecords[item.path] ??
        await _coverCache.read(scope, item.entry);
    if (!current() || record == null) return false;
    if (_entryVersion(record.entry) != _entryVersion(item.entry)) {
      _invalidatedCovers.add(item.path);
      return false;
    }
    final resolved = _comicEntryFor(item.path);
    if (resolved != null &&
        _entryVersion(resolved) !=
            _entryVersion(record.comicEntry ?? record.entry)) {
      _invalidatedCovers.add(item.path);
      return false;
    }
    if (item.isDirectory &&
        _kinds.containsKey(normalizeRemoteDirectory(item.path)) &&
        _kind(item.path) != record.kind) {
      _invalidatedCovers.add(item.path);
      return false;
    }
    _cachedCoverRecords[item.path] = record;
    if (item.isDirectory) {
      final path = normalizeRemoteDirectory(item.path);
      _kinds[path] = record.kind;
      if (record.comicEntry != null) _comicEntries[path] = record.comicEntry!;
      if (record.fileCount != null) _counts[path] = record.fileCount!;
    }
    final target = record.comicEntry ?? item.entry;
    final metadata = _metadataStore?.find(_sourceKey, comicIdFor(target.path));
    if (metadata != null && _metadataStore?.coverKey(metadata) != null) {
      return false;
    }
    final file = await CacheManager().findCache(record.cacheKey);
    if (!current()) return false;
    Uint8List? bytes;
    if (file != null) {
      try {
        bytes = await file.readAsBytes();
      } catch (_) {
        // Cache eviction can race a lookup and should allow a normal reload.
      }
    }
    if (!current()) return false;
    if (bytes == null ||
        sha256.convert(bytes).toString() != record.contentDigest) {
      await CacheManager().delete(record.cacheKey);
      await _coverCache.remove(scope, item.path);
      if (!current()) return false;
      _cachedCoverRecords.remove(item.path);
      _detailsReady.remove(item.path);
      if (_covers[item.path]?.startsWith('file://') == true) {
        _covers.remove(item.path);
      }
      return false;
    }
    _covers[item.path] = 'file://${file!.path}';
    _detailsReady[item.path] = jsonEncode([
      _entryVersion(item.entry),
      _entryVersion(target),
    ]);
    return true;
  }

  Future<void> _cacheCoverBytes(
    CloudHomeItem item,
    RemoteEntry target,
    String cover,
    Uint8List bytes,
    String? sourceCacheKey,
    bool Function() current,
  ) async {
    ui.Codec? codec;
    try {
      codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 512,
        allowUpscaling: false,
      );
      final frame = await codec.getNextFrame();
      frame.image.dispose();
    } catch (_) {
      if (sourceCacheKey != null) await CacheManager().delete(sourceCacheKey);
      rethrow;
    } finally {
      codec?.dispose();
    }
    if (!current()) return;
    if (cover.startsWith('$metadataCoverScheme:')) return;
    final scope = _coverScope;
    final key = CloudHomeCoverCache.thumbnailKey(
      scope,
      item.entry,
      target.path == item.path ? null : target,
    );
    await CacheManager().writeCache(key, bytes);
    if (!current()) return;
    final record = CloudHomeCachedCover(
      entry: item.entry,
      comicEntry: target.path == item.path ? null : target,
      kind: item.isDirectory ? _kind(item.path) : item.kind,
      cacheKey: key,
      contentDigest: sha256.convert(bytes).toString(),
      fileCount: _counts[normalizeRemoteDirectory(item.path)],
    );
    await _coverCache.write(scope, record, isCurrent: current);
    if (current()) {
      _cachedCoverRecords[item.path] = record;
      _invalidatedCovers.remove(item.path);
    }
  }

  Future<void> _preloadItem(
    CloudHomeItem item,
    bool Function() current,
    _CloudHomeProbeBudget imageProbeBudget, {
    bool visible = false,
  }) async {
    if (!current()) return;
    var file = item.entry;
    final shelfVersion = _entryVersion(file);
    final binding = _bindingGeneration;
    final navigation = _navigationGeneration;
    final metadata = _metadataGeneration;
    final listingEpoch = _listingEpoch;
    bool valid() =>
        _bindingIsCurrent(binding) &&
        _navigationIsCurrent(navigation) &&
        metadata == _metadataGeneration &&
        listingEpoch == _listingEpoch &&
        _items.any(
          (candidate) =>
              candidate.path == item.path &&
              _entryVersion(candidate.entry) == shelfVersion,
        );
    bool currentItem() => current() && valid();

    if (await _restoreCachedCover(item, currentItem)) return;
    if (!currentItem()) return;

    var readable = item.isReadable;
    if (item.isDirectory) {
      await _resolveDirectory(item.path, currentItem, imageProbeBudget);
      readable = const {
        CloudHomeItemKind.comicFile,
        CloudHomeItemKind.imageComic,
        CloudHomeItemKind.pdfCollection,
      }.contains(_kind(item.path));
      file = _comicEntryFor(item.path) ?? file;
    }
    if (!currentItem()) return;
    if (!readable) {
      // A successfully reclassified ordinary folder has no comic cover.
      _detailsReady.remove(item.path);
      _pendingCovers.remove(item.path);
      _covers.remove(item.path);
      return;
    }
    final version = jsonEncode([shelfVersion, _entryVersion(file)]);
    if (_detailsReady[item.path] == version) return;
    final key = _sourceKey;
    await _detailWork.run<void>(
      () => RemoteReadContext(priority: RemoteReadPriority.preload).run(
        () async {
          // A replacement window may have queued this same entry while an
          // earlier request was still running. Reuse any result it completed.
          if (!currentItem() || _detailsReady[item.path] == version) return;
          if (_preloadComic != null) {
            final cover = await _preloadComic(key, file.path);
            if (!valid()) return;
            _detailsReady[item.path] = version;
            _pendingCovers.remove(item.path);
            if (cover?.isNotEmpty == true) {
              _covers[item.path] = cover!;
            } else {
              _covers.remove(item.path);
            }
            return;
          }

          final pending = _pendingCovers[item.path];
          String cover;
          if (pending?.version == version) {
            cover = pending!.cover;
          } else {
            await RemoteLibraryEngines.find(
              key,
            )?.prepareDirectoryBrowserEntry(file);
            if (!currentItem()) return;
            final source = ComicSource.find(key);
            final id = comicIdFor(file.path);
            final result = await source?.loadComicInfo?.call(id);
            if (!valid()) return;
            if (result == null || result.error) {
              throw StateError(
                result?.errorMessage ?? 'Comic details unavailable',
              );
            }
            _originalCovers[item.path] = MetadataStore.originalDetails(
              result.data,
            ).cover;
            cover = result.data.cover;
            if (cover.isEmpty) {
              // A successful detail response can legitimately have no cover.
              _detailsReady[item.path] = version;
              _pendingCovers.remove(item.path);
              _covers.remove(item.path);
              return;
            }
            _pendingCovers[item.path] = (version: version, cover: cover);
          }
          if (!currentItem()) return;

          Uint8List? downloaded;
          String? downloadedCacheKey;
          try {
            await for (final progress in ImageDownloader.loadThumbnail(
              cover,
              key,
              comicIdFor(file.path),
              null,
              _invalidatedCovers.contains(item.path),
            )) {
              if (progress.imageBytes?.isNotEmpty == true) {
                downloaded = progress.imageBytes;
                downloadedCacheKey = progress.diskCacheKey;
              }
              if (!currentItem()) break;
            }
            if (!valid()) return;
            if (downloaded == null) {
              if (!current()) return;
              throw StateError('Comic cover download did not complete');
            }
            await _cacheCoverBytes(
              item,
              file,
              cover,
              downloaded,
              downloadedCacheKey,
              valid,
            );
            if (!valid()) return;
          } catch (_) {
            if (valid()) {
              // Retain successful details and any previously warmed cover. The
              // next window event retries the thumbnail without parsing again.
              _covers.putIfAbsent(item.path, () => cover);
            }
            rethrow;
          }
          _covers[item.path] = cover;
          _detailsReady[item.path] = version;
          _pendingCovers.remove(item.path);
        },
      ),
      isCurrent: currentItem,
      foreground: visible,
    );
  }

  Future<CloudHomeDirectorySnapshot> _list(
    String path, {
    bool foreground = false,
    bool refresh = false,
    bool Function()? isCurrent,
  }) async {
    path = normalizeRemoteDirectory(path);
    final binding = _bindingGeneration;
    final epoch = _listingEpoch;
    final refreshDirectory = refresh || _invalidatedDirectories.contains(path);
    final store = _store;
    if (store == null) throw StateError('Cloud storage account is unavailable');
    final pending = _listings[path];
    if (pending != null && pending.epoch == epoch) {
      if (foreground) pending.foreground = true;
      pending.addConsumer(isCurrent);
      try {
        final snapshot = await pending.future;
        if (!_bindingIsCurrent(binding) ||
            epoch != _listingEpoch ||
            isCurrent?.call() == false) {
          throw const _CloudHomeObsolete();
        }
        return snapshot;
      } on _CloudHomeObsolete {
        if (!_bindingIsCurrent(binding) ||
            epoch != _listingEpoch ||
            isCurrent?.call() == false) {
          rethrow;
        }
        if (identical(_listings[path], pending)) _listings.remove(path);
        return _list(
          path,
          foreground: foreground,
          refresh: refresh,
          isCurrent: isCurrent,
        );
      }
    }
    if (!refreshDirectory) {
      final cached = _memory[path] ?? await _cache.read(_sourceKey, path);
      if (!_bindingIsCurrent(binding) ||
          epoch != _listingEpoch ||
          isCurrent?.call() == false) {
        throw const _CloudHomeObsolete();
      }
      if (cached != null &&
          DateTime.now().difference(cached.at) < const Duration(minutes: 5)) {
        _memory[path] = cached;
        return cached;
      }
    }
    // Reading the disk cache yields. Another consumer may have started the
    // same request while it was pending; join it rather than issuing twice.
    if (_listings[path]?.epoch == epoch) {
      return _list(
        path,
        foreground: foreground,
        refresh: true,
        isCurrent: isCurrent,
      );
    }
    final scope = _sourceKey;
    final listing = _CloudHomeListing(
      foreground: foreground,
      isCurrent: isCurrent,
      epoch: epoch,
    );
    _listings[path] = listing;
    bool ownsListing() =>
        _bindingIsCurrent(binding) &&
        epoch == _listingEpoch &&
        identical(_listings[path], listing);
    listing.future = _work
        .run(
          () async {
            final entries = await store.list(path, refresh: refreshDirectory);
            if (!ownsListing()) throw const _CloudHomeObsolete();
            final snapshot = CloudHomeDirectorySnapshot(
              entries: _directEntries(path, entries),
              at: DateTime.now(),
            );
            _memory[path] = snapshot;
            _invalidatedDirectories.remove(path);
            try {
              await _cache.write(scope, path, snapshot, isCurrent: ownsListing);
            } catch (_) {
              // A full/read-only cache must not turn a valid listing into failure.
            }
            if (!ownsListing()) throw const _CloudHomeObsolete();
            return snapshot;
          },
          foreground: foreground,
          isForeground: () => listing.foreground,
          isCurrent: () =>
              ownsListing() &&
              (listing.foreground || listing.hasCurrentConsumer),
        )
        .whenComplete(() {
          if (identical(_listings[path], listing)) _listings.remove(path);
        });
    final snapshot = await listing.future;
    if (!_bindingIsCurrent(binding) ||
        epoch != _listingEpoch ||
        isCurrent?.call() == false) {
      throw const _CloudHomeObsolete();
    }
    return snapshot;
  }

  static List<RemoteEntry> _directEntries(
    String directory,
    List<RemoteEntry> entries,
  ) {
    final seen = <String>{};
    return List.unmodifiable([
      for (final entry in entries)
        if (entry.name.isNotEmpty &&
            entry.name != '.' &&
            entry.name != '..' &&
            !entry.name.contains('/') &&
            !entry.name.contains('\\') &&
            seen.add(entry.name))
          RemoteEntry(
            name: entry.name,
            path: entry.isDirectory
                ? normalizeRemoteDirectory('$directory${entry.name}')
                : '$directory${entry.name}',
            isDirectory: entry.isDirectory,
            size: entry.size,
            modifiedAt: entry.modifiedAt,
            eTag: entry.eTag,
          ),
    ]);
  }

  Future<void> _releaseStore(RemoteFileStore store) async {
    try {
      await store.cancelAll();
    } catch (_) {
      // Local navigation and disposal remain available after network failure.
    } finally {
      _accounts.release(store);
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelImport();
    _metadataStore?.removeListener(_metadataChanged);
    _bindingGeneration++;
    _navigationGeneration++;
    _preloadGeneration++;
    _work.discardObsolete();
    _detailWork.discardObsolete();
    if (_initialized) {
      appdata.settings.removeListener(_settingsChanged);
      _accounts.removeListener(_accountsChanged);
    }
    final store = _store;
    _store = null;
    if (store != null) unawaited(_releaseStore(store));
    super.dispose();
  }
}

class _CloudHomeListing {
  _CloudHomeListing({
    required this.foreground,
    required this.epoch,
    bool Function()? isCurrent,
  }) : _consumers = [isCurrent];
  bool foreground;
  final int epoch;
  final List<bool Function()?> _consumers;

  void addConsumer(bool Function()? isCurrent) => _consumers.add(isCurrent);

  bool get hasCurrentConsumer =>
      _consumers.any((isCurrent) => isCurrent?.call() != false);

  late Future<CloudHomeDirectorySnapshot> future;
}

class _CloudHomeProbeBudget {
  _CloudHomeProbeBudget(this.remaining);
  int remaining;

  bool take(int count) {
    if (count > remaining) return false;
    remaining -= count;
    return true;
  }
}

class _CloudHomeObsolete implements Exception {
  const _CloudHomeObsolete();
}

class _CloudHomeWorkQueue {
  _CloudHomeWorkQueue({required this.maxConcurrent});
  final int maxConcurrent;
  final _queue = <_CloudHomeWork<dynamic>>[];
  int _active = 0;

  Future<T> run<T>(
    Future<T> Function() action, {
    required bool Function() isCurrent,
    bool foreground = false,
    bool Function()? isForeground,
  }) {
    final work = _CloudHomeWork(
      action,
      isCurrent,
      isForeground ?? () => foreground,
    );
    foreground ? _queue.insert(0, work) : _queue.add(work);
    _pump();
    return work.result.future;
  }

  void discardObsolete() {
    for (final work in _queue.toList()) {
      if (!work.isCurrent()) {
        _queue.remove(work);
        work.result.completeError(const _CloudHomeObsolete());
      }
    }
  }

  void _pump() {
    discardObsolete();
    while (_active < maxConcurrent && _queue.isNotEmpty) {
      final foreground = _queue.indexWhere((work) => work.isForeground());
      final work = _queue.removeAt(foreground < 0 ? 0 : foreground);
      _active++;
      unawaited(() async {
        try {
          work.result.complete(await work.action());
        } catch (error, stack) {
          work.result.completeError(error, stack);
        } finally {
          _active--;
          _pump();
        }
      }());
    }
  }
}

class _CloudHomeWork<T> {
  _CloudHomeWork(this.action, this.isCurrent, this.isForeground);
  final Future<T> Function() action;
  final bool Function() isCurrent;
  final bool Function() isForeground;
  final result = Completer<T>();
}
