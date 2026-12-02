import 'dart:io';

import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/bible/bible_models.dart';
import 'package:christian_companion_app/core/bible/bible_repository.dart';
import 'package:christian_companion_app/core/bible/bible_store.dart';
import 'package:christian_companion_app/core/bible/bible_sync.dart';
import 'package:christian_companion_app/core/credits_intro.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/motion.dart';
import 'package:christian_companion_app/core/navigation.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/bible/bible_screen.dart';
import 'package:christian_companion_app/features/bible/bible_search_screen.dart';
import 'package:christian_companion_app/features/companion_mark.dart';
import 'package:christian_companion_app/features/reply_bubble.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_bible_api.dart';

Widget _wrapWithApp({
  required BibleStore store,
  required FakeBibleApi api,
  BibleRepository? repoOverride,
  BibleSyncController? syncOverride,
  int initialTab = AppTab.chat,
}) {
  return ProviderScope(
    overrides: [
      onboardingStoreProvider.overrideWithValue(
        InMemoryOnboardingStore(completed: true),
      ),
      onboardingPreferencesStoreProvider.overrideWithValue(
        InMemoryOnboardingPreferencesStore(),
      ),
      firstUseNoticeStoreProvider.overrideWithValue(
        InMemoryFirstUseNoticeStore(seen: true),
      ),
      creditsIntroStoreProvider.overrideWithValue(
        InMemoryCreditsIntroStore(seen: true),
      ),
      ambientMotionProvider.overrideWith((_) => false),
      workerApiProvider.overrideWithValue(api),
      bibleStoreProvider.overrideWithValue(store),
      if (repoOverride != null)
        bibleRepositoryProvider.overrideWith((_) => repoOverride),
      if (syncOverride != null)
        bibleSyncProvider.overrideWith((_) => syncOverride),
      selectedTabProvider.overrideWith((_) => initialTab),
    ],
    child: const CompanionApp(),
  );
}

