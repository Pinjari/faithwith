import 'package:christian_companion_app/features/onboarding/onboarding_audio_controller.dart';
import 'package:christian_companion_app/features/onboarding/onboarding_script.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/audio_fakes.dart';

void main() {
  testWidgets(
    'starts muted until started, fades in over 300ms, mutes instantly, and resumes in sync',
    (tester) async {
      final player = FakeNarrationPlayer();
      final controller = OnboardingAudioController(
        vsync: const TestVSync(),
        playerFactory: () => player,
        bundle: FakeNarrationBundle(),
      );
      addTearDown(controller.dispose);

      await controller.prepare();
      expect(controller.narrationAvailable, isTrue);
      expect(controller.soundEnabled, isFalse);

      // Entering a scene while muted never starts playback.
      await controller.enterScene(0);
      expect(player.played, isEmpty);
      expect(controller.isPlaying, isFalse);

      // User starts narration: starts at 0 volume and fades in over 300ms.
      await controller.setSoundEnabled(true);
      expect(player.played, [onboardingScripts.first.asset]);
      expect(player.volumes.first, 0, reason: 'starts silent, then fades in');
      expect(controller.volume, 0);

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      final midway = controller.volume;
      expect(midway, greaterThan(0));
      expect(midway, lessThan(1));

      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(controller.volume, 1);
      expect(player.volumes.last, 1);

      // Mute silences immediately and pauses the player.
      controller.notePosition(const Duration(seconds: 3));
      await controller.setSoundEnabled(false);
      expect(controller.soundEnabled, isFalse);
      expect(player.pauses, 1);
      expect(player.volumes.last, 0);
      expect(controller.volume, 0);

      // Unmute resumes at the caption clock position with a new fade-in.
      await controller.setSoundEnabled(true);
      expect(player.seeks.single, const Duration(seconds: 3));
      expect(player.resumes, 1);
      expect(controller.volume, 0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 320));
      await tester.pump();
      expect(controller.volume, 1);
      expect(controller.isPlaying, isTrue);
    },
  );

  testWidgets('stopImmediately stops and mutes playback at once', (
    tester,
  ) async {
    final player = FakeNarrationPlayer();
    final controller = OnboardingAudioController(
      vsync: const TestVSync(),
      playerFactory: () => player,
      bundle: FakeNarrationBundle(),
      soundEnabled: true,
    );
    addTearDown(controller.dispose);

    await controller.enterScene(0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    expect(controller.isPlaying, isTrue);

    controller.stopImmediately();
    expect(controller.soundEnabled, isFalse);
    expect(controller.isPlaying, isFalse);
    expect(controller.volume, 0);
    expect(player.stops, 1);
  });

  testWidgets('end-of-story fade-out reaches silence and stops the player', (
    tester,
  ) async {
    final player = FakeNarrationPlayer();
    final controller = OnboardingAudioController(
      vsync: const TestVSync(),
      playerFactory: () => player,
      bundle: FakeNarrationBundle(),
      soundEnabled: true,
    );
    addTearDown(controller.dispose);

    await controller.enterScene(1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    expect(controller.volume, 1);

    final fade = controller.fadeOutAndStop(const Duration(milliseconds: 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(controller.volume, lessThan(1));
    await tester.pump(const Duration(milliseconds: 200));
    await fade;

    expect(controller.volume, 0);
    expect(player.stops, 1);
    expect(controller.isPlaying, isFalse);
  });

  testWidgets('without bundled narration it never constructs a player', (
    tester,
  ) async {
    var constructions = 0;
    final controller = OnboardingAudioController(
      vsync: const TestVSync(),
      playerFactory: () {
        constructions++;
        return FakeNarrationPlayer();
      },
      bundle: FakeNarrationBundle(available: false),
    );
    addTearDown(controller.dispose);

    await controller.prepare();
    expect(controller.narrationAvailable, isFalse);
    await controller.enterScene(0);
    expect(constructions, 0);
    expect(controller.isPlaying, isFalse);

    await controller.setSoundEnabled(true);
    expect(constructions, 0);
    expect(controller.isPlaying, isFalse);
  });

  testWidgets('a player failure downgrades to captions instead of throwing', (
    tester,
  ) async {
    final player = FakeNarrationPlayer()..playError = StateError('no audio');
    final controller = OnboardingAudioController(
      vsync: const TestVSync(),
      playerFactory: () => player,
      bundle: FakeNarrationBundle(),
    );
    addTearDown(controller.dispose);

    await controller.enterScene(0);
    await controller.setSoundEnabled(true);
    expect(controller.narrationAvailable, isFalse);
    expect(controller.isPlaying, isFalse);
    expect(tester.takeException(), isNull);
  });

  test('every scene has a bundled-asset hook and a spoken script', () {
    expect(onboardingScripts, hasLength(onboardingSceneCount));
    for (var i = 0; i < onboardingScripts.length; i++) {
      final script = onboardingScripts[i];
      expect(script.scene, i);
      expect(script.asset, 'assets/audio/onboarding_${i + 1}.mp3');
      expect(script.cues, isNotEmpty);
      expect(script.cues.first.at, Duration.zero);
      expect(script.duration, greaterThan(const Duration(seconds: 4)));
      for (final cue in script.cues) {
        expect(cue.text.trim(), isNotEmpty);
      }
    }
  });

  test('caption cues resolve to the last phrase reached', () {
    final script = onboardingScripts[2];
    expect(script.cueAt(Duration.zero), script.cues.first);
    expect(script.cueAt(const Duration(seconds: 4)), script.cues[1]);
    expect(script.cueAt(const Duration(seconds: 30)), script.cues.last);
    expect(script.cueIndexAt(const Duration(seconds: 4)), 1);
  });
}
