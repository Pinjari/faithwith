import 'dart:async';
import 'dart:typed_data';

import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_safety.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/live_call_screen.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/live_call_screen_finders.dart';
import 'support/fakes.dart';
import 'support/live_call_fakes.dart';

void main() {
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

  Future<void> pumpApp(
    WidgetTester tester, {
    bool liveCallEnabled = true,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          workerApiProvider.overrideWith((ref) => FakeWorkerApi()),
          firstUseNoticeStoreProvider.overrideWith(
            (ref) => InMemoryFirstUseNoticeStore(seen: true),
          ),
          if (liveCallEnabled)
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
  }

  /// Opens the call screen via the compact Talk control in the composer and
  /// lets auto-start connect when ready.
  Future<void> openCall(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('composer-action')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
  }

  tearDown(() {
    // Riverpod disposes the controller with the scope; guard double dispose.
    try {
      controller.dispose();
    } catch (_) {}
  });

  testWidgets('the entry point is hidden without the dev flag', (tester) async {
    controller = buildController();
    await pumpApp(tester, liveCallEnabled: false);

    expect(find.byKey(const Key('live-call-action')), findsNothing);
    expect(find.byTooltip('Start voice conversation'), findsNothing);
    expect(find.byTooltip('Send message'), findsOneWidget);
  });

  testWidgets('tapping the Talk button opens a call and shows live state', (
    tester,
  ) async {
    controller = buildController();
    await pumpApp(tester);

    expect(find.byKey(const Key('live-call-action')), findsNothing);
    expect(find.byTooltip('Start voice conversation'), findsOneWidget);
    await openCall(tester);

    expect(controller.status, LiveCallStatus.active);
    expect(find.byKey(const Key('live-call-status')), findsOneWidget);
    expect(callState('Listening'), findsOneWidget);
    expect(find.byKey(const Key('live-call-mute')), findsOneWidget);
    expect(find.byKey(const Key('live-call-end')), findsOneWidget);
    expect(transport.connects, 1);
    expect(microphone.starts, 1);
  });

  testWidgets('mute and unmute are reflected in the call screen', (
    tester,
  ) async {
    controller = buildController();
    await pumpApp(tester);
    await openCall(tester);

    await tester.tap(find.byKey(const Key('live-call-mute')));
    await tester.pump();
    await tester.pump();
    expect(callState('Muted'), findsOneWidget);
    expect(find.byTooltip('Unmute'), findsOneWidget);
    expect(controller.muted, isTrue);
    // Capture stops at the recorder, not just in the send path.
    expect(microphone.stops, greaterThanOrEqualTo(1));

    await tester.tap(find.byKey(const Key('live-call-mute')));
    await tester.pump();
    await tester.pump();
    expect(callState('Listening'), findsOneWidget);
    expect(find.byTooltip('Mute'), findsOneWidget);
    expect(microphone.starts, 2);
  });

  testWidgets('ending the call releases capture and returns to chat', (
    tester,
  ) async {
    controller = buildController();
    await pumpApp(tester);
    await openCall(tester);

    await tester.tap(find.byKey(const Key('live-call-end')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(controller.status, LiveCallStatus.ended);
    expect(microphone.stops, greaterThanOrEqualTo(1));
    expect(audio.releases, greaterThanOrEqualTo(1));
    expect(transport.closes, greaterThanOrEqualTo(1));
    expect(find.byTooltip('Start voice conversation'), findsOneWidget);
  });

  testWidgets('a denied microphone shows an actionable message and no call', (
    tester,
  ) async {
    controller = buildController(permission: false);
    await pumpApp(tester);
    await openCall(tester);

    expect(controller.status, LiveCallStatus.failed);
    expect(callState("Call couldn't start"), findsOneWidget);
    expect(find.byKey(const Key('live-call-message')), findsOneWidget);
    expect(find.textContaining('Microphone access is off'), findsOneWidget);
    expect(find.byKey(const Key('live-call-retry')), findsOneWidget);
    expect(find.byKey(const Key('live-call-mute')), findsNothing);
  });

  testWidgets('backgrounding the app ends the call', (tester) async {
    controller = buildController();
    await pumpApp(tester);
    await openCall(tester);
    expect(controller.status, LiveCallStatus.active);

    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    await tester.pump();

    expect(controller.status, LiveCallStatus.disconnected);
    expect(find.textContaining('went to the background'), findsOneWidget);
    expect(microphone.stops, greaterThanOrEqualTo(1));
    expect(audio.releases, greaterThanOrEqualTo(1));
  });

  testWidgets('a spoken answer and a crisis turn both end in a safe card', (
    tester,
  ) async {
    controller = buildController(
      safety: LiveCallSafety(
        crisisLookup: (transcript) async => 'Worker crisis guidance.',
      ),
    );
    await pumpApp(tester);
    await openCall(tester);

    transport.emit(const LiveCallUserSpeech('I want to die'));
    await tester.pump();
    await tester.pump();

    expect(controller.status, LiveCallStatus.ended);
    expect(find.byKey(const Key('crisis-reply-card')), findsOneWidget);
    expect(find.text('Worker crisis guidance.'), findsOneWidget);
    expect(find.byKey(const Key('live-call-retry')), findsOneWidget);
  });

  testWidgets('call transcript renders both speakers', (tester) async {
    controller = buildController();
    await pumpApp(tester);
    await openCall(tester);

    transport.emit(const LiveCallUserSpeech('Hello there.'));
    transport.emit(const LiveCallModelSpeech('Hello, I am here.'));
    await tester.pump();
    await tester.pump();

    final transcript = find.byKey(const Key('live-call-transcript'));
    expect(transcript, findsOneWidget);
    // No speaker labels on screen; TalkBack hears who said each line.
    expect(
      find.descendant(
        of: transcript,
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == 'You',
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: transcript,
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == 'Companion',
        ),
      ),
      findsOneWidget,
    );
    expect(find.text('Hello there.'), findsOneWidget);
    expect(find.text('Hello, I am here.'), findsOneWidget);
    expect(controller.status, LiveCallStatus.active);
  });

  testWidgets('model audio bytes reach the playback sink', (tester) async {
    controller = buildController();
    await pumpApp(tester);
    await openCall(tester);

    transport.emit(LiveCallAudio(Uint8List.fromList([1, 2, 3, 4])));
    await tester.pump();
    await tester.pump();

    expect(audio.played, hasLength(1));
    expect(callState('Speaking'), findsOneWidget);
  });

  testWidgets('the call screen announces the live state to a screen reader', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    controller = buildController();
    await pumpApp(tester);
    await openCall(tester);

    expect(
      find.bySemanticsLabel(RegExp('Call status: Listening')),
      findsOneWidget,
    );
    // The state is spoken, not written: no status text on screen.
    expect(find.byKey(const Key('live-call-status-label')), findsNothing);
    expect(find.byTooltip('End call'), findsWidgets);
    semantics.dispose();
  });

  testWidgets('a connecting call shows progress and can be cancelled', (
    tester,
  ) async {
    controller = buildController();
    final gate = Completer<void>();
    transport.connectGate = gate;
    await pumpApp(tester);

    await tester.tap(find.byKey(const Key('composer-action')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 50));

    expect(callState('Connecting'), findsOneWidget);
    expect(find.byKey(const Key('live-call-end')), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(
            find.descendant(
              of: find.byKey(const Key('live-call-mute')),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNull,
    );

    gate.complete();
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
    expect(callState('Listening'), findsOneWidget);
  });

  testWidgets('the status stays visible above a long transcript', (
    tester,
  ) async {
    controller = buildController();
    await pumpApp(tester);
    await openCall(tester);

    for (var i = 0; i < 24; i++) {
      transport.emit(LiveCallUserSpeech('Turn $i with some words in it. '));
      transport.emit(LiveCallModelSpeech('Reply $i with more words. '));
    }
    await tester.pump();
    await tester.pump();

    // The transcript scrolls, the state does not scroll away with it.
    expect(find.byKey(const Key('live-call-status')), findsOneWidget);
    expect(callState('Hearing you'), findsOneWidget);
    expect(find.byKey(const Key('live-call-end')), findsOneWidget);
  });

  testWidgets('an interruption is shown as a notice on the call screen', (
    tester,
  ) async {
    controller = buildController();
    await pumpApp(tester);
    await openCall(tester);

    transport.emit(LiveCallAudio(Uint8List.fromList([1, 2, 3, 4])));
    await tester.pump();
    transport.emit(const LiveCallInterrupted());
    await tester.pump();
    await tester.pump();

    expect(callDetail('interrupted'), findsOneWidget);
    expect(callDetail('interrupted'), findsOneWidget);
    // The old speaking animation is gone; speech is now the focus.
    expect(callState('Hearing you'), findsOneWidget);
    expect(find.byKey(const Key('live-call-orb-hearing')), findsOneWidget);
    expect(find.byKey(const Key('live-call-orb-glow')), findsNothing);
  });

  testWidgets('the echo hint appears when there is no platform canceller', (
    tester,
  ) async {
    controller = buildController();
    microphone.echoCancellation = false;
    await pumpApp(tester);
    await openCall(tester);

    expect(find.byKey(const Key('live-call-echo-hint')), findsOneWidget);
  });

  testWidgets('no echo hint when the platform cancels the echo', (
    tester,
  ) async {
    controller = buildController();
    microphone.echoCancellation = true;
    await pumpApp(tester);
    await openCall(tester);

    expect(find.byKey(const Key('live-call-echo-hint')), findsNothing);
  });

  testWidgets('large text on a small screen keeps the controls reachable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    controller = buildController();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          liveCallControllerProvider.overrideWith((ref) => controller),
        ],
        child: const MaterialApp(home: LiveCallScreen(autoStart: true)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    transport.emit(const LiveCallUserSpeech('A fairly long user turn. '));
    transport.emit(
      const LiveCallModelSpeech(
        'A fairly long companion reply that has to wrap across several '
        'lines without pushing the call controls off the screen. ',
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('live-call-mute')), findsOneWidget);
    expect(find.byKey(const Key('live-call-end')), findsOneWidget);
    expect(
      tester.getRect(find.byKey(const Key('live-call-end'))).bottom,
      lessThanOrEqualTo(640),
    );
  });

  testWidgets('hearing and thinking visuals follow the local turn', (
    tester,
  ) async {
    controller = buildController();
    await pumpApp(tester);
    await openCall(tester);

    expect(find.byKey(const Key('live-call-orb-listening')), findsOneWidget);

    transport.emit(const LiveCallUserSpeech('Please '));
    await tester.pump();
    expect(callState('Hearing you'), findsOneWidget);
    expect(find.byKey(const Key('live-call-orb-hearing')), findsOneWidget);
    expect(find.byKey(const Key('live-call-orb-listening')), findsNothing);

    transport.emit(const LiveCallUserSpeech('help me.', finished: true));
    await tester.pump();
    expect(callState('Thinking'), findsOneWidget);
    expect(find.byKey(const Key('live-call-orb-thinking')), findsOneWidget);

    transport.emit(LiveCallAudio(Uint8List.fromList([1, 2, 3, 4])));
    await tester.pump();
    expect(callState('Speaking'), findsOneWidget);
  });

  testWidgets('hearing visual is still under reduced motion', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    controller = buildController();
    await pumpApp(tester);
    await openCall(tester);

    transport.emit(const LiveCallUserSpeech('I am here'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(callState('Hearing you'), findsOneWidget);
    expect(find.byKey(const Key('live-call-orb-hearing')), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('reduced motion stops the speaking animation', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    controller = buildController();
    await pumpApp(tester);
    await openCall(tester);

    transport.emit(LiveCallAudio(Uint8List.fromList([1, 2, 3, 4])));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(callState('Speaking'), findsOneWidget);
    // No ticker is left running for the status pulse.
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('a short screen with long crisis guidance does not overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    controller = buildController(
      safety: LiveCallSafety(
        crisisLookup: (transcript) async =>
            'I am glad you told me. Your life matters. ' * 12,
      ),
    );
    // Pump the screen directly: the point is its own layout on a short screen,
    // not scrolling the Companion feed to reach the entry card.
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          liveCallControllerProvider.overrideWith((ref) => controller),
        ],
        child: const MaterialApp(home: LiveCallScreen(autoStart: true)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    transport.emit(const LiveCallUserSpeech('I want to die'));
    await tester.pump();
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('crisis-reply-card')), findsOneWidget);
    expect(find.byKey(const Key('live-call-retry')), findsOneWidget);
    // The crisis guidance scrolls with the transcript; the controls stay put.
    expect(find.byKey(const Key('live-call-transcript')), findsOneWidget);
  });

  testWidgets('the speaking glow waits for audible playback', (tester) async {
    // The audible-start signal is Android-only; this asserts that path.
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    controller = buildController();
    audio.reportsAudibleStart = true;
    await pumpApp(tester);
    await openCall(tester);

    // A queued chunk is not speech yet: no Speaking label, no glow, until the
    // device reports audible playback (a silent route never looks alive).
    transport.emit(LiveCallAudio(Uint8List.fromList([1, 2, 3, 4])));
    await tester.pump();
    await tester.pump();
    expect(callState('Speaking'), findsNothing);
    expect(find.byKey(const Key('live-call-orb-glow')), findsNothing);

    // The device reports playback is actually audible.
    audio.audible();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('live-call-orb-glow')), findsOneWidget);

    transport.emit(const LiveCallTurnComplete());
    await tester.pump();
    await tester.pump();
    // The provider finished sending, but the queued audio is still playing:
    // the glow must stay until the device reports the drain.
    expect(find.byKey(const Key('live-call-orb-glow')), findsOneWidget);

    audio.drain(audio.drainRequests.last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('live-call-orb-glow')), findsNothing);
    expect(callState('Listening'), findsOneWidget);
  });

  testWidgets('a failed call hides the empty transcript and keeps controls', (
    tester,
  ) async {
    controller = buildController();
    transport.connectError = const LiveCallException(
      LiveCallFailure.configuration,
    );
    await pumpApp(tester);
    await openCall(tester);

    expect(controller.status, LiveCallStatus.failed);
    // No empty transcript panel pushes the message and controls down.
    expect(find.byKey(const Key('live-call-transcript')), findsNothing);
    expect(find.byKey(const Key('live-call-message')), findsOneWidget);
    expect(find.byKey(const Key('live-call-retry')), findsOneWidget);
    expect(find.byKey(const Key('live-call-done')), findsNothing);
    expect(find.byKey(const Key('live-call-back')), findsOneWidget);
  });

  group('long calls (mocked session)', () {
    Future<void> fill(WidgetTester tester, int turns) async {
      for (var i = 0; i < turns; i++) {
        transport.emit(LiveCallUserSpeech('Question $i about the Psalms. '));
        transport.emit(LiveCallAudio(Uint8List.fromList([i, 1]), turnId: i));
        transport.emit(
          LiveCallModelSpeech(
            'Answer $i. A gentle reply that wraps across a few lines so the '
            'transcript grows taller than its panel. ',
          ),
        );
        transport.emit(LiveCallTurnComplete(turnId: i));
        await tester.pump();
        audio.drain(audio.drainRequests.last);
        await tester.pump();
      }
    }

    ScrollPosition position(WidgetTester tester) => tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byKey(const Key('live-call-transcript')),
            matching: find.byType(Scrollable),
          ),
        )
        .position;

    testWidgets('follows the newest turn, keeps a scrolled-back position, and '
        'pins a live caption with Jump to newest', (tester) async {
      controller = buildController();
      await pumpApp(tester);
      await openCall(tester);
      await fill(tester, 12);
      await tester.pump();

      // Following: the newest words are at the bottom of the panel.
      var pos = position(tester);
      expect(pos.maxScrollExtent - pos.pixels, lessThan(1));
      expect(find.byKey(const Key('live-call-live-caption')), findsNothing);

      // A rapid interim update grows the last line in place and is followed.
      for (var i = 0; i < 6; i++) {
        transport.emit(LiveCallModelSpeech('more words $i '));
        await tester.pump();
      }
      await tester.pump();
      pos = position(tester);
      expect(pos.maxScrollExtent - pos.pixels, lessThan(1));

      // The reader scrolls back: their place is kept as new words arrive.
      await tester.drag(
        find.byKey(const Key('live-call-transcript')),
        const Offset(0, 400),
      );
      await tester.pump();
      final kept = position(tester).pixels;
      expect(find.byKey(const Key('live-call-live-caption')), findsOneWidget);
      transport.emit(const LiveCallModelSpeech('and the newest thought. '));
      await tester.pump();
      await tester.pump();
      expect(position(tester).pixels, kept);
      expect(
        find.descendant(
          of: find.byKey(const Key('live-call-live-caption')),
          matching: find.textContaining('newest thought', findRichText: true),
        ),
        findsOneWidget,
      );
      // Controls never leave the screen.
      expect(find.byKey(const Key('live-call-end')), findsOneWidget);
      expect(find.byKey(const Key('live-call-mute')), findsOneWidget);

      await tester.tap(find.byKey(const Key('live-call-jump-newest')));
      await tester.pump();
      pos = position(tester);
      expect(pos.maxScrollExtent - pos.pixels, lessThan(1));
      expect(find.byKey(const Key('live-call-live-caption')), findsNothing);
    });

    testWidgets('large text keeps the transcript bounded and controls '
        'reachable in a long call', (tester) async {
      controller = buildController();
      await pumpApp(tester);
      await openCall(tester);
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pump();
      await fill(tester, 10);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        tester.getRect(find.byKey(const Key('live-call-end'))).bottom,
        lessThanOrEqualTo(640),
      );
      final pos = position(tester);
      expect(pos.maxScrollExtent - pos.pixels, lessThan(1));
    });

    testWidgets('Paused and Bluetooth are visible states', (tester) async {
      controller = buildController();
      await pumpApp(tester);
      await openCall(tester);
      audio.route('bluetooth');
      await tester.pump();
      expect(
        find.byKey(const Key('live-call-route-bluetooth')),
        findsOneWidget,
      );
      expect(callDetail('Audio: Bluetooth headset.'), findsOneWidget);

      transport.emit(const LiveCallModelSpeech('Grace is a gift. '));
      transport.emit(LiveCallAudio(Uint8List.fromList([1, 2]), turnId: 0));
      await tester.pump();
      transport.emit(const LiveCallInterrupted(turnId: 0));
      transport.emit(const LiveCallUserSpeech('stop', finished: true));
      await tester.pump();
      await tester.pump();
      expect(controller.paused, isTrue);
      expect(callState('Paused'), findsOneWidget);
      expect(find.byKey(const Key('live-call-orb-paused')), findsOneWidget);
      // Ending the call is still one tap away.
      expect(find.byKey(const Key('live-call-end')), findsOneWidget);
    });

    testWidgets('a silent route shows a recovery action, never Speaking', (
      tester,
    ) async {
      controller = buildController();
      audio.reportsAudibleStart = true;
      await pumpApp(tester);
      await openCall(tester);
      audio.route('bluetooth');
      transport.emit(LiveCallAudio(Uint8List.fromList([1, 2]), turnId: 0));
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      expect(callState('Speaking'), findsNothing);
      expect(find.byKey(const Key('live-call-route-problem')), findsOneWidget);
      await tester.tap(find.byKey(const Key('live-call-use-speaker')));
      await tester.pump();
      expect(audio.routePreferences, ['speaker']);
      expect(find.byKey(const Key('live-call-route-problem')), findsNothing);
    });
  });

  group('distraction-free call screen', () {
    double? chromeOpacity(WidgetTester tester, Key childKey) {
      final child = find.byKey(childKey);
      if (child.evaluate().isEmpty) return null;
      final opacityFinder = find.ancestor(
        of: child,
        matching: find.byType(AnimatedOpacity),
      );
      return tester.widget<AnimatedOpacity>(opacityFinder.first).opacity;
    }

    testWidgets(
      'call screen omits the pre-call/post-call Microphone audio privacy popup',
      (tester) async {
        controller = buildController();
        transport.connectError = const LiveCallException(
          LiveCallFailure.network,
        );
        await pumpApp(tester);
        await openCall(tester);

        expect(find.byKey(const Key('live-call-info')), findsNothing);
        expect(find.byTooltip('How your voice is handled'), findsNothing);
        expect(find.textContaining('Microphone audio'), findsNothing);
      },
    );

    testWidgets(
      'all active call buttons autohide after 4 seconds and reappear on tap',
      (tester) async {
        controller = buildController();
        await pumpApp(tester);
        await openCall(tester);

        // Initially visible across top close and bottom call controls.
        expect(chromeOpacity(tester, const Key('live-call-close')), 1.0);
        expect(chromeOpacity(tester, const Key('live-call-mute')), 1.0);
        expect(chromeOpacity(tester, const Key('live-call-end')), 1.0);
        expect(chromeOpacity(tester, const Key('live-call-keyboard')), 1.0);

        // Tapping a control at 2s resets the 4s countdown.
        await tester.pump(const Duration(seconds: 2));
        await tester.tap(find.byKey(const Key('live-call-mute')));
        await tester.pump();
        expect(controller.muted, isTrue);

        await tester.pump(const Duration(seconds: 3));
        expect(chromeOpacity(tester, const Key('live-call-end')), 1.0);

        // 1s later (4s since last interaction), all buttons fade out and ignore taps.
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(milliseconds: 250));
        expect(chromeOpacity(tester, const Key('live-call-close')), 0.0);
        expect(chromeOpacity(tester, const Key('live-call-mute')), 0.0);
        expect(chromeOpacity(tester, const Key('live-call-end')), 0.0);
        expect(chromeOpacity(tester, const Key('live-call-keyboard')), 0.0);

        // Tapping where End call used to be wakes the buttons without ending the call.
        final endCenter = tester.getCenter(find.byKey(const Key('live-call-end')));
        await tester.tapAt(endCenter);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(controller.isActive, isTrue);
        expect(chromeOpacity(tester, const Key('live-call-end')), 1.0);
        expect(chromeOpacity(tester, const Key('live-call-close')), 1.0);

        // Opening the typed composer pauses auto-hide until typing closes.
        await tester.tap(find.byKey(const Key('live-call-keyboard')));
        await tester.pump();
        await tester.pump(const Duration(seconds: 5));
        expect(chromeOpacity(tester, const Key('live-call-end')), 1.0);

        await tester.tap(find.byKey(const Key('live-call-keyboard')));
        await tester.pump();
        await tester.pump(const Duration(seconds: 4));
        await tester.pump(const Duration(milliseconds: 250));
        expect(chromeOpacity(tester, const Key('live-call-end')), 0.0);
      },
    );

    testWidgets(
      'shows only the recent 4 messages by default and reveals earlier ones on scroll',
      (tester) async {
        controller = buildController();
        await pumpApp(tester);
        await openCall(tester);

        const turns = [
          ('First user question.', 'First companion reply.'),
          ('Second user question.', 'Second companion reply.'),
          ('Third user question.', 'Third companion reply.'),
          ('Fourth user question.', 'Fourth companion reply.'),
        ];
        for (var i = 0; i < turns.length; i++) {
          transport.emit(LiveCallUserSpeech(turns[i].$1, finished: true));
          transport.emit(LiveCallAudio(Uint8List.fromList([i, 1]), turnId: i));
          transport.emit(LiveCallModelSpeech(turns[i].$2));
          transport.emit(LiveCallTurnComplete(turnId: i));
          await tester.pump();
          audio.drain(audio.drainRequests.last);
          await tester.pump();
        }

        final transcript = find.byKey(const Key('live-call-transcript'));
        final rect = tester.getRect(transcript);

        bool visibleInViewport(String label) {
          final finder = find.text(label);
          if (finder.evaluate().isEmpty) return false;
          final box = tester.getRect(finder);
          return box.bottom > rect.top + 1 && box.top < rect.bottom - 1;
        }

        // Only the recent 4 messages (Third & Fourth turns) sit inside the
        // bounded viewport.
        expect(visibleInViewport(turns[0].$1), isFalse);
        expect(visibleInViewport(turns[0].$2), isFalse);
        expect(visibleInViewport(turns[1].$1), isFalse);
        expect(visibleInViewport(turns[1].$2), isFalse);
        expect(visibleInViewport(turns[2].$1), isTrue);
        expect(visibleInViewport(turns[2].$2), isTrue);
        expect(visibleInViewport(turns[3].$1), isTrue);
        expect(visibleInViewport(turns[3].$2), isTrue);

        // Scrolling reveals earlier messages.
        await tester.drag(transcript, const Offset(0, 300));
        await tester.pump();
        expect(visibleInViewport(turns[0].$1), isTrue);
        expect(visibleInViewport(turns[0].$2), isTrue);
      },
    );

    testWidgets('revealed reply actions auto-hide after 4 seconds', (
      tester,
    ) async {
      controller = buildController();
      await pumpApp(tester);
      await openCall(tester);

      transport.emit(const LiveCallModelSpeech('Peace be with you.'));
      transport.emit(const LiveCallTurnComplete());
      await tester.pump();
      await tester.pump();

      await tester.tap(find.text('Peace be with you.'));
      await tester.pump();
      expect(find.byIcon(Icons.flag_outlined), findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
      await tester.pump();
      expect(find.byIcon(Icons.flag_outlined), findsNothing);
    });
  });
}
