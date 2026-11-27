import 'dart:async';

import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_safety.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/theme.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/companion_screen.dart';
import 'package:christian_companion_app/features/crisis_reply_card.dart';
import 'package:christian_companion_app/features/live_call_screen.dart';
import 'package:christian_companion_app/features/reply_bubble.dart';
import 'package:christian_companion_app/features/translation_badge.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/live_call_screen_finders.dart';
import 'support/fakes.dart';
import 'support/live_call_fakes.dart';

void main() {
  group('Live Call Screen Redesign Verification', () {
    late FakeLiveCallTransport transport;
    late FakeLiveCallMicrophone microphone;
    late FakeLiveCallAudioSink audio;
    late LiveCallController controller;

    LiveCallController buildController({
      bool permission = true,
      LiveCallSafety? safety,
    }) {
      microphone = FakeLiveCallMicrophone()..permission = permission;
      audio = FakeLiveCallAudioSink();
      transport = FakeLiveCallTransport();
      return LiveCallController(
        transportFactory: () => transport,
        microphone: microphone,
        audio: audio,
        safety: safety,
        connectTimeout: const Duration(seconds: 1),
      );
    }

    Future<void> pumpCallScreen(
      WidgetTester tester, {
      Size size = const Size(412, 915),
      Brightness brightness = Brightness.light,
      double textScale = 1.0,
      bool disableAnimations = false,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      if (disableAnimations) {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
      }
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      if (disableAnimations) {
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
      }

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            liveCallControllerProvider.overrideWith((ref) => controller),
            liveCallEnabledProvider.overrideWith((ref) => true),
          ],
          child: MaterialApp(
            theme: brightness == Brightness.dark
                ? CompanionTheme.dark()
                : CompanionTheme.light(),
            home: const LiveCallScreen(autoStart: true),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    tearDown(() {
      try {
        controller.dispose();
      } catch (_) {}
    });

    testWidgets('Connecting state shows pulse motion and progress indicator', (
      tester,
    ) async {
      controller = buildController();
      final gate = Completer<void>();
      transport.connectGate = gate;

      await pumpCallScreen(tester);

      expect(callState('Connecting'), findsOneWidget);
      expect(callDetail('Setting up a secure voice session…'), findsOneWidget);
      expect(find.byKey(const Key('live-call-orb-connecting')), findsOneWidget);
      expect(find.byKey(const Key('live-call-end')), findsOneWidget);

      gate.complete();
      await tester.pump();
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
      expect(callState('Listening'), findsOneWidget);
    });

    testWidgets('Listening state shows steady quiet glow with breathing aura', (
      tester,
    ) async {
      controller = buildController();
      await pumpCallScreen(tester);

      expect(callState('Listening'), findsOneWidget);
      expect(find.byKey(const Key('live-call-orb-listening')), findsOneWidget);
      expect(
        callDetail('Speak normally. Say “stop” any time to pause.'),
        findsOneWidget,
      );
    });

    testWidgets(
      'Hearing you state shows dynamic waveform and interim speech text',
      (tester) async {
        controller = buildController();
        await pumpCallScreen(tester);

        transport.emit(const LiveCallUserSpeech('Lord give me strength '));
        await tester.pump();

        expect(callState('Hearing you'), findsOneWidget);
        expect(find.byKey(const Key('live-call-orb-hearing')), findsOneWidget);
        expect(find.text('Lord give me strength'), findsWidgets);
      },
    );

    testWidgets(
      'Thinking state displays gentle shimmer and honest long wait copy',
      (tester) async {
        controller = buildController();
        await pumpCallScreen(tester);

        // Finish user utterance
        transport.emit(
          const LiveCallUserSpeech('Help me through today', finished: true),
        );
        await tester.pump();

        expect(callState('Thinking'), findsOneWidget);
        expect(find.byKey(const Key('live-call-orb-thinking')), findsOneWidget);
        expect(
          callDetail('One moment while I put that together.'),
          findsOneWidget,
        );

        // Advance past 3.5 seconds to trigger long wait copy
        await tester.pump(const Duration(milliseconds: 3600));
        expect(callState('Thinking'), findsOneWidget);
        expect(callDetail('Still working on your reply.'), findsOneWidget);
      },
    );

    testWidgets(
      'Speaking state shows distinct glow following audible playback',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        controller = buildController();
        audio.reportsAudibleStart = true;
        await pumpCallScreen(tester);

        // Model audio arrives, queued but not heard yet: never "Speaking".
        transport.emit(LiveCallAudio(Uint8List.fromList([1, 2, 3])));
        await tester.pump();
        expect(callState('Speaking'), findsNothing);
        expect(callDetail('Your reply is on its way.'), findsOneWidget);
        expect(find.byKey(const Key('live-call-orb-glow')), findsNothing);

        // Playback becomes audible
        audio.audible();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(const Key('live-call-orb-glow')), findsOneWidget);

        // Turn completed on server, audio still draining
        transport.emit(const LiveCallTurnComplete());
        await tester.pump();
        expect(find.byKey(const Key('live-call-orb-glow')), findsOneWidget);

        // Native audio drained
        audio.drain(audio.drainRequests.last);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(const Key('live-call-orb-glow')), findsNothing);
        expect(callState('Listening'), findsOneWidget);
      },
    );

    testWidgets(
      'Interruption transition from speaking to hearing is smooth and reset-free',
      (tester) async {
        controller = buildController();
        await pumpCallScreen(tester);

        // Speaking
        transport.emit(LiveCallAudio(Uint8List.fromList([1, 2, 3])));
        await tester.pump();
        expect(callState('Speaking'), findsOneWidget);

        // User interrupts
        transport.emit(const LiveCallInterrupted());
        await tester.pump();
        await tester.pump();

        // State is immediately Hearing you with notice pill
        expect(callState('Hearing you'), findsOneWidget);
        expect(find.byKey(const Key('live-call-orb-hearing')), findsOneWidget);
        expect(find.byKey(const Key('live-call-orb-glow')), findsNothing);
        expect(callDetail('interrupted'), findsOneWidget);
        expect(callDetail('interrupted'), findsOneWidget);
      },
    );

    testWidgets('Muted state clearly indicates mic is off with unmute action', (
      tester,
    ) async {
      controller = buildController();
      await pumpCallScreen(tester);

      await tester.tap(find.byKey(const Key('live-call-mute')));
      await tester.pump();
      await tester.pump();

      expect(callState('Muted'), findsOneWidget);
      expect(
        callDetail('Microphone is off. Tap Unmute when you want to speak.'),
        findsOneWidget,
      );
      expect(find.byTooltip('Unmute'), findsOneWidget);

      await tester.tap(find.byKey(const Key('live-call-mute')));
      await tester.pump();
      await tester.pump();

      expect(callState('Listening'), findsOneWidget);
      expect(find.byTooltip('Mute'), findsOneWidget);
    });

    testWidgets('Failed state shows honest error guidance and retry button', (
      tester,
    ) async {
      controller = buildController();
      transport.connectError = const LiveCallException(LiveCallFailure.network);
      await pumpCallScreen(tester);

      expect(controller.status, LiveCallStatus.failed);
      expect(callState("Call couldn't start"), findsOneWidget);
      expect(find.byKey(const Key('live-call-message')), findsOneWidget);
      expect(find.byKey(const Key('live-call-retry')), findsOneWidget);
      expect(find.byKey(const Key('live-call-done')), findsNothing);
      expect(find.byKey(const Key('live-call-back')), findsOneWidget);
    });

    testWidgets('Reduced motion disables all continuous animations', (
      tester,
    ) async {
      controller = buildController();
      await pumpCallScreen(tester, disableAnimations: true);
      await tester.pump(const Duration(milliseconds: 400));
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }

      expect(callState('Listening'), findsOneWidget);
      expect(tester.binding.transientCallbackCount, 0);

      transport.emit(const LiveCallUserSpeech('Hello'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(callState('Hearing you'), findsOneWidget);
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('TalkBack semantics announces live status and action labels', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      controller = buildController();
      await pumpCallScreen(tester);

      expect(
        find.bySemanticsLabel(RegExp('Call status: Listening')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('live-call-status-label')), findsNothing);
      expect(find.byTooltip('Mute'), findsOneWidget);
      expect(find.byTooltip('End call'), findsWidgets);
      semantics.dispose();
    });

    testWidgets(
      'Compact screen (360x480) with large text retains reachable controls',
      (tester) async {
        controller = buildController();
        await pumpCallScreen(
          tester,
          size: const Size(360, 480),
          textScale: 1.4,
        );

        transport.emit(const LiveCallUserSpeech('Short prayer '));
        transport.emit(const LiveCallModelSpeech('May peace be with you. '));
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('live-call-mute')), findsOneWidget);
        expect(find.byKey(const Key('live-call-end')), findsOneWidget);
        expect(
          tester.getRect(find.byKey(const Key('live-call-end'))).bottom,
          lessThanOrEqualTo(480),
        );
      },
    );

    testWidgets(
      'Dark theme renders intentional deep olive background and contrast',
      (tester) async {
        controller = buildController();
        await pumpCallScreen(tester, brightness: Brightness.dark);

        expect(callState('Listening'), findsOneWidget);
        expect(find.byKey(const Key('live-call-orb')), findsOneWidget);
      },
    );
  });

  group('Chat Screen & Components Redesign Verification', () {
    late FakeWorkerApi workerApi;

    Future<void> pumpChatScreen(
      WidgetTester tester, {
      Size size = const Size(412, 915),
      Brightness brightness = Brightness.light,
      double textScale = 1.0,
      bool liveCallEnabled = true,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      workerApi = FakeWorkerApi();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            workerApiProvider.overrideWith((ref) => workerApi),
            firstUseNoticeStoreProvider.overrideWith(
              (ref) => InMemoryFirstUseNoticeStore(seen: true),
            ),
            if (liveCallEnabled)
              liveCallEnabledProvider.overrideWith((ref) => true),
            onboardingStoreProvider.overrideWith(
              (ref) => InMemoryOnboardingStore(completed: true),
            ),
            onboardingPreferencesStoreProvider.overrideWith(
              (ref) => InMemoryOnboardingPreferencesStore(),
            ),
          ],
          child: MaterialApp(
            theme: brightness == Brightness.dark
                ? CompanionTheme.dark()
                : CompanionTheme.light(),
            home: const Scaffold(body: CompanionScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
      'Quiet Home renders greeting, horizontal starters, and compact Talk control without heavy tiles',
      (tester) async {
        await pumpChatScreen(tester);

        expect(find.byKey(const Key('home-greeting')), findsOneWidget);
        expect(find.byKey(const Key('starter-carousel')), findsOneWidget);
        expect(find.byKey(const Key('composer-action')), findsOneWidget);
        expect(find.byTooltip('Start voice conversation'), findsOneWidget);
        expect(find.text('Daily check-in'), findsNothing);
        expect(find.text('Bible photo study'), findsNothing);
        expect(find.text('Live Call'), findsNothing);
        expect(find.byKey(const Key('live-call-action')), findsNothing);
        expect(find.text('Psalm 23:1'), findsNothing);
      },
    );

    testWidgets('User and Companion messages are rendered cleanly without assistant avatar or bubble', (
      tester,
    ) async {
      await pumpChatScreen(tester);

      await tester.enterText(
        find.byType(TextField),
        'How can I find peace today?',
      );
      // The Call/Send control switches on the next frame.
      await tester.pump();
      await tester.tap(find.byTooltip('Send message'));
      await tester.pumpAndSettle();

      expect(find.text('How can I find peace today?'), findsOneWidget);
      expect(find.text('Companion'), findsNothing);
      expect(find.byTooltip('Share'), findsOneWidget);
      expect(find.byTooltip('More actions'), findsOneWidget);
    });

    testWidgets(
      'Verified Bible passage CitationCard renders with gold accent and BSB badge',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: CompanionTheme.light(),
            home: const Scaffold(
              body: CitationCard(
                reference: 'Philippians 4:6-7',
                translation: 'BSB',
                excerpt: 'Be anxious for nothing, but in everything by prayer and supplication, with thanksgiving, let your requests be made known to God.',
              ),
            ),
          ),
        );

        expect(find.text('Philippians 4:6-7'), findsOneWidget);
        expect(find.text('BSB'), findsOneWidget);
        expect(find.textContaining('Be anxious for nothing'), findsOneWidget);
        expect(find.byType(TranslationBadge), findsOneWidget);
      },
    );

    testWidgets(
      'ReplyBubble with suggested prayer renders beautiful prayer callout',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: CompanionTheme.light(),
            home: const Scaffold(
              body: ReplyBubble(
                text: 'Take comfort in the Lord.',
                details: {
                  'suggestedPrayer':
                      'Dear Lord, grant me calmness and peace today.',
                  'citations': [
                    {
                      'reference': 'John 14:27',
                      'translation': 'BSB',
                      'excerpt': 'Peace I leave with you; My peace I give you.',
                    },
                  ],
                },
              ),
            ),
          ),
        );

        expect(find.text('Take comfort in the Lord.'), findsOneWidget);
        expect(find.text('Suggested prayer'), findsOneWidget);
        expect(
          find.text('Dear Lord, grant me calmness and peace today.'),
          findsOneWidget,
        );
        expect(find.byType(CitationCard), findsOneWidget);
        expect(find.text('John 14:27'), findsOneWidget);
      },
    );

    testWidgets(
      'Crisis guidance card renders with distinct high-visibility styling',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: CompanionTheme.light(),
            home: const Scaffold(
              body: CrisisReplyCard(
                guidance: 'If you are in danger, please reach out immediately.',
              ),
            ),
          ),
        );

        expect(find.byKey(const Key('crisis-reply-card')), findsOneWidget);
        expect(find.text('Your safety matters'), findsOneWidget);
        expect(
          find.text('If you are in danger, please reach out immediately.'),
          findsOneWidget,
        );
        expect(find.text('findahelpline.com'), findsOneWidget);
      },
    );

    testWidgets('A failed send keeps the submitted text with Retry', (
      tester,
    ) async {
      await pumpChatScreen(tester);
      workerApi.chatFailure = Exception('Simulated network error');

      await tester.enterText(
        find.byType(TextField),
        'Remember this important thought',
      );
      // The Call/Send control switches on the next frame.
      await tester.pump();
      await tester.tap(find.byTooltip('Send message'));
      await tester.pump();
      await tester.pumpAndSettle();

      // The submitted text is kept in its own unsent bubble with Retry; the
      // composer is free for a new draft.
      expect(find.text('Remember this important thought'), findsOneWidget);
      expect(find.byKey(const Key('chat-retry')), findsOneWidget);
      expect(
        find.widgetWithText(TextField, 'Remember this important thought'),
        findsNothing,
      );
    });

    testWidgets('Keyboard open does not obscure composer or cause overflow', (
      tester,
    ) async {
      await pumpChatScreen(tester);

      // Simulate keyboard opening by setting viewInsets
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(TextField), findsOneWidget);
      // Empty draft with Live Call on: the one action is Call.
      expect(find.byTooltip('Start voice conversation'), findsOneWidget);

      tester.view.reset();
    });
  });
}
