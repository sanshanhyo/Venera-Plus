import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_plus/features/comic_source/comic_source.dart';
import 'package:venera_plus/features/comic_widgets/comic_widgets.dart';
import 'package:venera_plus/foundation/app.dart';
import 'package:venera_plus/foundation/appdata.dart';
import 'package:venera_plus/components/menu.dart';
import 'package:venera_plus/components/gesture.dart';

void main() {
  const a = Comic(
    'First source',
    '',
    'a',
    null,
    null,
    '',
    'source-a',
    null,
    null,
  );
  const b = Comic(
    'Second source',
    '',
    'b',
    null,
    null,
    '',
    'source-b',
    null,
    null,
  );
  late Map<String, dynamic> previous;
  late List<Comic> opened;

  setUp(() {
    previous = {
      for (final key in [
        'blockedWords',
        'comicDisplayMode',
        'comicTileScale',
        'language',
      ])
        key: appdata.settings[key],
    };
    appdata.settings['blockedWords'] = <String>[];
    appdata.settings['comicDisplayMode'] = 'detailed';
    appdata.settings['comicTileScale'] = 1.0;
    appdata.settings['language'] = 'en-US';
    opened = [];
    configureComicWidgets(openDetails: (_, comic, _) => opened.add(comic));
  });

  tearDown(() {
    configureComicWidgets();
    previous.forEach((key, value) => appdata.settings[key] = value);
  });

  testWidgets(
    'source changes replace tile identity and open the selected source',
    (tester) async {
      var comic = a;
      late StateSetter rebuild;
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return CustomScrollView(
                  slivers: [
                    SliverGridComics(comics: [comic]),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final firstHero = tester.widget<ComicTile>(find.byType(ComicTile)).heroID;
      await tester.tap(find.text('First source'));
      expect(opened.single, same(comic));

      rebuild(() => comic = b);
      await tester.pumpAndSettle();
      expect(
        tester.widget<ComicTile>(find.byType(ComicTile)).heroID,
        isNot(firstHero),
      );
      final tileContext = tester.element(find.byType(ComicTile));
      tester
          .widget<ComicTile>(find.byType(ComicTile))
          .showMenu(const Offset(10, 10), tileContext);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Details'));
      await tester.pumpAndSettle();
      expect(opened, hasLength(2));
      expect(opened.last, same(comic));
      expect(opened.last.sourceKey, 'source-b');
    },
  );

  testWidgets(
    'ordinary cards and compact covers keep separate entry and details actions',
    (tester) async {
      var entryCalls = 0;
      var detailsCalls = 0;
      var scrapeCalls = 0;
      configureComicWidgets(
        openEntry: (_, comic, _) {
          expect(comic, same(a));
          entryCalls++;
        },
        openDetails: (_, comic, _) {
          expect(comic, same(a));
          detailsCalls++;
        },
        entryMenuBuilder: (_, _) => [
          MenuEntry(text: 'Scrape', onClick: () => scrapeCalls++),
          MenuEntry(text: 'Cache', onClick: () {}),
        ],
      );
      for (final compact in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            home: Scaffold(
              body: SizedBox(
                width: 260,
                height: 300,
                child: compact
                    ? const SimpleComicTile(comic: a, withTitle: true)
                    : const ComicTile(comic: a),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final card = compact
            ? find.byType(AnimatedTapRegion)
            : find.text('First source');
        await tester.tap(card);
        expect(entryCalls, compact ? 2 : 1);
        expect(detailsCalls, 0);
        await tester.longPress(card);
        await tester.pumpAndSettle();
        expect(find.text('Scrape'), findsOneWidget);
        expect(find.text('Cache'), findsOneWidget);
        expect(find.text('Details'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('Scrape')).dy,
          lessThan(tester.getTopLeft(find.text('Details')).dy),
        );
        await tester.tap(find.text('Scrape'));
        await tester.pumpAndSettle();
        expect(scrapeCalls, compact ? 2 : 1);
        await tester.longPress(card);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Details'));
        await tester.pumpAndSettle();
        expect(detailsCalls, 1);
        // The next card surface starts with its own explicit-details count.
        detailsCalls = 0;
      }
      expect(tester.takeException(), isNull);
    },
  );
}
