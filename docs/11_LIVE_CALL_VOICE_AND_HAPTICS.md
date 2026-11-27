# 11 — Live Call voice, pacing, playback checks and haptics

**Status:** implemented locally on top of the flag-gated prototype in
`docs/10_LIVE_CALL_PROTOTYPE.md`. Not deployed, no cloud or provider setting
changed. The physical-Pixel audio run is pending App Check authorization (see
§6).

This note records the voice/pacing choices, the playback evidence to collect
before adding any DSP, and the optional haptic cue. It does not change the
product contract in `docs/09_LIVE_CALL_MILESTONE.md`.

---

## 1. Voice: what the current setup supports

Gemini Live native-audio models accept a prebuilt voice through
`SpeechConfig(voiceName:)`. Google lists 30 featured voices with one-word
descriptors; the relevant ones for a calm, conversational companion are:

| Voice | Google descriptor | Why consider it |
| --- | --- | --- |
| **Sulafat** | *Warm* | The only voice explicitly labelled Warm; new default. |
| Achernar | *Soft* | Quieter, gentle. |
| Vindemiatrix | *Gentle* | Close to Soft. |
| Callirrhoe | *Easy-going* | Relaxed, less bright. |
| Aoede | *Breezy* | Light, airy; can sound less grounded. |
| Kore | *Firm* | Clear but more assertive. |
| Puck (old default) | *Upbeat* | Bright and energetic; wrong for this call. |
| Leda | *Youthful* | Younger timbre. |

`defaultLiveCallVoice` in `lib/core/live_call/live_call_transport.dart` is now
`Sulafat`; `liveCallVoiceProvider` reads `--dart-define=LIVE_CALL_VOICE=...` so a
listening comparison needs no code change. Voice choice is subjective and the
final decision belongs to a listening pass on the physical device.

## 2. Speaking controls that actually apply

Verified against `firebase_ai` 5.2.0 and the official Live API docs:

| Control | Where | Current value | Effect |
| --- | --- | --- | --- |
| Prebuilt voice | `LiveGenerationConfig.speechConfig.voiceName` | `Sulafat` | Timbre. |
| Language | `SpeechConfig.languageCode` | unset | Native audio follows the user's language; do not pin English. |
| Temperature / topP | `LiveGenerationConfig` | `0.85` / `0.9` | Keeps delivery consistent without flattening prosody. |
| Start/end sensitivity | `RealtimeInputConfig.automaticActivityDetection` | low / low | Avoid treating speaker echo as a barge-in. |
| Prefix padding | same | `40 ms` | Look-back so the first syllable is not clipped. |
| Silence before turn end | same | `700 ms` | Short enough to feel responsive, long enough for a natural pause. |
| Activity handling | `RealtimeInputConfig.activityHandling` | `interrupt` | Talk-over stops the current reply. |
| Turn coverage | `turnCoverage` | `onlyActivity` | Silence is not sent as part of the turn. |
| Output pacing | persona `systemInstruction` | see below | Short sentences, warm tone, brief pauses, one question at a time. |

The Live API has **no per-request rate/pitch control** and does not accept the
TTS `speech_metadata.style` / inline pause tags used by `gemini-*-tts` models.
Pacing therefore comes from the voice choice and the persona instruction, not
from post-processing. Do not add time-stretching; it would damage the natural
prosody and can introduce artefacts.

The persona now asks for sentences of about eight to fourteen words, a warm and
calm tone, a brief natural pause between thoughts, no lists or headings, and one
question at a time. Safety limits (no impersonation, no spoken verse text, no
medical/legal/financial advice, crisis stop) are unchanged.

## 3. Playback quality: measure before processing

Do **not** add gain, EQ, compression or noise gating until a real reply has been
classified. Two new content-free debug lines exist:

- `live_call: ... playback_underruns=… playback_dropped=… playback_stalls=…
  playback_played_ms=…` (end of call; from the native `AudioTrack`).
- `live_call_audio: chunks=… audio_ms=… peak_dbfs=… rms_dbfs=… clipped=…
  near_full_scale=… max_gap_ms=… gaps_over_250ms=… turns=… interruptions=…
  since_last_chunk_at_interrupt_ms=…` (end of call; from the PCM the model sent).

How to read them:

