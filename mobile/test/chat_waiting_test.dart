// Focused Chat waiting state, stall recovery and read-aloud wiring. MOCKED:
// fake Worker and fake speech engine.
import 'dart:async';

import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/read_aloud.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'read_aloud_test.dart' show FakeSpeechEngine;
import 'support/fakes.dart';

class _SlowWorker extends FakeWorkerApi {
  final List<Completer<Json>> pending = [];

  @override
  Future<Json> chat(
    String message, {
    String? conversationId,
    String? mood,
    String? language,
    String? clientTurnId,
  }) {
    chatCalls++;
    final completer = Completer<Json>();
    pending.add(completer);
    return completer.future;
  }
}

void main() {
  late FakeSpeechEngine engine;

  Future<_SlowWorker> pump(
    WidgetTester tester, {
    bool reducedMotion = false,
  }) async {
    final api = _SlowWorker();
    engine = FakeSpeechEngine();
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(disableAnimations: reducedMotion),
        child: ProviderScope(
          overrides: [
            workerApiProvider.overrideWith((ref) => api),
            streamTextChatProvider.overrideWithValue(false),
            speechEngineProvider.overrideWithValue(engine),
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
      ),
    );
    await tester.pumpAndSettle();
    return api;
  }

  Json reply(String text) => {'reply': text, 'conversationId': 'c1'};

  testWidgets('slow reply: waiting bead, stall recovery, late reply still '
      'lands once', (tester) async {
    final api = await pump(tester);
    await tester.enterText(find.byType(TextField), 'Why do I feel far away?');
    await tester.tap(find.byTooltip('Send message'));
    await tester.pump();
    expect(find.byKey(const Key('chat-waiting-bead')), findsOneWidget);
    expect(find.bySemanticsLabel('Companion is replying'), findsOneWidget);

    // Typing stays responsive while waiting.
    await tester.enterText(find.byType(TextField), 'next thought');
    await tester.pump(const Duration(seconds: 21));
    expect(find.text('Taking longer than usual.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('chat-stop-waiting')));
    await tester.pump();
    expect(find.byKey(const Key('chat-waiting-bead')), findsNothing);
    expect(find.byKey(const Key('chat-retry')), findsOneWidget);

    // The original reply arrives after all: accepted, no duplicate bubble.
    api.pending.single.complete(reply('You are not alone.'));
    await tester.pumpAndSettle();
    expect(find.text('You are not alone.'), findsOneWidget);
    expect(find.text('Why do I feel far away?'), findsOneWidget);
    expect(find.byKey(const Key('chat-retry')), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'next thought',
    );
  });

  testWidgets('reduced motion keeps the waiting bead still', (tester) async {
    await pump(tester, reducedMotion: true);
    await tester.enterText(find.byType(TextField), 'Hello');
    await tester.tap(find.byTooltip('Send message'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(find.byKey(const Key('chat-waiting-bead')), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('read aloud plays one reply at a time and stops on Home', (
    tester,
  ) async {
    final api = await pump(tester);
    for (final (i, text) in ['First answer.', 'Second answer.'].indexed) {
      await tester.enterText(find.byType(TextField), 'Q$i');
      await tester.tap(find.byTooltip('Send message'));
      await tester.pump();
      api.pending.last.complete(reply(text));
      await tester.pumpAndSettle();
    }
    // Completed assistant replies keep Share and three-dot overflow visible;
    // Read aloud lives inside the overflow menu, with an inline Stop button
    // shown while reading.
    expect(find.byTooltip('Share'), findsNWidgets(2));
    final moreButtons = find.byTooltip('More actions');
    expect(moreButtons, findsNWidgets(2));
    await tester.tap(moreButtons.first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Read aloud'));
    await tester.pumpAndSettle();
    expect(engine.spoken, ['First answer.']);
    expect(find.byTooltip('Stop reading aloud'), findsOneWidget);

    await tester.tap(moreButtons.last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Read aloud'));
    await tester.pumpAndSettle();
    expect(engine.spoken.last, 'Second answer.');
    expect(engine.stops, 1, reason: 'the first one stopped');
    expect(find.byTooltip('Stop reading aloud'), findsOneWidget);

    // Back to Home stops it.
    await tester.tap(find.byKey(const Key('chat-back-home')));
    await tester.pumpAndSettle();
    expect(engine.stops, 2);
  });
}
