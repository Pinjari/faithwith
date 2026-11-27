import 'package:flutter/foundation.dart';

/// One spoken phrase and the moment it becomes visible.
///
/// Captions are driven by these cues, not by the audio player, so muting or
/// running without bundled narration never breaks the story's rhythm.
@immutable
class NarrationCue {
  const NarrationCue(this.at, this.text);

  final Duration at;
  final String text;
}

/// The spoken script for one scene plus its bundled narration hook.
@immutable
class OnboardingScript {
  const OnboardingScript({
    required this.scene,
    required this.asset,
    required this.cues,
  });

  final int scene;

  /// Path relative to the pubspec asset root, e.g.
  /// `assets/audio/onboarding_1.mp3`.
  final String asset;

  final List<NarrationCue> cues;

  /// How long the scene's narration runs before it settles into its last line.
  Duration get duration => cues.last.at + const Duration(milliseconds: 2600);

  /// The cue that should be visible at [elapsed].
  NarrationCue cueAt(Duration elapsed) {
    var visible = cues.first;
    for (final cue in cues) {
      if (cue.at <= elapsed) visible = cue;
    }
    return visible;
  }

  int cueIndexAt(Duration elapsed) {
    var index = 0;
    for (var i = 0; i < cues.length; i++) {
      if (cues[i].at <= elapsed) index = i;
    }
    return index;
  }
}

/// The number of scenes in the full story, including the Live Call scene that
/// is only shown when the call is enabled for this build.
const onboardingSceneCount = 5;

/// Bundled, zero-cost, offline narration. Drop `onboarding_1.mp3` …
/// `onboarding_5.mp3` into `assets/audio/` to hear it; without the files the
/// flow stays silent and never touches an audio plugin.
const onboardingScripts = <OnboardingScript>[
  OnboardingScript(
    scene: 0,
    asset: 'assets/audio/onboarding_1.mp3',
    cues: [
      NarrationCue(Duration.zero, 'Take a breath. You’re welcome here.'),
      NarrationCue(
        Duration(milliseconds: 2800),
        'Ask honest questions, reflect on Scripture, and find words for prayer.',
      ),
      NarrationCue(
        Duration(milliseconds: 5800),
        'Take all the time you need.',
      ),
    ],
  ),
  OnboardingScript(
    scene: 1,
    asset: 'assets/audio/onboarding_2.mp3',
    cues: [
      NarrationCue(Duration.zero, 'There is no wrong place to start.'),
      NarrationCue(
        Duration(milliseconds: 2800),
        'Choose anything that fits today, or continue without choosing.',
      ),
      NarrationCue(
        Duration(milliseconds: 5600),
        'You can update your preferences anytime in Settings.',
      ),
    ],
  ),
  OnboardingScript(
    scene: 2,
    asset: 'assets/audio/onboarding_3.mp3',
    cues: [
      NarrationCue(
        Duration.zero,
        'Ask a question in Chat with checked Bible references.',
      ),
      NarrationCue(
        Duration(milliseconds: 3400),
        'Keep private prayers in Prayer Journal and notice how they are answered.',
      ),
      NarrationCue(
        Duration(milliseconds: 6800),
        'Everything stays calm and easy to reach.',
      ),
    ],
  ),
  OnboardingScript(
    scene: 3,
    asset: 'assets/audio/onboarding_4.mp3',
    cues: [
      NarrationCue(
        Duration.zero,
        'Talk when typing feels like too much.',
      ),
      NarrationCue(
        Duration(milliseconds: 3200),
        'Preview the voice if you like, or open Live call later.',
      ),
      NarrationCue(
        Duration(milliseconds: 6200),
        'Your microphone stays off until you start a real call.',
      ),
    ],
  ),
  OnboardingScript(
    scene: 4,
    asset: 'assets/audio/onboarding_5.mp3',
    cues: [
      NarrationCue(Duration.zero, 'Start wherever you are.'),
      NarrationCue(
        Duration(milliseconds: 2800),
        'Open Companion whenever you are ready.',
      ),
    ],
  ),
];

/// Scene titles kept here so chrome, tests, and copy review share one source.
abstract final class OnboardingCopy {
  static const sceneTitles = [
    'Take a breath. You’re welcome here.',
    'What brings you here?',
    'Try it your way.',
    'Talk when typing feels like too much.',
    'Start wherever you are.',
  ];
}
