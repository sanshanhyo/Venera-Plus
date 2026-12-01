import 'dart:async';

import 'package:flutter/material.dart';
import 'package:venera_plus/components/menu.dart';
import 'package:venera_plus/features/comic_source/comic_source.dart';
import 'package:venera_plus/features/favorites/favorites.dart';
import 'package:venera_plus/features/history/history.dart';
import 'package:venera_plus/features/local_comics/local_comics.dart';
import 'package:venera_plus/features/metadata/metadata.dart';
import 'package:venera_plus/foundation/comic_type.dart';
import 'package:venera_plus/foundation/context.dart';
import 'package:venera_plus/foundation/translations.dart';

enum ComicOfflineCacheResult {
  queued,
  alreadyCached,
  alreadyQueued,
  unsupported,
}

final _pendingDownloads = <(String, String), Future<ComicOfflineCacheResult>>{};

/// Uses the regular offline worker for the full current chapter catalog. Any
/// fully downloaded chapters stay in place and are merged by LocalManager.
Future<ComicOfflineCacheResult> cacheComicEntry(
  Comic comic, {
  LocalManager? manager,
}) {
  final key = (comic.sourceKey, comic.id);
  final pending = _pendingDownloads[key];
  if (pending != null) return pending;
  final task = _queueComic(comic, manager ?? LocalManager()).whenComplete(() {
    _pendingDownloads.remove(key);
  });
  _pendingDownloads[key] = task;
  return task;
}

Future<ComicOfflineCacheResult> _queueComic(
  Comic comic,
  LocalManager downloads,
) async {
  final type = switch (comic) {
    FavoriteItem() => comic.type,
    History() => comic.type,
    LocalComic() => comic.comicType,
    _ => ComicType.fromKey(comic.sourceKey),
  };
  if (type == ComicType.local) return ComicOfflineCacheResult.alreadyCached;
  if (downloads.isDownloading(comic.id, type)) {
    return ComicOfflineCacheResult.alreadyQueued;
  }
  final local = downloads.find(comic.id, type);
  if (local != null &&
      !local.isIncomplete &&
      (local.chapters == null ||
          local.chapters!.ids.every(local.downloadedChapters.contains))) {
    return ComicOfflineCacheResult.alreadyCached;
  }
  final source = ComicSource.find(comic.sourceKey);
  if (source?.loadComicInfo == null || source?.loadComicPages == null) {
    return ComicOfflineCacheResult.unsupported;
  }
  final result = await source!.loadComicInfo!(comic.id);
  if (result.error) throw StateError(result.errorMessage ?? 'Error'.tl);
  // The catalog may have changed since the card was created. Work from fresh
  // source details, and check the queue/local copy again after that request.
  if (downloads.isDownloading(comic.id, type)) {
    return ComicOfflineCacheResult.alreadyQueued;
  }
  final currentLocal = downloads.find(comic.id, type);
  final remaining = result.data.chapters?.ids
      .where(
        (chapter) =>
            currentLocal?.downloadedChapters.contains(chapter) != true ||
            currentLocal?.incompleteChapters.containsKey(chapter) == true,
      )
      .toList();
  if (remaining?.isEmpty == true) return ComicOfflineCacheResult.alreadyCached;
  downloads.addTask(
    ImagesDownloadTask(
      source: source,
      comicId: comic.id,
      comicTitle: comic.title,
      comic: result.data,
      chapters: remaining,
    ),
  );
  return ComicOfflineCacheResult.queued;
}

Future<void> _cacheAndNotify(BuildContext context, Comic comic) async {
  try {
    final result = await cacheComicEntry(comic);
    if (!context.mounted) return;
    context.showMessage(
      message: switch (result) {
        ComicOfflineCacheResult.queued => 'Download started'.tl,
        ComicOfflineCacheResult.alreadyCached => 'The comic is downloaded'.tl,
        ComicOfflineCacheResult.alreadyQueued => 'The comic is downloading'.tl,
        ComicOfflineCacheResult.unsupported =>
          'This source does not support offline reading'.tl,
      },
    );
  } catch (error) {
    if (!context.mounted) return;
    context.showMessage(
      message: 'Could not cache comic: @error'.tlParams({
        'error': error is StateError ? error.message : error.toString(),
      }),
    );
  }
}

List<MenuEntry> buildComicEntryActions(BuildContext context, Comic comic) => [
  if (supportsMetadataCompletion(comic.sourceKey))
    MenuEntry(
      icon: Icons.auto_fix_high_outlined,
      text: 'Scrape'.tl,
      onClick: () => unawaited(
        showMetadataPanel(
          context,
          sourceKey: comic.sourceKey,
          comicId: comic.id,
          comicTitle: comic.title,
        ),
      ),
    ),
  MenuEntry(
    icon: Icons.save_alt_outlined,
    text: 'Cache'.tl,
    onClick: () => unawaited(_cacheAndNotify(context, comic)),
  ),
];
