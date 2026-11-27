import 'dart:typed_data';

import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_haptics.dart';
import 'package:christian_companion_app/core/live_call/live_call_safety.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:christian_companion_app/features/live_call_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/live_call_screen_finders.dart';
import 'support/live_call_fakes.dart';

class _FakeHaptics implements LiveCallHaptics {
  int cues = 0;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<void> cue() async => cues++;
}

void main() {
  testWidgets('the soft haptic cue has an off switch on the call screen', (
    tester,
  ) async {
    final transport = FakeLiveCallTransport();
    final microphone = FakeLiveCallMicrophone();
    final audio = FakeLiveCallAudioSink();
    final haptics = _FakeHaptics();
    final driver = LiveCallHapticsDriver(
      haptics: haptics,
      preference: InMemoryLiveCallHapticsPreference(),
      playedMs: () async => 0,
    );
    await driver.load();
    final controller = LiveCallController(
      transportFactory: () => transport,
      microphone: microphone,
      audio: audio,
      haptics: driver,
      connectTimeout: const Duration(seconds: 1),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          liveCallControllerProvider.overrideWith((ref) => controller),
        ],
        child: const MaterialApp(home: LiveCallScreen(autoStart: true)),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(controller.status, LiveCallStatus.active);
    final toggle = find.byKey(const Key('live-call-haptics'));
    expect(toggle, findsOneWidget);
    expect(
      find.byTooltip('Soft vibration on when the companion speaks'),
      findsOneWidget,
    );

    await tester.tap(toggle);
    await tester.pump();
    await tester.pump();
    expect(controller.hapticsEnabled, isFalse);
    expect(find.byTooltip('Soft vibration off'), findsOneWidget);

    await tester.tap(toggle);
    await tester.pump();
    await tester.pump();
    expect(controller.hapticsEnabled, isTrue);
    expect(
      find.byTooltip('Soft vibration on when the companion speaks'),
      findsOneWidget,
    );

    // The switch is never the trigger itself; queued audio still must not cue.
    transport.emit(LiveCallAudio(Uint8List.fromList([1, 2, 3, 4])));
    await tester.pump();
    expect(haptics.cues, 0);
    expect(callState('Speaking'), findsOneWidget);

    await controller.end();
    controller.dispose();
    await tester.pump();
  });

  testWidgets('controls still fit a short screen with crisis guidance', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final transport = FakeLiveCallTransport();
    final microphone = FakeLiveCallMicrophone();
    final audio = FakeLiveCallAudioSink();
    final driver = LiveCallHapticsDriver(
      haptics: _FakeHaptics(),
      preference: InMemoryLiveCallHapticsPreference(),
      playedMs: () async => 0,
    );
    await driver.load();
    final controller = LiveCallController(
      transportFactory: () => transport,
      microphone: microphone,
      audio: audio,
      haptics: driver,
      safety: LiveCallSafety(
        crisisLookup: (transcript) async =>
            'I am glad you told me. Your life matters. ' * 12,
      ),
      connectTimeout: const Duration(seconds: 1),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          liveCallControllerProvider.overrideWith((ref) => controller),
        ],
        child: const MaterialApp(home: LiveCallScreen(autoStart: true)),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    transport.emit(const LiveCallUserSpeech('I want to die'));
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }

    expect(tester.takeException(), isNull);
    // The call ended for safety: the guidance and the controls to start
    // again both fit (the cue switch belongs to a live call only).
    expect(find.byKey(const Key('live-call-retry')), findsOneWidget);
    expect(
      tester.getRect(find.byKey(const Key('live-call-retry'))).bottom,
      lessThanOrEqualTo(480),
    );
    controller.dispose();
  });
}
