import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/companion_screen.dart';
import 'package:christian_companion_app/features/photo_study_card.dart';
import 'package:christian_companion_app/features/reply_bubble.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';

void main() {
  testWidgets('the Companion photo action opens camera and gallery choices', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          workerApiProvider.overrideWith((ref) => FakeWorkerApi()),
          firstUseNoticeStoreProvider.overrideWith(
            (ref) => InMemoryFirstUseNoticeStore(seen: true),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: CompanionScreen())),
      ),
    );
    await tester.pumpAndSettle();

    // Quiet Home has no Bible photo study card.
    expect(find.text('Bible photo study'), findsNothing);

    // Focusing Chat reveals the photo study trigger in the composer.
    await tester.enterText(find.byType(TextField), 'Help me study Psalm 23');
    await tester.tap(find.byTooltip('Send message'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Study a Bible photo'));
    await tester.pumpAndSettle();

    expect(find.text('Take a photo'), findsOneWidget);
    expect(find.text('Choose a photo'), findsOneWidget);
  });

  Future<void> pumpCard(
    WidgetTester tester,
    FakeWorkerApi api, {
    required String extractedText,
    required List<String> candidates,
    String reply = FakeWorkerApi.photoReply,
    VoidCallback? onRetake,
    VoidCallback? onChooseAnother,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [workerApiProvider.overrideWith((ref) => api)],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PhotoStudyCard(
                details: {
                  'conversationId': 'test-conversation',
                  'reply': reply,
                  'extractedText': extractedText,
                  'passageCandidates': candidates,
                },
                onRetake: onRetake ?? () {},
                onChooseAnother: onChooseAnother ?? () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'a clear page shows OCR, then the exact labeled BSB after confirm',
    (tester) async {
      final api = FakeWorkerApi();
      await pumpCard(
        tester,
        api,
        extractedText: 'Psalm 23:1\nThe LORD is my shepherd; I shall not want.',
        candidates: ['Psalm 23:1'],
      );

      // The extracted text and a retake option are visible before confirmation.
      expect(find.byKey(const Key('photo-extracted-text')), findsOneWidget);
      expect(find.textContaining('The LORD is my shepherd'), findsOneWidget);
      expect(find.byKey(const Key('photo-retake')), findsOneWidget);
      expect(find.byKey(const Key('photo-choose-another')), findsOneWidget);
      // No Scripture card until the user confirms.
      expect(find.byType(CitationCard), findsNothing);

      await tester.tap(find.byKey(const Key('passage-confirm')));
      await tester.pumpAndSettle();

      expect(find.byType(CitationCard), findsOneWidget);
      final card = tester.widget<CitationCard>(find.byType(CitationCard));
      expect(card.reference, 'Psalm 23:1');
      expect(card.translation, 'BSB');
      expect(card.excerpt, FakeWorkerApi.bsbPsalm);
      expect(
        find.byKey(const Key('photo-bsb-translation-note')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('passage-unverified')), findsNothing);
      // The generated explanation is still separate from the Scripture card.
      expect(find.text(FakeWorkerApi.photoReply), findsOneWidget);
      expect(find.textContaining('not Scripture'), findsOneWidget);
    },
  );

  testWidgets(
    'a wrong or ambiguous match shows unverified and omits the card',
    (tester) async {
      final api = FakeWorkerApi();
      await pumpCard(
        tester,
        api,
        extractedText: 'Psalm 23:9 is not printed on this local page.',
        candidates: ['Psalm 23:9'],
      );

      await tester.tap(find.byKey(const Key('passage-confirm')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('passage-unverified')), findsOneWidget);
      expect(find.byType(CitationCard), findsNothing);
      expect(find.textContaining('not verified'), findsOneWidget);
    },
  );

  testWidgets('an unreadable-format reference can be corrected by hand', (
    tester,
  ) async {
    final api = FakeWorkerApi();
    await pumpCard(
      tester,
      api,
      extractedText: 'Some notes without a reference.',
      candidates: const [],
    );

    await tester.enterText(
      find.byKey(const Key('passage-reference-field')),
      'Psalm 23:1',
    );
    await tester.tap(find.byKey(const Key('passage-confirm')));
    await tester.pumpAndSettle();

    expect(find.byType(CitationCard), findsOneWidget);
    expect(find.byKey(const Key('passage-unverified')), findsNothing);
  });

  testWidgets(
    'a page from another translation still renders verified BSB text apart from it',
    (tester) async {
      final api = FakeWorkerApi();
      const printed =
          'The LORD is my shepherd, I lack nothing. (NIV wording on the page)';
      await pumpCard(
        tester,
        api,
        extractedText: printed,
        candidates: ['Psalm 23:1'],
      );

      expect(find.textContaining('I lack nothing'), findsOneWidget);

      await tester.tap(find.byKey(const Key('passage-confirm')));
      await tester.pumpAndSettle();

      final card = tester.widget<CitationCard>(find.byType(CitationCard));
      expect(card.excerpt, FakeWorkerApi.bsbPsalm);
      expect(card.excerpt, isNot(contains('I lack nothing')));
      expect(
        find.byKey(const Key('photo-bsb-translation-note')),
        findsOneWidget,
      );
      expect(find.textContaining('may differ'), findsOneWidget);
    },
  );

  testWidgets('retake and choose-another are offered', (tester) async {
    var retakes = 0;
    var picks = 0;
    await pumpCard(
      tester,
      FakeWorkerApi(),
      extractedText: 'Psalm 23:1',
      candidates: ['Psalm 23:1'],
      onRetake: () => retakes++,
      onChooseAnother: () => picks++,
    );

    await tester.tap(find.byKey(const Key('photo-retake')));
    await tester.tap(find.byKey(const Key('photo-choose-another')));
    expect(retakes, 1);
    expect(picks, 1);
  });
}
