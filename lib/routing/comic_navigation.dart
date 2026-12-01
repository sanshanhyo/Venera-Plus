import 'package:flutter/material.dart';
import 'package:venera_plus/features/comic_details/comic_details.dart';
import 'package:venera_plus/features/comic_source/comic_source.dart';
import 'package:venera_plus/features/favorites/favorites.dart';
import 'package:venera_plus/features/history/history.dart';
import 'package:venera_plus/features/local_comics/local_comics.dart';
import 'package:venera_plus/features/reader/reader.dart';
import 'package:venera_plus/foundation/app.dart';
import 'package:venera_plus/foundation/comic_type.dart';
import 'package:venera_plus/foundation/appdata.dart';
import 'package:venera_plus/foundation/context.dart';

/// Ordinary cards follow the reading preference; explicit Details actions keep
/// using [openComic] with read: false.
Future<void> openComicFromEntry(
  BuildContext context,
  Comic comic, {
  bool read = false,
  int? heroID,
}) {
  final direct = appdata.settings['directOpenComic'] == true;
  if (direct) {
    final local = LocalManager().find(comic.id, _comicType(comic));
    if (local != null &&
        !local.isIncomplete &&
        (local.chapters == null ||
            local.chapters!.ids.every(local.downloadedChapters.contains))) {
      local.read();
      return Future.value();
    }
  }
  return openComic(
    context,
    comic,
    read: read || direct,
    heroID: heroID,
    fallbackToDetails: direct,
  );
}

Future<void> openComic(
  BuildContext context,
  Comic comic, {
  required bool read,
  int? heroID,
  bool fallbackToDetails = false,
}) async {
  final type = _comicType(comic);
  final source = ComicSource.find(comic.sourceKey);
  if (source == null) {
    final local = LocalManager().find(comic.id, type);
    if (local != null) {
      local.read();
      return;
    }
  }
  Widget details(BuildContext _) => ComicPage(
    id: comic.id,
    sourceKey: comic.sourceKey,
    cover: comic.cover,
    title: comic.title,
    heroID: heroID,
  );
  final supported =
      !fallbackToDetails ||
      (source?.loadComicInfo != null && source?.loadComicPages != null);
  if ((read || comic.sourceKey == 'local') && supported) {
    // Readers cover the complete application, including the navigation rail.
    // Entry cards can live inside NaviPane's constrained nested navigator.
    await App.rootContext.to(
      () => ReaderWithLoading(
        id: comic.id,
        sourceKey: comic.sourceKey,
        detailsBuilder: fallbackToDetails ? details : null,
      ),
    );
  } else {
    await context.to(() => details(context));
  }
}

ComicType _comicType(Comic comic) => switch (comic) {
  FavoriteItem() => comic.type,
  History() => comic.type,
  LocalComic() => comic.comicType,
  _ => ComicType.fromKey(comic.sourceKey),
};
