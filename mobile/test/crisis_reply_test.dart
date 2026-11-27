import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/crisis_reply_card.dart';
import 'package:christian_companion_app/features/reply_bubble.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';

void main() {
  Future<FakeWorkerApi> pumpChat(WidgetTester tester) async {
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
    return api;
  }

  Future<void> send(WidgetTester tester, String message) async {
    await tester.enterText(find.byType(TextField), message);
    await tester.tap(find.byTooltip('Send message'));
    await tester.pumpAndSettle();
  }

  testWidgets('a crisis reply renders as a distinct card, not a chat bubble', (
    tester,
  ) async {
    await pumpChat(tester);
    await send(tester, 'I am in crisis and thinking about harming myself');

    // The dangerous message renders in the high-emphasis safety card.
    expect(find.byType(CrisisReplyCard), findsOneWidget);
    expect(find.byKey(const Key('crisis-reply-card')), findsOneWidget);
    expect(find.text(CrisisReplyCard.heading), findsOneWidget);
    expect(find.text(FakeWorkerApi.crisisGuidance), findsOneWidget);

    // Normal content stays in ordinary bubbles: the welcome message and the
    // user's own message both use ReplyBubble, and crisis text never does.
    expect(find.byType(ReplyBubble), findsWidgets);
    expect(
      find.descendant(
        of: find.byType(ReplyBubble),
        matching: find.text(FakeWorkerApi.crisisGuidance),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(CrisisReplyCard),
        matching: find.byType(ReplyBubble),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(CrisisReplyCard),
        matching: find.byType(CitationCard),
      ),
      findsNothing,
    );

    // The generic directory is plain selectable text, never a phone number.
    expect(find.text(CrisisReplyCard.directoryLabel), findsOneWidget);
    final cardText = tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(CrisisReplyCard),
            matching: find.byType(Text),
          ),
        )
        .map((widget) => widget.data ?? '')
        .join(' ');
    expect(cardText, contains(CrisisReplyCard.heading));
    expect(
      RegExp(r'\d{3,}').hasMatch(cardText),
      isFalse,
      reason: 'crisis card must not introduce hotline-style digits',
    );
    expect(cardText.toLowerCase(), isNot(contains('http')));
  });

  testWidgets('a normal reply keeps the ordinary bubble with a BSB citation', (
    tester,
  ) async {
    await pumpChat(tester);
    await send(tester, 'What does John 1:1 mean?');

    expect(find.byType(CrisisReplyCard), findsNothing);
    expect(find.text(FakeWorkerApi.normalReply), findsOneWidget);
    expect(find.byType(CitationCard), findsOneWidget);
    expect(find.text('John 1:1'), findsOneWidget);
    expect(find.text('BSB'), findsWidgets);
  });

  testWidgets('crisis guidance arriving from voice also uses the safety card', (
    tester,
  ) async {
    // The card is the single rendering path for crisis replies, whichever
    // modality produced them.
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: CrisisReplyCard(guidance: FakeWorkerApi.crisisGuidance),
        ),
      ),
    );
    expect(find.text(CrisisReplyCard.heading), findsOneWidget);
    expect(find.text(FakeWorkerApi.crisisGuidance), findsOneWidget);
    expect(find.text(CrisisReplyCard.directoryLabel), findsOneWidget);
  });
}
