import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/chat_suggestions.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';
import 'support/navigation_helpers.dart';

void main() {
  group('starter payload parsing & fallback rotation', () {
    test('parses valid server response, deduplicates, and caps at 4', () {
      final parsed = parseStarterSuggestionsResponse({
        'catalogVersion': '2026-11-27.1',
        'items': [
          {'id': 's.prayer.how-to-start.v1', 'text': 'How do I start praying?'},
          {'id': 's.prayer.how-to-start.v1', 'text': 'Duplicate id ignored'},
          {'id': 's.bible.where-to-begin.v1', 'text': 'Where should I begin?'},
          {'id': 's.faith.grace.v1', 'text': 'What is grace?'},
          {'id': 'bad id!', 'text': 'Invalid id skipped'},
          {'id': 's.life.worry.v1', 'text': 'What does the Bible say about worry?'},
          {'id': 's.extra.fifth.v1', 'text': 'Fifth item capped out'},
        ],
      });
      expect(parsed, isNotNull);
      expect(parsed!.catalogVersion, '2026-11-27.1');
      expect(
        parsed.items.map((e) => e.id).toList(),
        [
          's.prayer.how-to-start.v1',
          's.bible.where-to-begin.v1',
          's.faith.grace.v1',
          's.life.worry.v1',
        ],
      );
      expect(
        parsed.items.every((e) => e.catalogVersion == '2026-11-27.1'),
        isTrue,
      );
    });

    test('malformed responses return null cleanly', () {
      expect(parseStarterSuggestionsResponse(null), isNull);
      expect(parseStarterSuggestionsResponse('not-a-map'), isNull);
      expect(
        parseStarterSuggestionsResponse({'catalogVersion': '', 'items': []}),
        isNull,
      );
      expect(
        parseStarterSuggestionsResponse({
          'catalogVersion': 'v1',
          'items': [
            {'id': 'invalid', 'text': 'Missing dot prefix'},
          ],
        }),
        isNull,
      );
    });

    test('bundled weighted fallback picks 4 distinct topic-diverse items', () {
      final first = selectStarterFallback(random: math.Random(1));
      expect(first, hasLength(4));
      expect(first.map((e) => e.id).toSet(), hasLength(4));
      expect(first.map((e) => e.topic).toSet().length, greaterThanOrEqualTo(3));

      final second = selectStarterFallback(
        random: math.Random(2),
        excludeIds: {first.first.id, first[1].id},
      );
      expect(second, hasLength(4));
      expect(
        second.map((e) => e.id).toList(),
        isNot(equals(first.map((e) => e.id).toList())),
      );
    });

    test('FileStarterSnapshotStore persists and restores valid batches', () async {
      final dir = Directory.systemTemp.createTempSync('starter_snap_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final batch = parseStarterSuggestionsResponse({
        'catalogVersion': '2026-11-27.5',
        'items': [
          {'id': 's.prayer.how-to-start.v1', 'text': 'How do I start praying when I don’t know what to say?'},
          {'id': 's.grace.meaning.v1', 'text': 'What is grace, in simple words?'},
        ],
      })!;
      final store1 = FileStarterSnapshotStore(directory: () async => dir);
      expect(await store1.load(), isNull);
      await store1.save(batch);

      final store2 = FileStarterSnapshotStore(directory: () async => dir);
      final loaded = await store2.load();
      expect(loaded, isNotNull);
      expect(loaded!.catalogVersion, '2026-11-27.5');
      expect(loaded.items.map((e) => e.id), ['s.prayer.how-to-start.v1', 's.grace.meaning.v1']);
    });
  });

  group('Home starter rotation & stability', () {
    Future<void> pumpHome(
      WidgetTester tester, {
      required FakeWorkerApi api,
      InMemoryStarterSnapshotStore? snapshotStore,
      bool suggestionIds = true,
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(2400, 900);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            workerApiProvider.overrideWith((ref) => api),
            starterSnapshotStoreProvider.overrideWith(
              (ref) => snapshotStore ?? InMemoryStarterSnapshotStore(),
            ),
            starterRandomProvider.overrideWith((ref) => math.Random(42)),
            firstUseNoticeStoreProvider.overrideWith(
              (ref) => InMemoryFirstUseNoticeStore(seen: true),
            ),
            liveCallEnabledProvider.overrideWith((ref) => false),
            chatSuggestionIdsProvider.overrideWithValue(suggestionIds),
            onboardingStoreProvider.overrideWith(
              (ref) => InMemoryOnboardingStore(completed: true),
            ),
            onboardingPreferencesStoreProvider.overrideWith(
              (ref) => InMemoryOnboardingPreferencesStore(),
            ),
          ],
          child: const CompanionApp(),
        ),
      );
      await tester.pumpAndSettle();
    }

    List<String> visibleStarterIds(WidgetTester tester) {
      final carousel = find.byKey(const Key('starter-carousel'));
      final chips = find.descendant(
        of: carousel,
        matching: find.byType(ActionChip),
      );
      return [
        for (final widget in tester.widgetList<ActionChip>(chips))
          ((widget.key as ValueKey).value as String).replaceFirst(
            'suggestion-',
            '',
          ),
      ];
    }

    testWidgets(
      'displays server-supplied batch, preserves order across keyboard/focus, '
      'and refreshes on New chat',
      (tester) async {
        final batch1 = parseStarterSuggestionsResponse({
          'catalogVersion': '2026-11-27.1',
          'items': [
            {'id': 's.prayer.how-to-start.v1', 'text': 'How do I start praying when I don’t know what to say?'},
            {'id': 's.bible.where-to-begin.v1', 'text': 'Where should I begin reading the Bible?'},
            {'id': 's.grace.meaning.v1', 'text': 'What is grace, in simple words?'},
            {'id': 's.gratitude.practice.v1', 'text': 'How can I practice gratitude this week?'},
          ],
        })!;
        final batch2 = parseStarterSuggestionsResponse({
          'catalogVersion': '2026-11-27.2',
          'items': [
            {'id': 's.psalm23.meaning.v1', 'text': 'What does Psalm 23 mean?'},
            {'id': 's.anxiety.verses.v1', 'text': 'What does the Bible say about worry and anxiety?'},
            {'id': 's.grace.meaning.v1', 'text': 'What is grace, in simple words?'},
            {'id': 's.prayer.how-to-start.v1', 'text': 'How do I start praying when I don’t know what to say?'},
          ],
        })!;
        var call = 0;
        final api = FakeWorkerApi()
          ..starterSuggestionsHandler = () async =>
              (++call == 1) ? batch1 : batch2;
        final snapshotStore = InMemoryStarterSnapshotStore();

        await pumpHome(tester, api: api, snapshotStore: snapshotStore);
        expect(visibleStarterIds(tester), batch1.items.map((e) => e.id));

        // Keyboard open/focus rebuild does not reorder or reload starters.
        await tester.showKeyboard(find.byType(TextField));
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();
        expect(visibleStarterIds(tester), batch1.items.map((e) => e.id));
        expect(api.starterSuggestionCalls, 1);

        tester.view.resetViewInsets();
        await tester.pumpAndSettle();
        expect(visibleStarterIds(tester), batch1.items.map((e) => e.id));

        // New chat refreshes starters cleanly.
        await openMenuItem(tester, 'New chat');
        expect(visibleStarterIds(tester), batch2.items.map((e) => e.id));
        expect(api.starterSuggestionCalls, 2);
      },
    );

    testWidgets(
      'late server response does not reorder chips after interaction, '
      'but updates snapshot for next New chat',
      (tester) async {
        final initialSnapshot = parseStarterSuggestionsResponse({
          'catalogVersion': '2026-11-26.1',
          'items': [
            {'id': 's.prayer.how-to-start.v1', 'text': 'How do I start praying when I don’t know what to say?'},
            {'id': 's.bible.where-to-begin.v1', 'text': 'Where should I begin reading the Bible?'},
            {'id': 's.anxiety.verses.v1', 'text': 'What does the Bible say about worry and anxiety?'},
            {'id': 's.grace.meaning.v1', 'text': 'What is grace, in simple words?'},
          ],
        })!;
        final lateServerBatch = parseStarterSuggestionsResponse({
          'catalogVersion': '2026-11-27.9',
          'items': [
            {'id': 's.psalm23.meaning.v1', 'text': 'What does Psalm 23 mean?'},
            {'id': 's.gratitude.practice.v1', 'text': 'How can I practice gratitude this week?'},
            {'id': 's.grace.meaning.v1', 'text': 'What is grace, in simple words?'},
            {'id': 's.prayer.how-to-start.v1', 'text': 'How do I start praying when I don’t know what to say?'},
          ],
        })!;

        final completer = Completer<StarterBatch?>();
        final api = FakeWorkerApi()
          ..starterSuggestionsHandler = () => completer.future;
        final snapshotStore = InMemoryStarterSnapshotStore(initialSnapshot);

        await pumpHome(tester, api: api, snapshotStore: snapshotStore);
        expect(
          visibleStarterIds(tester),
          initialSnapshot.items.map((e) => e.id),
        );

        // User scrolls/interacts with the carousel before the slow response lands.
        await tester.drag(
          find.byKey(const Key('starter-carousel')),
          const Offset(-80, 0),
        );
        await tester.pump();

        completer.complete(lateServerBatch);
        await tester.pumpAndSettle();

        // Visible order MUST remain unchanged for the active session, while
        // the new snapshot is stored for later.
        expect(
          visibleStarterIds(tester),
          initialSnapshot.items.map((e) => e.id),
        );
        expect(snapshotStore.cached?.catalogVersion, '2026-11-27.9');
      },
    );

    testWidgets(
      'sends server metadata with the bundled flag off; falls back on 400',
      (tester) async {
        final serverBatch = parseStarterSuggestionsResponse({
          'catalogVersion': '2026-11-20.old',
          'items': [
            {'id': 's.custom.topic.v1', 'text': 'How do I find peace today?'},
          ],
        })!;
        final api = FakeWorkerApi()
          ..starterSuggestionsHandler = (() async => serverBatch)
          ..suggestionFailure = DioException(
            requestOptions: RequestOptions(path: '/v1/chat'),
            type: DioExceptionType.badResponse,
            response: Response<dynamic>(
              requestOptions: RequestOptions(path: '/v1/chat'),
              statusCode: 400,
            ),
          );

        await pumpHome(tester, api: api, suggestionIds: false);
        await tester.tap(find.byKey(const Key('suggestion-s.custom.topic.v1')));
        await tester.pumpAndSettle();

        expect(api.suggestionIds, ['s.custom.topic.v1']);
        expect(api.suggestionCatalogVersions, ['2026-11-20.old']);
        expect(api.suggestionTurnIds.single, isNotNull);
        expect(api.chatTurnIds, api.suggestionTurnIds);
        expect(api.chatCalls, 1, reason: '400 fell back to ordinary Chat');
        expect(find.text('How do I find peace today?'), findsOneWidget);
        expect(find.text(FakeWorkerApi.normalReply), findsOneWidget);
      },
    );

    testWidgets(
      'offline or malformed responses keep Home usable with snapshot or bundled fallback '
      'and preserve carousel scroll position across keyboard changes',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(400, 800);
        addTearDown(tester.view.reset);

        final api = FakeWorkerApi()
          ..starterSuggestionsHandler = () async => null;
        final snapshot = parseStarterSuggestionsResponse({
          'catalogVersion': '2026-11-26.cached',
          'items': [
            {'id': 's.prayer.how-to-start.v1', 'text': 'How do I start praying when I don’t know what to say?'},
            {'id': 's.bible.where-to-begin.v1', 'text': 'Where should I begin reading the Bible?'},
            {'id': 's.anxiety.verses.v1', 'text': 'What does the Bible say about worry and anxiety?'},
            {'id': 's.grace.meaning.v1', 'text': 'What is grace, in simple words?'},
          ],
        })!;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              workerApiProvider.overrideWith((ref) => api),
              starterSnapshotStoreProvider.overrideWith(
                (ref) => InMemoryStarterSnapshotStore(snapshot),
              ),
              starterRandomProvider.overrideWith((ref) => math.Random(11)),
              firstUseNoticeStoreProvider.overrideWith(
                (ref) => InMemoryFirstUseNoticeStore(seen: true),
              ),
              liveCallEnabledProvider.overrideWith((ref) => false),
              onboardingStoreProvider.overrideWith(
                (ref) => InMemoryOnboardingStore(completed: true),
              ),
              onboardingPreferencesStoreProvider.overrideWith(
                (ref) => InMemoryOnboardingPreferencesStore(),
              ),
            ],
            child: const CompanionApp(),
          ),
        );
        await tester.pumpAndSettle();

        final scroll = tester.widget<SingleChildScrollView>(
          find.descendant(
            of: find.byKey(const Key('starter-carousel')),
            matching: find.byType(SingleChildScrollView),
          ),
        );
        await tester.drag(
          find.byKey(const Key('starter-carousel')),
          const Offset(-160, 0),
        );
        await tester.pumpAndSettle();
        final offsetBeforeKeyboard = scroll.controller!.offset;
        expect(offsetBeforeKeyboard, greaterThan(0));

        await tester.showKeyboard(find.byType(TextField));
        tester.view.viewInsets = const FakeViewPadding(bottom: 280);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();
        expect(scroll.controller!.offset, offsetBeforeKeyboard);

        // Composer remains usable even with null/malformed starter fetch.
        await tester.enterText(find.byType(TextField), 'Hello offline check');
        await tester.tap(find.byTooltip('Send message'));
        await tester.pumpAndSettle();
        expect(api.chatCalls, 1);
      },
    );
  });
}
