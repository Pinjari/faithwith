import 'dart:async';
import 'dart:typed_data';

import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_server_transport.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:christian_companion_app/core/motion.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/reply_language.dart';
import 'package:christian_companion_app/core/typing_reveal.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/live_call_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';
import 'support/live_call_fakes.dart';
import 'support/navigation_helpers.dart';

class _HistoryWorker extends FakeWorkerApi {
  @override
  Future<Json> recentChat() async => {
    'conversationId': 'prev-1',
    'messages': [
      {'role': 'user', 'content': 'Earlier question'},
      {
        'role': 'assistant',
        'content': 'Earlier saved reply that should render immediately.',
        'citations': <Json>[],
      },
    ],
  };

  @override
  Future<Json> chat(
    String message, {
    String? conversationId,
    String? mood,
    String? language,
    String? clientTurnId,
  }) async {
    chatCalls++;
    return {
      'conversationId': 'chat-1',
      'reply': 'Grace meets you gently in every quiet step today.',
      'crisis': false,
      'suggestedPrayer': null,
      'citations': <Json>[],
    };
  }
}

void main() {
  group('typing reveal helpers', () {
    test('snaps cleanly to whole words without mid-word clipping', () {
      const sample = 'Peace be with you';
      expect(revealTextAtFraction(sample, 0.0), '');
      expect(revealTextAtFraction(sample, 0.05), 'Peace');
      expect(revealTextAtFraction(sample, 0.45), 'Peace be');
      expect(revealTextAtFraction(sample, 1.0), sample);
    });

    test('handles unspaced text without splitting UTF-16 surrogates', () {
      const emoji = '\u{1F64F}\u{1F54A}\u{FE0F}';
      final len = revealWordBoundaryLength(emoji, 1);
      // Must not cut inside the leading surrogate pair (2 code units).
      expect(len, greaterThanOrEqualTo(2));
    });

    test('weights punctuation pauses heavier than spaces', () {
      const paused = 'Peace, friend. Rest now!';
      const plain = 'Peace friend Rest now';
      expect(spokenTextWeight(paused), greaterThan(spokenTextWeight(plain)));
      // Halfway through spoken weight with heavy pause after "Peace," stays early.
      final midLen = revealSpokenWordLength(paused, 0.35);
      expect(paused.substring(0, midLen), isNot(paused));
      expect(revealSpokenWordLength(paused, 1.0), paused.length);
    });

    test('delays body reveal across unshown spokenLeadText citation prefix', () {
      const lead = 'See Philippians chapter 4, verses 6 to 7. ';
      const body = 'Bring your worries to God in prayer today.';
      // While playback fraction covers only part of leadText, body stays hidden.
      expect(
        revealSpokenWordLength(body, 0.25, leadText: lead, leadDisplayLength: 0),
        0,
      );
      // After playback passes leadText, body reveals progressively to full length.
      final later = revealSpokenWordLength(
        body,
        0.8,
        leadText: lead,
        leadDisplayLength: 0,
      );
      expect(later, greaterThan(0));
      expect(later, lessThan(body.length));
      expect(
        revealSpokenWordLength(body, 1.0, leadText: lead, leadDisplayLength: 0),
        body.length,
      );
    });
  });

  group('Talk chat audio-synced word typing', () {
    test('holds queued words until audible, advances with playback progress, '
        'and freezes spoken prefix on interruption', () async {
      var now = 0;
      final transport = FakeLiveCallTransport();
      final microphone = FakeLiveCallMicrophone()..echoCancellation = true;
      final audio = FakeLiveCallAudioSink()..reportsAudibleStart = true;
      final controller = LiveCallController(
        transportFactory: () => transport,
        microphone: microphone,
        audio: audio,
        connectTimeout: const Duration(seconds: 1),
        clockMs: () => now,
      );

      await controller.start();

      // 4000 ms of 24 kHz mono PCM16 = 4000 * 48 = 192000 bytes.
      transport.emit(LiveCallAudio(Uint8List(192000), turnId: 0));
      transport.emit(
        const LiveCallModelSpeech(
          'Peace be with you always my friend today',
          turnId: 0,
        ),
      );
      transport.emit(const LiveCallTurnComplete(turnId: 0));
      await pumpEventQueue();

      // Full transcript stays in `lines`, while `visibleLines` waits for sound.
      expect(
        controller.lines.single.text,
        'Peace be with you always my friend today',
      );
      expect(
        controller.visibleLines,
        isEmpty,
        reason: 'words must not appear before audio becomes audible',
      );

      // Playback becomes audible at t=200ms, 1000ms of 4000ms played (25%).
      now = 200;
      audio.audibleCurrent();
      audio.progressCurrent(1000);
      await pumpEventQueue();

      final atQuarter = controller.visibleLines.single.text;
      expect(atQuarter, isNotEmpty);
      expect(atQuarter.length, lessThan(controller.lines.single.text.length));
      expect(atQuarter, startsWith('Peace'));

      // Advance to 2500ms of 4000ms (~62.5%).
      now = 1700;
      audio.progressCurrent(2500);
      await pumpEventQueue();
      final atMore = controller.visibleLines.single.text;
      expect(atMore.length, greaterThan(atQuarter.length));
      expect(atMore.length, lessThan(controller.lines.single.text.length));

      // Drain reveals 100%.
      audio.drain(audio.drainRequests.last);
      await pumpEventQueue();
      expect(
        controller.visibleLines.single.text,
        'Peace be with you always my friend today',
      );

      // Next turn interrupted mid-speech: unspoken tail stays hidden.
      transport.emit(LiveCallAudio(Uint8List(192000), turnId: 1));
      transport.emit(
        const LiveCallModelSpeech(
          'First spoken words and then unspoken remainder here',
          turnId: 1,
        ),
      );
      await pumpEventQueue();
      now = 3000;
      audio.audibleCurrent();
      audio.progressCurrent(800);
      await pumpEventQueue();
      final heardBeforeCut = controller.visibleLines.last.text;
      expect(heardBeforeCut, isNotEmpty);
      expect(
        heardBeforeCut.length,
        lessThan('First spoken words and then unspoken remainder here'.length),
      );

      transport.emit(const LiveCallInterrupted(turnId: 1));
      await pumpEventQueue();
      expect(controller.visibleLines.last.text, heardBeforeCut);

      await controller.end();
      controller.dispose();
    });

    test('holds reviewed body words while spokenLeadText citation audio plays', () async {
      var now = 0;
      final transport = FakeLiveCallTransport();
      final microphone = FakeLiveCallMicrophone()..echoCancellation = true;
      final audio = FakeLiveCallAudioSink()..reportsAudibleStart = true;
      final controller = LiveCallController(
        transportFactory: () => transport,
        microphone: microphone,
        audio: audio,
        connectTimeout: const Duration(seconds: 1),
        clockMs: () => now,
      );

      await controller.start();

      // 4000 ms of 24 kHz mono PCM16 = 192000 bytes.
      transport.emit(LiveCallAudio(Uint8List(192000), turnId: 0));
      transport.emit(
        const LiveCallModelSpeech(
          'Bring every worry to God with prayer and thanksgiving.',
          finished: true,
          turnId: 0,
          spokenLeadText: 'See Philippians chapter 4, verses 6 to 7. ',
        ),
      );
      transport.emit(const LiveCallTurnComplete(turnId: 0));
      await pumpEventQueue();

      // At 400 ms (~10% of 4000 ms), only the spoken citation prefix has played.
      now = 400;
      audio.audibleCurrent();
      audio.progressCurrent(400);
      await pumpEventQueue();
      expect(controller.visibleLines, isEmpty);

      // Once playback passes the citation lead-in (2800 ms / 4000 ms), body types out.
      now = 2800;
      audio.progressCurrent(2800);
      await pumpEventQueue();
      expect(controller.visibleLines, isNotEmpty);
      final partial = controller.visibleLines.single.text;
      expect(partial, startsWith('Bring'));
      expect(
        partial.length,
        lessThan('Bring every worry to God with prayer and thanksgiving.'.length),
      );

      audio.drain(audio.drainRequests.last);
      await pumpEventQueue();
      expect(
        controller.visibleLines.single.text,
        'Bring every worry to God with prayer and thanksgiving.',
      );

      await controller.end();
      controller.dispose();
    });

    test('createLiveCallTransport disables English reviewed replies for non-English language', () {
      final api = FakeWorkerApi();
      final enTransport = createLiveCallTransport(
        mode: 'server',
        model: 'gemini-live-test',
        voiceName: 'Sulafat',
        api: api,
        useReviewedReplies: true,
        language: 'en',
      );
      final esTransport = createLiveCallTransport(
        mode: 'server',
        model: 'gemini-live-test',
        voiceName: 'Sulafat',
        api: api,
        useReviewedReplies: true,
        language: 'es',
      );
      expect((enTransport as ServerLiveCallTransport).reviewedReplies, isNotNull);
      expect((esTransport as ServerLiveCallTransport).reviewedReplies, isNull);
    });

    testWidgets('LiveCallScreen updates visible words as playback advances', (
      tester,
    ) async {
      final transport = FakeLiveCallTransport();
      final microphone = FakeLiveCallMicrophone();
      final audio = FakeLiveCallAudioSink()..reportsAudibleStart = true;
      final controller = LiveCallController(
        transportFactory: () => transport,
        microphone: microphone,
        audio: audio,
        connectTimeout: const Duration(seconds: 1),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            workerApiProvider.overrideWith((ref) => FakeWorkerApi()),
            firstUseNoticeStoreProvider.overrideWith(
              (ref) => InMemoryFirstUseNoticeStore(seen: true),
            ),
            liveCallEnabledProvider.overrideWith((ref) => true),
            liveCallControllerProvider.overrideWith((ref) => controller),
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
      await tester.tap(find.byKey(const Key('composer-action')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();

      transport.emit(LiveCallAudio(Uint8List(192000), turnId: 0));
      transport.emit(
        const LiveCallModelSpeech(
          'The Lord is near to all who call on Him',
          turnId: 0,
        ),
      );
      transport.emit(const LiveCallTurnComplete(turnId: 0));
      await tester.pump();

      expect(find.textContaining('The Lord'), findsNothing);

      audio.audibleCurrent();
      audio.progressCurrent(1200);
      await tester.pump();
      expect(find.textContaining('The Lord'), findsOneWidget);
      expect(
        find.text('The Lord is near to all who call on Him'),
        findsNothing,
      );

      audio.drain(audio.drainRequests.last);
      await tester.pump();
      expect(
        find.text('The Lord is near to all who call on Him'),
        findsOneWidget,
      );

      await controller.end();
      await tester.pumpAndSettle();
    });

    testWidgets(
      'tapping Talk starts AI immediately without flashing Start call and '
      'hides buttons once talking starts (tap reveals for 4s)',
      (tester) async {
        final gate = Completer<void>();
        final transport = FakeLiveCallTransport()..connectGate = gate;
        final microphone = FakeLiveCallMicrophone();
        final audio = FakeLiveCallAudioSink();
        final controller = LiveCallController(
          transportFactory: () => transport,
          microphone: microphone,
          audio: audio,
          connectTimeout: const Duration(seconds: 1),
        );
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              workerApiProvider.overrideWith((ref) => FakeWorkerApi()),
              firstUseNoticeStoreProvider.overrideWith(
                (ref) => InMemoryFirstUseNoticeStore(seen: true),
              ),
              liveCallEnabledProvider.overrideWith((ref) => true),
              liveCallControllerProvider.overrideWith((ref) => controller),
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

        await tester.tap(find.byKey(const Key('composer-action')));
        await tester.pump();

        // Call enters connecting immediately on tap: never shows Start call.
        expect(controller.status, LiveCallStatus.connecting);
        expect(find.byKey(const Key('live-call-retry')), findsNothing);
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byKey(const Key('live-call-retry')), findsNothing);
        expect(find.byKey(const Key('live-call-end')), findsOneWidget);

        gate.complete();
        await tester.pump();
        await tester.pump();
        expect(controller.status, LiveCallStatus.active);

        double chromeOpacity(Key key) {
          final opacityFinder = find.ancestor(
            of: find.byKey(key),
            matching: find.byType(AnimatedOpacity),
          );
          return tester.widget<AnimatedOpacity>(opacityFinder.first).opacity;
        }

        expect(chromeOpacity(const Key('live-call-end')), 1.0);

        // Once talking starts, buttons hide immediately without waiting 4s.
        transport.emit(const LiveCallUserSpeech('Hello Noah'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(chromeOpacity(const Key('live-call-close')), 0.0);
        expect(chromeOpacity(const Key('live-call-mute')), 0.0);
        expect(chromeOpacity(const Key('live-call-end')), 0.0);
        expect(chromeOpacity(const Key('live-call-keyboard')), 0.0);

        // Tapping the screen brings buttons back for 4s, even while talking.
        await tester.tapAt(const Offset(200, 200));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(chromeOpacity(const Key('live-call-end')), 1.0);
        expect(chromeOpacity(const Key('live-call-close')), 1.0);

        await tester.pump(const Duration(seconds: 3));
        expect(chromeOpacity(const Key('live-call-end')), 1.0);

        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(milliseconds: 250));
        expect(chromeOpacity(const Key('live-call-end')), 0.0);
        expect(chromeOpacity(const Key('live-call-close')), 0.0);

        await controller.end();
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'auto-hide still engages after initial viewInsets keyboard closes',
      (tester) async {
        final transport = FakeLiveCallTransport();
        final controller = LiveCallController(
          transportFactory: () => transport,
          microphone: FakeLiveCallMicrophone(),
          audio: FakeLiveCallAudioSink(),
          connectTimeout: const Duration(seconds: 1),
        );
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              liveCallControllerProvider.overrideWith((ref) => controller),
            ],
            child: const MaterialApp(
              home: MediaQuery(
                data: MediaQueryData(viewInsets: EdgeInsets.only(bottom: 280)),
                child: LiveCallScreen(autoStart: true),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(controller.status, LiveCallStatus.active);

        double chromeOpacity(Key key) {
          final opacityFinder = find.ancestor(
            of: find.byKey(key),
            matching: find.byType(AnimatedOpacity),
          );
          return tester.widget<AnimatedOpacity>(opacityFinder.first).opacity;
        }

        expect(chromeOpacity(const Key('live-call-end')), 1.0);

        // Simulate IME dismissing cleanly via MediaQuery dependency update.
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              liveCallControllerProvider.overrideWith((ref) => controller),
            ],
            child: const MaterialApp(
              home: MediaQuery(
                data: MediaQueryData(viewInsets: EdgeInsets.zero),
                child: LiveCallScreen(autoStart: true),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 4));
        await tester.pump(const Duration(milliseconds: 250));
        expect(chromeOpacity(const Key('live-call-end')), 0.0);

        await controller.end();
        await tester.pumpAndSettle();
      },
    );
  });

  group('floating navigation menu', () {
    Future<void> pumpShell(
      WidgetTester tester, {
      bool reduceMotion = false,
    }) async {
      tester.view.physicalSize = const Size(412, 892);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      if (reduceMotion) {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
      }
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            workerApiProvider.overrideWith((ref) => FakeWorkerApi()),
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
    }

    testWidgets('items size to their own label width and stagger smoothly', (
      tester,
    ) async {
      await pumpShell(tester);
      await tester.tap(find.byTooltip('Menu'));
      await tester.pump();
      // Early in the staggered 280ms transition, top item leads bottom item.
      await tester.pump(const Duration(milliseconds: 90));

      double pillOpacity(String keyName) {
        final pill = find.byKey(Key(keyName));
        final opacity = tester.widget<Opacity>(
          find.ancestor(of: pill, matching: find.byType(Opacity)).first,
        );
        return opacity.opacity;
      }

      expect(
        pillOpacity('menu-new-chat'),
        greaterThan(pillOpacity('menu-settings')),
      );

      await tester.pumpAndSettle();

      final profileSize = tester.getSize(find.byKey(const Key('menu-profile')));
      final continueSize = tester.getSize(
        find.byKey(const Key('menu-continue')),
      );
      final settingsSize = tester.getSize(
        find.byKey(const Key('menu-settings')),
      );

      expect(profileSize.width, lessThan(continueSize.width - 24));
      expect(settingsSize.width, lessThan(continueSize.width - 20));
    });

    testWidgets('reduced motion opens floating menu immediately', (
      tester,
    ) async {
      await pumpShell(tester, reduceMotion: true);
      await tester.tap(find.byTooltip('Menu'));
      await tester.pump();
      expect(find.byKey(const Key('floating-nav-menu')), findsOneWidget);
      // No staggered Opacity wrapper is created under reduced motion.
      expect(
        find.descendant(
          of: find.byKey(const Key('floating-nav-menu')),
          matching: find.byType(Opacity),
        ),
        findsNothing,
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.hasRunningAnimations, isFalse);
    });
  });

  group('Chat typed response animation', () {
    Future<_HistoryWorker> pumpChat(
      WidgetTester tester, {
      bool reduceMotion = false,
    }) async {
      final api = _HistoryWorker();
      if (reduceMotion) {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
      }
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            workerApiProvider.overrideWith((ref) => api),
            streamTextChatProvider.overrideWithValue(false),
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

    testWidgets('new reply types out progressively before showing actions', (
      tester,
    ) async {
      await pumpChat(tester);
      await tester.enterText(find.byType(TextField), 'How do I find peace?');
      await tester.tap(find.byTooltip('Send message'));
      await tester.pump();
      // Wait partway through the typing animation (~832 ms for 52 chars).
      await tester.pump(const Duration(milliseconds: 220));

      expect(find.textContaining('Grace'), findsOneWidget);
      expect(
        find.text('Grace meets you gently in every quiet step today.'),
        findsNothing,
      );
      expect(find.byTooltip('Share'), findsNothing);

      await tester.pumpAndSettle();
      expect(
        find.text('Grace meets you gently in every quiet step today.'),
        findsOneWidget,
      );
      expect(find.byTooltip('Share'), findsOneWidget);
      expect(find.byTooltip('More actions'), findsOneWidget);
    });

    testWidgets('reduced motion and restored history show replies at once', (
      tester,
    ) async {
      await pumpChat(tester, reduceMotion: true);
      expect(find.text('Continue last chat'), findsNothing);
      await openMenuItem(tester, 'Continue last chat');
      expect(
        find.text('Earlier saved reply that should render immediately.'),
        findsOneWidget,
      );

      await tester.enterText(find.byType(TextField), 'Speak peace');
      await tester.tap(find.byTooltip('Send message'));
      await tester.pump();
      expect(
        find.text('Grace meets you gently in every quiet step today.'),
        findsOneWidget,
      );
      expect(find.byTooltip('Share'), findsNWidgets(2));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.hasRunningAnimations, isFalse);
    });
  });

  test('scoped liveCallControllerProvider reads replyLanguageProvider cleanly', () {
    final root = ProviderContainer();
    addTearDown(root.dispose);
    final child = ProviderContainer(
      parent: root,
      overrides: [
        selectedReplyLanguageProvider.overrideWith((ref) => 'es'),
        workerApiProvider.overrideWith((ref) => FakeWorkerApi()),
      ],
    );
    addTearDown(child.dispose);
    expect(child.read(replyLanguageProvider), 'es');
    expect(
      liveCallControllerProvider.dependencies,
      contains(replyLanguageProvider),
    );
    expect(child.read(liveCallControllerProvider), isNotNull);
    expect(root.read(selectedReplyLanguageProvider), isNull);
  });

  group('continuous floating icon & action motion', () {
    testWidgets('floating icons bob continuously when ambientMotion is active', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ambientMotionProvider.overrideWithValue(true),
            workerApiProvider.overrideWith((ref) => FakeWorkerApi()),
            firstUseNoticeStoreProvider.overrideWith(
              (ref) => InMemoryFirstUseNoticeStore(seen: true),
            ),
            liveCallEnabledProvider.overrideWith((ref) => true),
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
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final menuCenterStart = tester.getCenter(
        find.byKey(const Key('top-menu')),
      );
      final talkCenterStart = tester.getCenter(
        find.byKey(const Key('composer-action')),
      );

      await tester.pump(const Duration(milliseconds: 700));
      final menuCenterLater = tester.getCenter(
        find.byKey(const Key('top-menu')),
      );
      final talkCenterLater = tester.getCenter(
        find.byKey(const Key('composer-action')),
      );

      expect(menuCenterLater, isNot(menuCenterStart));
      expect(talkCenterLater, isNot(talkCenterStart));

      // Open floating menu and verify its pills keep floating too.
      await tester.tap(find.byKey(const Key('top-menu')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final pillPos1 = tester.getCenter(find.byKey(const Key('menu-settings')));
      await tester.pump(const Duration(milliseconds: 650));
      final pillPos2 = tester.getCenter(find.byKey(const Key('menu-settings')));
      expect(pillPos2, isNot(pillPos1));
    });

    testWidgets('PressScale shrinks on press and springs back on release', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: PressScale(
                child: SizedBox(key: Key('press-target'), width: 64, height: 64),
              ),
            ),
          ),
        ),
      );
      final scaleFinder = find.descendant(
        of: find.byType(PressScale),
        matching: find.byType(AnimatedScale),
      );
      expect(tester.widget<AnimatedScale>(scaleFinder).scale, 1.0);

      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('press-target'))),
      );
      await tester.pump();
      expect(tester.widget<AnimatedScale>(scaleFinder).scale, lessThan(1.0));

      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.widget<AnimatedScale>(scaleFinder).scale, 1.0);
    });
  });
}