void main() {
  testWidgets('menu shows Bible when enabled and hides when 404 disabled with no install', (tester) async {
    final store = FileBibleStore(inMemoryOnly: true);
    final api = FakeBibleApi(featureDisabled: true);
    final repo = BibleRepository(store: store, api: api);
    await tester.runAsync(() => repo.init());

    await tester.pumpWidget(
      _wrapWithApp(store: store, api: api, repoOverride: repo),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Menu'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('menu-bible')), findsNothing);

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    api.featureDisabled = false;
    await tester.runAsync(() => repo.refreshCatalog());
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Menu'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('menu-bible')), findsOneWidget);
  });

  testWidgets('menu remains visible after 404 when an offline install is present', (tester) async {
    late Directory tempDir;
    late BibleRepository repo2;
    late FakeBibleApi disabledApi;
    late FileBibleStore store;

    await tester.runAsync(() async {
      tempDir = await Directory.systemTemp.createTemp('bible_installed_404_');
      store = FileBibleStore(directoryOverride: tempDir);
      final api = FakeBibleApi();
      final repo = BibleRepository(store: store, api: api);
      await repo.init();
      await repo.downloadVersion(repo.catalog!.versionById('BSB')!);

      disabledApi = FakeBibleApi(featureDisabled: true);
      repo2 = BibleRepository(store: store, api: disabledApi);
      await repo2.init();
    });
    addTearDown(() async {
      if (tempDir.existsSync()) await tempDir.delete(recursive: true);
    });

    await tester.pumpWidget(
      _wrapWithApp(store: store, api: disabledApi, repoOverride: repo2),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Menu'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('menu-bible')), findsOneWidget);
  });

  testWidgets('open chapter, swipe across book boundary (Malachi 4 -> Matthew 1), select verse and highlight', (tester) async {
    final store = FileBibleStore(inMemoryOnly: true);
    final api = FakeBibleApi();
    final repo = BibleRepository(store: store, api: api);
    final sync = BibleSyncController(store: store, api: api);
    await tester.runAsync(() async {
      await repo.init();
      await sync.init(syncAfterLoad: false);
      await sync.markOfflineOfferSeen();
      await sync.updateLastRead(
        const BibleRef(versionId: 'BSB', book: 'MAL', chapter: 4),
      );
    });

    await tester.pumpWidget(
      _wrapWithApp(
        store: store,
        api: api,
        repoOverride: repo,
        syncOverride: sync,
        initialTab: AppTab.bible,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Malachi 4'), findsOneWidget);
    expect(
      find.textContaining('Morning light shines on MAL chapter 4'),
      findsOneWidget,
    );

    await tester.fling(
      find.byKey(const Key('bible-pageview-BSB')),
      const Offset(-400, 0),
      1000,
    );
    await tester.pumpAndSettle();
    expect(find.text('Matthew 1'), findsOneWidget);

    await tester.tap(find.text('1').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('bible-selection-bar')), findsOneWidget);

    await tester.tap(find.byKey(const Key('highlight-dot-yellow')));
    await tester.pumpAndSettle();
    expect(
      sync.annotations.any(
        (a) =>
            a.kind == BibleAnnotationKind.highlight &&
            a.book == 'MAT' &&
            a.chapter == 1 &&
            a.color == BibleHighlightColor.yellow,
      ),
      isTrue,
    );
  });

  testWidgets('display settings change font size and theme (Sepia)', (tester) async {
    final store = FileBibleStore(inMemoryOnly: true);
    final api = FakeBibleApi();
    final repo = BibleRepository(store: store, api: api);
    final sync = BibleSyncController(store: store, api: api);
    await tester.runAsync(() async {
      await repo.init();
      await sync.init(syncAfterLoad: false);
      await sync.markOfflineOfferSeen();
    });

    await tester.pumpWidget(
      _wrapWithApp(
        store: store,
        api: api,
        repoOverride: repo,
        syncOverride: sync,
        initialTab: AppTab.bible,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('bible-display-button')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Sepia'));
    await tester.pumpAndSettle();
    expect(sync.settings.theme, BibleReadingTheme.sepia);

    final slider = find.byKey(const Key('display-font-slider'));
    await tester.drag(slider, const Offset(80, 0));
    await tester.pumpAndSettle();
    expect(sync.settings.fontSize, greaterThan(18.0));
  });

  testWidgets('search shows Go to row for reference and renders snippets without brackets', (tester) async {
    final store = FileBibleStore(inMemoryOnly: true);
    final api = FakeBibleApi();
    final repo = BibleRepository(store: store, api: api);
    final sync = BibleSyncController(store: store, api: api);
    await tester.runAsync(() async {
      await repo.init();
      await sync.init(syncAfterLoad: false);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          workerApiProvider.overrideWithValue(api),
          bibleStoreProvider.overrideWithValue(store),
          bibleRepositoryProvider.overrideWith((_) => repo),
          bibleSyncProvider.overrideWith((_) => sync),
        ],
        child: MaterialApp(
          home: BibleSearchScreen(
            version: repo.catalog!.versionById('BSB')!,
            currentBook: 'JHN',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('bible-search-input')),
      'John 3:16',
    );
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('search-go-to-ref')), findsOneWidget);
    expect(find.textContaining('['), findsNothing);
    expect(find.textContaining(']'), findsNothing);
  });

  testWidgets('offline and not downloaded shows download card', (tester) async {
    final store = FileBibleStore(inMemoryOnly: true);
    final api = FakeBibleApi();
    final offlineApi = FakeBibleApi(throwOnAllCalls: true);
    final repo = BibleRepository(store: store, api: offlineApi);
    final sync = BibleSyncController(store: store, api: offlineApi);
    await tester.runAsync(() async {
      await store.writeCatalog(api.buildCatalog());
      await repo.init(refreshFromNetwork: false);
      await sync.init(syncAfterLoad: false);
      await sync.markOfflineOfferSeen();
    });

    await tester.pumpWidget(
      _wrapWithApp(
        store: store,
        api: offlineApi,
        repoOverride: repo,
        syncOverride: sync,
        initialTab: AppTab.bible,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('bible-offline-card')), findsOneWidget);
    expect(
      find.text("You're offline. Download BSB to read without internet."),
      findsOneWidget,
    );
  });

  testWidgets('one-time offline offer is shown once, not after Not now, and not when installed', (tester) async {
    final store = FileBibleStore(inMemoryOnly: true);
    final api = FakeBibleApi();
    final repo = BibleRepository(store: store, api: api);
    final sync = BibleSyncController(store: store, api: api);
    await tester.runAsync(() async {
      await repo.init();
      await sync.init(syncAfterLoad: false);
    });

    await tester.pumpWidget(
      _wrapWithApp(
        store: store,
        api: api,
        repoOverride: repo,
        syncOverride: sync,
        initialTab: AppTab.bible,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('offline-offer-sheet')), findsOneWidget);
    await tester.tap(find.byKey(const Key('offline-offer-not-now')));
    await tester.pumpAndSettle();
    expect(sync.offlineOfferSeen, isTrue);

    await tester.pumpWidget(
      _wrapWithApp(
        store: store,
        api: api,
        repoOverride: repo,
        syncOverride: sync,
        initialTab: AppTab.bible,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('offline-offer-sheet')), findsNothing);
  });

  testWidgets('Read in context from CitationCard opens Bible tab at right chapter and verse', (tester) async {
    final store = FileBibleStore(inMemoryOnly: true);
    final api = FakeBibleApi();
    final repo = BibleRepository(store: store, api: api);
    final sync = BibleSyncController(store: store, api: api);
    await tester.runAsync(() async {
      await repo.init();
      await sync.init(syncAfterLoad: false);
      await sync.markOfflineOfferSeen();
    });

    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          workerApiProvider.overrideWithValue(api),
          bibleStoreProvider.overrideWithValue(store),
          bibleRepositoryProvider.overrideWith((_) => repo),
          bibleSyncProvider.overrideWith((_) => sync),
        ],
        child: Consumer(
          builder: (context, ref, _) {
            container = ProviderScope.containerOf(context);
            final tab = ref.watch(selectedTabProvider);
            return MaterialApp(
              home: Scaffold(
                body: tab == AppTab.bible
                    ? const BibleScreen()
                    : const CitationCard(
                        reference: 'John 2:1',
                        translation: 'BSB',
                        excerpt: 'Sample excerpt.',
                      ),
              ),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('citation-read-in-context')));
    await tester.pumpAndSettle();

    expect(container.read(selectedTabProvider), AppTab.bible);
    expect(find.text('John 2'), findsOneWidget);
  });

  testWidgets('note a verse saves cleanly without controller disposal assertion', (tester) async {
    final store = FileBibleStore(inMemoryOnly: true);
    final api = FakeBibleApi();
    final repo = BibleRepository(store: store, api: api);
    final sync = BibleSyncController(store: store, api: api);
    await tester.runAsync(() async {
      await repo.init();
      await sync.init(syncAfterLoad: false);
      await sync.markOfflineOfferSeen();
    });

    await tester.pumpWidget(
      _wrapWithApp(
        store: store,
        api: api,
        repoOverride: repo,
        syncOverride: sync,
        initialTab: AppTab.bible,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('1').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('sel-note')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('note-editor-field')),
      'Grace in the morning light.',
    );
    await tester.tap(find.byKey(const Key('note-save')));
    await tester.pumpAndSettle();

    expect(
      sync.annotations.any(
        (a) =>
            a.kind == BibleAnnotationKind.note &&
            a.note == 'Grace in the morning light.',
      ),
      isTrue,
    );
  });

  testWidgets('CompanionSplashScreen renders animated app icon and respects reduced motion', (tester) async {
    await tester.pumpWidget(
      const MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: MaterialApp(home: CompanionSplashScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('companion-splash-screen')), findsOneWidget);
    expect(find.byType(CompanionMark), findsOneWidget);
  });
}