| Symptom | Evidence | Meaning |
| --- | --- | --- |
| Sentence stops mid-word, then new reply | `interruptions>0`, `barge_ins=0`, `since_last_chunk_at_interrupt_ms` small | Provider VAD fired on echo or room noise and the app flushed playback. Fix the echo path, not the speaker. |
| Choppy/stuttering | `playback_underruns>0`, `playback_dropped=0` | The track starved; check writer scheduling and buffer size. |
| Audible jump/gap | `playback_dropped>0` | The backlog cap discarded chunks; the cap or the streaming rate is wrong. |
| Distorted peaks | `clipped>0` or `peak_dbfs≈0` | Provider PCM is at full scale; investigate before adding gain. |
| Long silence between chunks | `gaps_over_250ms>0` | Streaming gap; confirm with `playedMs` before calling it a device fault. |

The transport also counts a gap only when the *playback cursor* runs dry: a
burst of chunks arriving together is not a gap. `since_last_chunk_at_interrupt_ms`
separates "audio was still arriving when the flush happened" from "the stream
had already stopped".

`LIVE_CALL_PROBE` is a developer-only text turn sent 1.5 s after the session
opens (for example
`--dart-define="LIVE_CALL_PROBE=Help me slow down and pray about work."`). It
lets a physical phone produce a reply without speaking into the microphone, so
voice and playback can be checked while the phone is held by the tester. It is
empty by default and never runs in a normal build.

## 4. Haptic cue

Implemented in `lib/core/live_call/live_call_haptics.dart` and wired through
`LiveCallController`.

- **Trigger:** only the sink's `onAudibleStart` callback, which the native
  `AudioTrack` fires once per turn when the playback head actually advances.
  A queued chunk, a transcript event or the `speaking` flag never triggers a
  cue.
- **Cue:** `HapticFeedback.selectionClick()` — the lightest system tick. No
  vibrator permission, no custom waveform, no continuous vibration.
- **Long replies:** optional sparse cues at 20 s and 45 s of **real played
  audio**, at most two extra per turn, never closer than 15 s apart. Crossing
  several thresholds in one poll yields one cue.
- **Stop:** `LiveCallInterrupted`, `LiveCallTurnComplete`, transport loss, crisis
  end, user end, backgrounding and `dispose()` all cancel the progress timer
  immediately. A late poll result is ignored by a generation check.
- **Device settings:** Flutter's haptics go through
  `View.performHapticFeedback`, which honours the system touch-feedback setting
  and is a no-op on a device without a vibrator. The app does not override that
  setting.
- **User control:** a compact "Soft cue on/off" control (key
  `live-call-haptics`) sits below Mute/End on the call screen, persists across
  launches, and is hidden when the platform cannot produce haptics. Default is
  on.
- **Privacy:** one soft tick, no audio, no transcript and no identifier leaves
  the device.

## 5. Tests added (local)

| File | Cases |
| --- | --- |
| `test/live_call_haptics_test.dart` | policy cadence, queued-vs-audible, duplicate signal, disabled switch, unavailable device, interruption/end cancellation, persistence, controller wiring |
| `test/live_call_haptics_screen_test.dart` | off switch on the call screen, hidden trigger path |
| `test/live_call_audio_stats_test.dart` | dBFS, clipping count, real gap vs burst, interruption timing, content-free summary |

Run: `flutter analyze --no-pub` and `flutter test --no-pub`.

## 6. Physical-Pixel checklist (blocked item)

The signed-in Pixel's App Check debug token changed when app data was cleared
during this pass. The server now rejects it (`0bd679f1-…`); a call ends with
"could not be authorized" before audio. Register that token in Firebase App
Check (or rebuild with a registered `APP_CHECK_DEBUG_TOKEN`) before the audio
run. No cloud setting has been changed from this workspace.

Once authorized, on the signed-in Pixel:

1. Speaker route, five replies with the tester silent: no false interruption,
   `echo_cancellation=true`, `route=speaker`, `playback_dropped=0`,
   `playback_underruns` stable, `clipped=0` (or explained).
2. Listen to `Sulafat` vs `Achernar`/`Vindemiatrix`/`Callirrhoe` with the same
   `LIVE_CALL_PROBE` text; judge warmth, pacing and pause length.
3. Haptics on: one tick when each reply becomes audible; extra tick only after
   ~20 s and ~45 s of real playback; no tick on queued audio.
4. Haptics off: no tick at all; switch persists after a restart.
5. Early and mid-reply interruptions with haptics on and off: cue stops, echo
   path unchanged, mic still hears talk-over, no false self-interruption.
6. Headphones: AEC/route behaviour and haptics feel the same; mic pickup is not
   affected by the cue.
7. Background/end during a reply: no cue after the call ends.
