import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';
import 'support/navigation_helpers.dart';

void main() {
  testWidgets('signed-in Chat requires consent and confirms history deletion', (
    tester,
  ) async {
    final api = _ChatPrivacyWorker();
    final notice = InMemoryFirstUseNoticeStore();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          workerApiProvider.overrideWith((ref) => api),
          streamTextChatProvider.overrideWithValue(false),
          firstUseNoticeStoreProvider.overrideWith((ref) => notice),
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

    final composer = find.byType(TextField);
    final send = find.byTooltip('Send message');
    await tester.enterText(composer, 'Hello');
    await tester.tap(send, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(api.chatCalls, 0);
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is IconButton && widget.tooltip == 'Send message',
            ),
          )
          .onPressed,
      isNull,
    );

    final consent = find.text('Allow and continue');
    final age = find.text('I am 18 or older');
    await tester.ensureVisible(age);
    await tester.tap(age);
    await tester.pumpAndSettle();
    await tester.ensureVisible(consent);
    await tester.tap(consent);
    await tester.pumpAndSettle();
    expect(await notice.seen(), isTrue);
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(api.chatCalls, 1);
    expect(find.text(FakeWorkerApi.normalReply), findsOneWidget);

    // Sending focuses Chat; back to Home brings the navigation back.
    await tester.tap(find.byKey(const Key('chat-back-home')));
    await tester.pumpAndSettle();
    // Chat privacy now lives in Settings → Privacy.
    await openMenuItem(tester, 'Settings');
    final privacy = find.byKey(const Key('settings-chat-privacy'));
    await tester.ensureVisible(privacy);
    await tester.pumpAndSettle();
    await tester.tap(privacy);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(api.deleteCalls, 0);
    await tester.tap(privacy);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete Chat history'));
    await tester.pumpAndSettle();
    expect(api.deleteCalls, 1);
    await openHome(tester);
    expect(find.text(FakeWorkerApi.normalReply), findsNothing);
  });

  testWidgets('first-use notice appears once and stays dismissed', (
    tester,
  ) async {
    final store = InMemoryFirstUseNoticeStore();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          firstUseNoticeStoreProvider.overrideWith((ref) => store),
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

    expect(find.text('Before you begin'), findsOneWidget);
    expect(
      find.textContaining('not a pastor, doctor, or therapist'),
      findsOneWidget,
    );
    expect(
      find.textContaining('not a substitute for your church'),
      findsOneWidget,
    );
    expect(find.textContaining('AI can be wrong'), findsOneWidget);

    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();

    expect(find.text('Before you begin'), findsNothing);
    expect(await store.seen(), isTrue);

    // Navigating away and back does not resurface the notice.
    await openMenuItem(tester, 'Prayer Journal');
    await openHome(tester);
    expect(find.text('Before you begin'), findsNothing);
  });

  testWidgets(
    'a store that already saw the notice keeps the chat uncluttered',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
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

      expect(find.text('Before you begin'), findsNothing);
      expect(find.byKey(const Key('home-greeting')), findsOneWidget);
      expect(find.text('Daily check-in'), findsNothing);
    },
  );

  testWidgets('the default file store degrades safely without plugins', (
    tester,
  ) async {
    // No notice-store override: exercises FileFirstUseNoticeStore, whose
    // storage lookup is bounded and falls back to memory when path_provider is
    // absent. Onboarding is marked complete so the story never covers it.
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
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
    // Let the bounded storage lookup fall back to memory.
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    expect(find.text('Before you begin'), findsOneWidget);
    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();
    expect(find.text('Before you begin'), findsNothing);
    // Let the bounded storage lookup fall back so no timer outlives the test.
    await tester.pump(const Duration(seconds: 3));
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('the notice does not block the offline preview', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          firstUseNoticeStoreProvider.overrideWith(
            (ref) => InMemoryFirstUseNoticeStore(),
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

    expect(find.text('Before you begin'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Hello while offline');
    await tester.tap(find.byTooltip('Send message'));
    await tester.pumpAndSettle();
    expect(find.text('Hello while offline'), findsOneWidget);
  });

  testWidgets('the first-use notice names Gemini', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          workerApiProvider.overrideWith((ref) => FakeWorkerApi()),
          firstUseNoticeStoreProvider.overrideWith(
            (ref) => InMemoryFirstUseNoticeStore(),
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

    expect(
      find.textContaining("Google's Gemini AI service"),
      findsOneWidget,
    );
    expect(find.textContaining('Anthropic or OpenAI'), findsOneWidget);
  });
}

class _ChatPrivacyWorker extends FakeWorkerApi {
  int deleteCalls = 0;

  @override
  Future<void> deleteChatHistory() async => deleteCalls++;
}
