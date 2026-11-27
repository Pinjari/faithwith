# Onboarding narration (optional)

Drop six files here to give the first-run story a voice:

```
assets/audio/onboarding_1.mp3   Scene 1 · The Pause
assets/audio/onboarding_2.mp3   Scene 2 · Verified Truth
assets/audio/onboarding_3.mp3   Scene 3 · Prayer Journal
assets/audio/onboarding_4.mp3   Scene 4 · Live Call (only when enabled)
assets/audio/onboarding_5.mp3   Scene 5 · Speak or Tap
assets/audio/onboarding_6.mp3   Scene 6 · Private Sanctuary
```

The flow probes the bundle at runtime (`OnboardingAudioController.prepare`).
With no files present it runs **caption-only**: the same captions still fade in
on each scene's timeline, and the speaker button stays inert with the tooltip
"Narration isn't bundled in this build". Nothing crashes or blocks the story.

## How playback behaves

- Sound is **on by default**; the first clip fades in over 300ms when its scene
  starts, and each scene restarts its own clip at 0s.
- Tapping the speaker mutes instantly (volume 0, pauses) — captions keep going.
- Tapping again resumes at the position the mute happened, then fades back in.
- Entering the app fades the narration out over 300ms before stopping it.
- Captions are driven by each scene's timeline, not by playback position, so
  they cannot drift or stall if audio fails. A clip would sit at roughly 0.6×
  the caption durations below.
- Everything is local: no network, no TTS API, no per-user cost.

## Caption timeline (also the guide for recording)

| Scene | Cues (seconds after scene entry) |
| --- | --- |
| 1 | 0.0 "You don't need the right words." · 2.6 "This is a quiet place to unburden your heart." · 5.6 "Take all the time you need." |
| 2 | 0.0 "Every verse here is checked against a trusted Bible." · 3.4 "Nothing is invented or paraphrased into Scripture." · 6.8 "Tap a reference to read it in context." |
| 3 | 0.0 "Your prayers can stay here, not scattered." · 3.0 "Write a prayer once, then return to it." · 5.8 "Mark it answered when you notice how God cared for you." |
| 4 | 0.0 "When you would rather talk than type, open Live call." · 3.4 "Speak naturally and hear a calm reply." · 6.4 "Interrupt anytime. The companion will listen." |
| 5 | 0.0 "There is no wrong answer." · 2.6 "Choose what fits, or speak it in your own words." · 5.4 "You can change any of this later." |
| 6 | 0.0 "Choose a tradition and a translation, if you like." · 3.6 "Your choices are saved, and they stay private." · 6.6 "When you are ready, step inside." |

Target ~6s per clip. Re-record with any neural voice, or replace the source
strings in `lib/features/onboarding/onboarding_script.dart` so the captions and
the recording stay in sync.
