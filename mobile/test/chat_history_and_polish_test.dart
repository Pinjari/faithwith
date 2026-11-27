// Focused regression coverage for chat timestamps, history ordering, visible
// Share + overflow actions, persistent active reaction state, non-repeating
// follow-up questions, floating nav accessibility, Settings haptics, and
// Privacy notice separation. MOCKED: fake Worker and audio engine; widget tests.
import 'dart:async';

import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/chat_time.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_haptics.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/reply_feedback.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/reply_actions.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';
import 'support/navigation_helpers.dart';

class _HistoryWorker extends FakeWorkerApi {
  _HistoryWorker(this.history);

  final Json history;
  bool failNextChat = false;

  @override
  Future<Json> recentChat() async => history;

  @override
  Future<Json> chat(
    String message, {
    String? conversationId,
    String? mood,
    String? language,
    String? clientTurnId,
  }) async {
    if (failNextChat) {
      failNextChat = false;
      throw Exception('network blip');
    }
    final res = await super.chat(
      message,
      conversationId: conversationId,
      mood: mood,
      language: language,
      clientTurnId: clientTurnId,
    );
    return {
      ...res,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
    };
  }
}

void main() {
  group('chat time formatting and UTC SQLite parsing', () {
    test('parseServerTimestamp converts SQLite UTC datetime without Z to local', () {
      final parsed = parseServerTimestamp('2026-11-24 23:30:00');
      expect(parsed, isNotNull);
      expect(parsed!.isUtc, isFalse);
      expect(
        parsed.toUtc(),
        DateTime.utc(2026, 11, 24, 23, 30, 0),
      );
    });

    test('formatChatDateSeparator handles Today, Yesterday, same year, and prior year', () {
      final now = DateTime(2026, 11, 25, 14, 0);
      expect(
        formatChatDateSeparator(DateTime(2026, 11, 25, 9, 15), now: now),
        'Today',
      );
      expect(
        formatChatDateSeparator(DateTime(2026, 11, 24, 22, 5), now: now),
        'Yesterday',
      );
      expect(
        formatChatDateSeparator(DateTime(2026, 10, 3, 8, 0), now: now),
        'Oct 3',
      );
      expect(
        formatChatDateSeparator(DateTime(2025, 12, 25, 8, 0), now: now),
        'Dec 25, 2025',
      );
    });
  });

  group('chat history ordering, reply actions, and follow-ups', () {
    testWidgets(
      'restored undated messages show Earlier conversation cleanly, preserve order across retry, and follow-ups do not repeat asked prompts',
      (tester) async {
        final api = _HistoryWorker({
          'conversationId': 'conv-restored',
          'messages': [
            {'role': 'user', 'content': 'Why does God allow suffering?'},
            {
              'role': 'assistant',
              'content': 'Restored guidance on suffering.',
              'citations': <Json>[],
            },
          ],
        });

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

        await openMenuItem(tester, 'Continue last chat');
        expect(find.byKey(const Key('chat-date-earlier')), findsOneWidget);
        expect(find.text('Why does God allow suffering?'), findsOneWidget);
        expect(find.text('Restored guidance on suffering.'), findsOneWidget);

        // Fail then retry a new turn: order stays chronological under Today.
        api.failNextChat = true;
        await tester.enterText(
          find.byType(TextField),
          'How do I forgive someone?',
        );
        await tester.tap(find.byTooltip('Send message'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('chat-retry')), findsOneWidget);

        await tester.tap(find.byKey(const Key('chat-retry')));
        await tester.pumpAndSettle();

        expect(find.text('Today'), findsOneWidget);
        final firstY = tester.getTopLeft(
          find.text('Restored guidance on suffering.'),
        ).dy;
        final secondY = tester.getTopLeft(
          find.text('How do I forgive someone?'),
        ).dy;
        expect(secondY, greaterThan(firstY));

        // Previously asked question should never be repeated in follow-up chips.
        expect(
          find.descendant(
            of: find.byKey(const Key('followup-carousel')),
            matching: find.text('Why does God allow suffering?'),
          ),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Share and three-dot overflow remain visible; reaction state toggles cleanly per reply; Report writes after Worker confirmation',
      (tester) async {
        final api = _HistoryWorker({'conversationId': null, 'messages': <Json>[]});
        final reports = <ReplyReport>[];
        final gate = Completer<String>();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              workerApiProvider.overrideWith((ref) => api),
              replyReportSenderProvider.overrideWith(
                (ref) => (report) {
                  reports.add(report);
                  return gate.future;
                },
              ),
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

        await tester.enterText(find.byType(TextField), 'How do I pray?');
        await tester.tap(find.byTooltip('Send message'));
        await tester.pumpAndSettle();

        expect(find.byTooltip('Share'), findsOneWidget);
        await tester.tap(find.byTooltip('More actions'));
        await tester.pumpAndSettle();
        expect(find.text('Copy'), findsOneWidget);
        expect(find.text('Read aloud'), findsOneWidget);
        expect(find.text('Like'), findsOneWidget);
        expect(find.text('Dislike'), findsOneWidget);
        expect(find.text('Report'), findsOneWidget);

        // Select Like -> dismiss sheet -> visible active reaction state on that reply.
        await tester.tap(find.text('Like'));
        await tester.pumpAndSettle();
        final dynamic appState = tester.state(find.byType(WidgetsApp));
        expect(await appState.didPopRoute(), isTrue);
        await tester.pumpAndSettle();
        expect(find.byTooltip('Remove like'), findsOneWidget);

        // Toggle back off via the inline active reaction button.
        await tester.tap(find.byTooltip('Remove like'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Remove like'), findsNothing);

        // Report sends to Worker and shows success only after confirmation.
        await tester.tap(find.byTooltip('More actions'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Report'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('report-reason-theology')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('report-review')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('report-send')));
        await tester.pump();
        expect(find.byKey(const Key('report-sent')), findsNothing);
        expect(reports, hasLength(1));
        gate.complete('rep_test');
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('report-sent')), findsOneWidget);
      },
    );
  });

  group('floating navigation, Settings haptics, and Privacy placement', () {
    testWidgets(
      'floating nav handles small screen and large text without overflow; Settings haptics syncs with driver',
      (tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 1.6;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        final hapticsStore = InMemoryLiveCallHapticsPreference();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              workerApiProvider.overrideWith((ref) => FakeWorkerApi()),
              liveCallEnabledProvider.overrideWith((ref) => true),
              liveCallHapticsPreferenceProvider.overrideWith(
                (ref) => hapticsStore,
              ),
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

        await tester.tap(find.byTooltip('Menu'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('floating-nav-menu')), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(find.text('Settings').last);
        await tester.pumpAndSettle();

        final toggle = find.byKey(const Key('settings-live-call-haptics'));
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(await hapticsStore.enabled(), isFalse);

        final voicePrivacy = find.byKey(const Key('settings-voice-privacy'));
        await tester.ensureVisible(voicePrivacy);
        await tester.tap(voicePrivacy);
        await tester.pumpAndSettle();
        expect(find.text('How your voice is handled'), findsOneWidget);
      },
    );

    testWidgets(
      'chat messages hide clock time by default and reveal it for 2 seconds on tap',
      (tester) async {
        final now = DateTime.now();
        final expectedTime = formatLocalTime(now);
        final api = _HistoryWorker({'conversationId': null, 'messages': <Json>[]});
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

        await tester.enterText(find.byType(TextField), 'How do I pray?');
        await tester.tap(find.byTooltip('Send message'));
        await tester.pumpAndSettle();

        // Day separator stays visible, but per-message clock time is hidden.
        expect(find.text('Today'), findsOneWidget);
        expect(find.text(expectedTime), findsNothing);

        // Tapping the user message reveals its timestamp for 2 seconds.
        await tester.tap(find.text('How do I pray?'));
        await tester.pump();
        expect(find.text(expectedTime), findsOneWidget);

        // Tapping again resets the 2-second window before expiry.
        await tester.pump(const Duration(milliseconds: 1500));
        expect(find.text(expectedTime), findsOneWidget);
        await tester.tap(find.text('How do I pray?'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 1000));
        expect(find.text(expectedTime), findsOneWidget);

        // Once 2 seconds elapse from the last tap, it hides again.
        await tester.pump(const Duration(milliseconds: 1050));
        await tester.pumpAndSettle();
        expect(find.text(expectedTime), findsNothing);

        // Tapping the assistant reply reveals its timestamp for 2 seconds.
        await tester.tap(find.text(FakeWorkerApi.normalReply));
        await tester.pump();
        expect(find.text(expectedTime), findsOneWidget);
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(find.text(expectedTime), findsNothing);
      },
    );
  });
}
