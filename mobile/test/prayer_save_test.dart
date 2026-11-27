import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';
import 'support/navigation_helpers.dart';

DioException _failure({int? status}) => DioException(
  requestOptions: RequestOptions(path: '/v1/prayers'),
  type: status == null
      ? DioExceptionType.connectionTimeout
      : DioExceptionType.badResponse,
  response: status == null
      ? null
      : Response<dynamic>(
          requestOptions: RequestOptions(path: '/v1/prayers'),
          statusCode: status,
          data: {'error': 'Free prayer journal is full'},
        ),
);

void main() {
  Future<FakeWorkerApi> openJournal(WidgetTester tester) async {
    final api = FakeWorkerApi();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          workerApiProvider.overrideWith((ref) => api),
          firstUseNoticeStoreProvider.overrideWith(
            (ref) => InMemoryFirstUseNoticeStore(seen: true),
          ),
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
    await openMenuItem(tester, 'Prayer Journal');
    return api;
  }

  Future<void> fillPrayer(
    WidgetTester tester,
    String title,
    String body,
  ) async {
    await tester.tap(find.text('Add prayer'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), title);
    await tester.enterText(fields.at(1), body);
  }

  String fieldText(WidgetTester tester, int index) => tester
      .widget<TextFormField>(find.byType(TextFormField).at(index))
      .controller!
      .text;

  testWidgets(
    'a save keeps both fields until the Worker confirms, then dedupes the retry',
    (tester) async {
      final api = await openJournal(tester);
      api.saveFailure = _failure();
      await fillPrayer(tester, 'Peace at work', 'Please help me stay calm.');
      await tester.tap(find.text('Save prayer'));
      await tester.pumpAndSettle();

      // Network failure: the dialog stays open with both fields intact.
      expect(find.text('New prayer'), findsOneWidget);
      expect(fieldText(tester, 0), 'Peace at work');
      expect(fieldText(tester, 1), 'Please help me stay calm.');
      expect(find.byKey(const Key('prayer-save-error')), findsOneWidget);
      expect(api.prayersStore, isEmpty);
      expect(api.prayerSaveCalls, 1);

      // The retry reuses the same key, so a lost response cannot create a duplicate.
      api.saveFailure = null;
      await tester.tap(find.text('Save prayer'));
      await tester.pumpAndSettle();

      expect(find.text('New prayer'), findsNothing);
      expect(find.text('Peace at work'), findsOneWidget);
      expect(api.prayersStore, hasLength(1));
      expect(api.prayerSaveKeys, hasLength(2));
      expect(api.prayerSaveKeys.first, api.prayerSaveKeys.last);
      expect(api.prayerSaveKeys.first, matches(RegExp(r'^[0-9a-f]{32}$')));
    },
  );

  testWidgets('a new save with identical text is a separate entry', (
    tester,
  ) async {
    final api = await openJournal(tester);
    await fillPrayer(tester, 'Peace at work', 'Please help me stay calm.');
    await tester.tap(find.text('Save prayer'));
    await tester.pumpAndSettle();

    await fillPrayer(tester, 'Peace at work', 'Please help me stay calm.');
    await tester.tap(find.text('Save prayer'));
    await tester.pumpAndSettle();

    expect(api.prayersStore, hasLength(2));
    expect(api.prayerSaveKeys.toSet(), hasLength(2));
    expect(find.text('Peace at work'), findsWidgets);
  });

  testWidgets(
    'an edited retry after a lost response keeps the draft and shows the conflict',
    (tester) async {
      final api = await openJournal(tester);
      // The Worker stores the save but the response never arrives.
      api.saveFailureAfterCommit = _failure();
      await fillPrayer(tester, 'Peace at work', 'Please help me stay calm.');
      await tester.tap(find.text('Save prayer'));
      await tester.pumpAndSettle();
      expect(api.prayersStore, hasLength(1));
      expect(find.text('New prayer'), findsOneWidget);

      // The user edits both fields and retries, so the dialog reuses the save key.
      await tester.enterText(
        find.byType(TextFormField).at(0),
        'Peace at work today',
      );
      await tester.enterText(
        find.byType(TextFormField).at(1),
        'Please help me stay calm in the meeting.',
      );
      api.saveFailureAfterCommit = null;
      await tester.tap(find.text('Save prayer'));
      await tester.pumpAndSettle();

      // The conflict is visible, the dialog stays open with both edited fields, and the stored entry
      // is neither overwritten nor duplicated.
      expect(find.text('New prayer'), findsOneWidget);
      expect(fieldText(tester, 0), 'Peace at work today');
      expect(fieldText(tester, 1), 'Please help me stay calm in the meeting.');
      expect(find.byKey(const Key('prayer-save-error')), findsOneWidget);
      expect(find.textContaining('may already be saved'), findsOneWidget);
      expect(find.textContaining('were not applied'), findsOneWidget);
      expect(api.prayersStore, hasLength(1));
      expect(api.prayersStore.single['title'], 'Peace at work');
      expect(api.prayersStore.single['body'], 'Please help me stay calm.');
      expect(api.prayerSaveCalls, 2);
      expect(api.prayerSaveKeys.first, api.prayerSaveKeys.last);
    },
  );

  testWidgets(
    'an edited retry saves normally when the first attempt stored nothing',
    (tester) async {
      final api = await openJournal(tester);
      api.saveFailure = _failure();
      await fillPrayer(tester, 'Peace at work', 'Please help me stay calm.');
      await tester.tap(find.text('Save prayer'));
      await tester.pumpAndSettle();
      expect(api.prayersStore, isEmpty);

      // Nothing was stored, so the reused key is still free and the edited draft saves as new.
      await tester.enterText(
        find.byType(TextFormField).at(0),
        'Peace at work today',
      );
      await tester.enterText(
        find.byType(TextFormField).at(1),
        'Please help me stay calm in the meeting.',
      );
      api.saveFailure = null;
      await tester.tap(find.text('Save prayer'));
      await tester.pumpAndSettle();

      expect(find.text('New prayer'), findsNothing);
      expect(api.prayersStore, hasLength(1));
      expect(api.prayersStore.single['title'], 'Peace at work today');
      expect(
        api.prayersStore.single['body'],
        'Please help me stay calm in the meeting.',
      );
      expect(api.prayerSaveKeys.first, api.prayerSaveKeys.last);
    },
  );

  testWidgets('journal-full keeps the draft and explains the cap', (
    tester,
  ) async {
    final api = await openJournal(tester);
    api.saveFailure = _failure(status: 403);
    await fillPrayer(tester, 'One more prayer', 'A long day ahead.');

    await tester.tap(find.text('Save prayer'));
    await tester.pumpAndSettle();

    expect(find.text('New prayer'), findsOneWidget);
    expect(fieldText(tester, 0), 'One more prayer');
    expect(fieldText(tester, 1), 'A long day ahead.');
    expect(find.byKey(const Key('prayer-save-error')), findsOneWidget);
    expect(find.textContaining('journal is full'), findsOneWidget);
    expect(find.textContaining('10 active prayers'), findsOneWidget);
    expect(api.prayersStore, isEmpty);
  });

  testWidgets('a timeout preserves the draft for another attempt', (
    tester,
  ) async {
    final api = await openJournal(tester);
    api.saveFailure = DioException(
      requestOptions: RequestOptions(path: '/v1/prayers'),
      type: DioExceptionType.receiveTimeout,
    );
    await fillPrayer(tester, 'Evening prayer', 'Thank you for today.');

    await tester.tap(find.text('Save prayer'));
    await tester.pumpAndSettle();

    expect(fieldText(tester, 0), 'Evening prayer');
    expect(fieldText(tester, 1), 'Thank you for today.');
    expect(find.byKey(const Key('prayer-save-error')), findsOneWidget);
    expect(api.prayersStore, isEmpty);
  });
}
