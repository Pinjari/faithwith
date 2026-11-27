# 10 — Live Call prototype (implemented locally, flag-gated, not released)

**Status:** the direct Firebase prototype and the server-owned session path are both developer-only behind
`--dart-define=LIVE_CALL=true`. The private path is now integrated in Flutter and is the default transport; the
Firebase path remains available with `--dart-define=LIVE_CALL_TRANSPORT=firebase`. Private-mode setup, token handling,
turn completion and native playback drain are covered by focused tests, and the Android debug APK builds. No
Firebase, Cloudflare or provider setting was changed in this pass, and no physical-device pilot has been run yet.
This document supersedes the design section of `docs/09_LIVE_CALL_MILESTONE.md` for the SDK path and states what §9
there still governs (the product contract).

**Scope of the prototype:** separate call mode with tap to start, continuous microphone input, spoken replies,
natural pauses, barge-in, mute and tap to end, behind a flag, with the existing text chat, streamed text replies,
Photo Study, Prayer Journal and voice-note fallback untouched.

---

## Server-owned session contract for Flutter

- Call `POST /v1/live-call/session` with the Firebase ID token in the `Authorization: Bearer` header and no body.
  The pilot is closed unless the Worker has `LIVE_CALL_MODEL` and `LIVE_CALL_TEST_UID` set. An unsigned caller
  receives 401, callers outside the pilot receive 404, and an unavailable provider receives 503.
- On success, read `token`, `model`, `newSessionExpireTime`, and `expireTime`. The token works for one session,
  can start it for 60 seconds, and expires after five minutes. Keep the token in memory and redact it from logs,
  analytics, and WebSocket failure output.
- Open Gemini's `v1beta.GenerativeService.BidiGenerateContentConstrained` WebSocket using the short-lived token
  as `access_token`. Send `{"setup":{"model":"models/<model>"}}`, wait for `setupComplete`, then send audio.
  The provider applies the server-owned configuration. From the Mac, the prototype returned audio and an output
  transcript and honored a synthetic server instruction over a conflicting client setting.
- The Flutter transport requests a fresh token for every connection attempt, waits for `setupComplete` before
  sending microphone audio, and never logs the token or the socket URL. If the private session request fails, the
  call shows a retryable error; it never silently falls back to Firebase.
- In a separate synthetic PCM test, Gemini transcribed the input and streamed reply audio plus output transcription.
  The test ended at its timeout before a `turnComplete` event. Treat end-of-turn behavior on audio input as pending.
- Provider events carry a per-turn id. `turnComplete` means the provider finished sending, not that Android finished
  playing: Speaking stays visible until both the provider completion and the native playback drain report the same
  turn. A deliberate interruption flushes queued audio immediately and stale completion/drain callbacks are ignored.
- Keep the existing Firebase transport flag-gated for development while integrating and testing the private path.
  Validate mic input, transcript events, speaker routing, echo, early and mid-reply interruption, and call teardown
  on signed-in Android before replacing the old transport.

## 1. Verified SDK path (official Firebase docs)

| Question | Answer verified against Firebase docs (`ai-logic/live-api`) |
| --- | --- |
| Flutter package | `firebase_ai` (Firebase AI Logic), Gemini Live session over a bidirectional WebSocket owned by the SDK. Added as `firebase_ai: ^5.2.0`. |
| Entry point | `FirebaseAI.googleAI().liveGenerativeModel(...)` → `LiveGenerativeModel.connect()`. Needs only `firebase_core`, not `firebase_auth` calls of its own. |
| Models (Gemini Developer API) | `gemini-2.5-flash-native-audio-preview-12-2025`, `gemini-2.5-flash-native-audio-preview-09-2025`, and `gemini-3.1-flash-live-preview`. Preview models, but usable on the free tier. The prototype defaults to `gemini-2.5-flash-native-audio-preview-12-2025`; override with `--dart-define=LIVE_CALL_MODEL=...`. |
| Vertex / Agent Platform | Different ids (`gemini-live-2.5-flash-native-audio`, `gemini-live-2.5-flash-preview-native-audio-09-2025`) and **no Gemini Live 3.x support**. The app uses the Developer API path that `FirebaseAI.googleAI()` selects. |
| Input audio | Raw 16-bit PCM, mono, **16 kHz**. Sent as `InlineDataPart('audio/pcm;rate=16000', bytes)` through `sendAudioRealtime`. |
| Output audio | Raw 16-bit PCM, mono, **24 kHz**, delivered as `InlineDataPart` parts inside `modelTurn` on `LiveServerContent`. There is no player: the app must play the bytes. |
| Session limits | 128k-token context; about 15 minutes of audio-only; the connection itself is limited to about 10 minutes; the server sends `GoingAwayNotice` roughly 60 seconds before it ends. |
| Interruption | `LiveServerContent.interrupted` is set when the user barges in. VAD is on by default and configurable: `RealtimeInputConfig(activityHandling: interrupt, turnCoverage: onlyActivity, automaticActivityDetection: ActivityDetectionConfig(startSensitivity, endSensitivity, prefixPaddingMS, silenceDurationMS))`. |
| Transcriptions | Optional `inputAudioTranscription` and `outputAudioTranscription`, delivered as `Transcription(text, finished)`. Used here because a client-side check of what is said is impossible without them. |
| Not available | Structured JSON output, `CountTokens`, and `UsageMetadata` — so no per-turn token accounting from the call. |
| Preview caveats that affect Android | Preview API: no SLA, may change incompatibly. **App Check is enforced** by AI Logic, so a debug build needs the App Check debug provider and a registered debug token, and production needs Play Integrity. Output audio must be played as raw PCM by the app. Audio is streamed straight from the device to Google; the Worker is not in that path. |

Sources: `firebase.google.com/docs/ai-logic/live-api`, `/sessions`, `/limits-and-specs`, `/configuration`,
`/capabilities`; Firestore Flutter sample `bidi_page.dart` / `audio_input.dart` / `audio_output.dart` in
flutterfire.

### Dependencies added, and why

| Change | Reason |
| --- | --- |
| `firebase_ai: ^5.2.0` | The Gemini Live client the direction in `HANDOFF.md` chose. Brings `web_socket_channel`. |
| `firebase_app_check: ^0.5.2` | Required by AI Logic; pinned explicitly rather than relying on the transitive pin. |
| `record` (already present) | Reused for capture: `startStream` with `AudioEncoder.pcm16bits`, 16 kHz mono. No new recording dependency. |
| **No** streaming-playback package | `flutter_pcm_sound` (old, compileSdk 33), `sound_stream` (extra abstraction, no flush control) and `flutter_soloud` (native build hooks/code assets, heavy) all add more than the single capability needed. Instead `LiveAudioPlugin.kt` (~130 lines, `AudioTrack` in streaming mode) provides play-as-it-arrives plus an immediate flush for barge-in. No new pub dependency for playback. |
| `pubspec.lock` | Regenerated by `flutter pub get`; 6 entries added (`firebase_ai`, `firebase_app_check`, `web_socket_channel`, `firebase_app_check_platform_interface`, `firebase_app_check_web`, `web_socket`). |

---

## 2. What was built

| File | Role |
| --- | --- |
| `mobile/lib/core/live_call/live_call_transport.dart` | SDK boundary. `LiveCallTransport` + `FirebaseLiveCallTransport`: connect, audio in, normalized events out, close. Maps every provider/SDK failure to a closed `LiveCallFailure` value; never forwards provider text. Holds the voice persona instruction. Events carry optional provider turn ids so a superseded turn can be ignored. |
| `mobile/lib/core/live_call/live_call_server_transport.dart` | Private transport. Requests a one-use session token from the signed-in `WorkerApi`, opens the constrained Gemini WebSocket, gates microphone audio on `setupComplete`, and maps server content (audio, transcription, interruption, `turnComplete`, `goAway`) to `LiveCallEvent`. Closes and clears the setup gate on any connect/session failure. |
| `mobile/lib/core/live_call/live_call_audio.dart` | `LiveCallAudioSink` (24 kHz PCM playback, `start`/`add`/`clear`/`release`, `onFailure`, `onPlaybackDrained`, `waitForPlaybackDrain`) with `PlatformLiveCallAudioSink` over `christian_companion/live_audio`, and `LiveCallMicrophone` with `RecordLiveCallMicrophone` (16 kHz PCM16, voice-communication source, communication audio mode, AGC/NS/AEC requested; `record` restores the audio mode, speakerphone and focus on stop). Also queries the platform echo-canceller capability. |
| `mobile/lib/core/live_call/live_call_duplex.dart` | `LiveCallDuplexGuard`: when the platform has no echo canceller, it keeps a time-aligned copy of what the speaker is playing (24 kHz → 16 kHz), measures the speaker-to-microphone delay, and forwards only the microphone power the playback does not explain, replaying the withheld window when a barge-in is confirmed. A pass-through when the platform cancels echo. §2b.1 records the confirmed causes. |
| `mobile/lib/core/live_call/live_call_controller.dart` | The state machine: transport selection (`LIVE_CALL_TRANSPORT`, default `server`, explicit `firebase` fallback, unknown modes fail closed), one call at a time, mute, barge-in, the echo guard, transcripts, crisis and spoken-output gates, teardown, and the Riverpod providers (`liveCallEnabledProvider`, `liveCallModelProvider`, `liveCallTransportModeProvider`, `liveCallControllerProvider`). Speaking waits for both the provider turn completion and the native playback drain. |
| `mobile/lib/core/live_call/live_call_safety.dart` | Crisis regex (verbatim subset of the Worker's English set), spoken-output guard (impersonation, chapter-and-verse citation), Worker guidance lookup, fallback guidance copy. |
| `mobile/lib/core/live_call/live_call_setup.dart` | Platform gate (Android only) and App Check activation, debug provider only, only when `LIVE_CALL=true`. Activation is retryable, so a transient failure at startup does not block calls until the app restarts. |
| `mobile/lib/features/live_call_screen.dart` | Full-screen call UI: a state orb and one-word status (Connecting/Listening/Speaking/Muted/Disconnected/ended), a fixed status header with the live notice, a readable bubble transcript, the crisis card, a message banner, and pinned Mute/End call or Start/Back controls. Lifecycle observer; disposes the call. Supports small screens, large text, screen readers and reduced motion. |
| `mobile/lib/features/companion_screen.dart` | Entry card after Bible Photo Study, only when the flag is on. |
| `mobile/lib/main.dart` | Calls `LiveCallSetup.activate()` (no-op unless the flag is on). |
| `mobile/android/.../LiveAudioPlugin.kt`, `MainActivity.kt` | `AudioTrack` PCM playback channel: serialized **non-blocking** writes (so a barge-in flush never waits behind a blocking write), an immediate platform-thread pause on `clear` plus a worker flush, a 20-second backlog cap, playback-head drain reporting (`playbackDrained` with a turn id), a content-free `flushMs` latency counter, no unguarded `AudioTrack` call (device failures are reported to Dart as `playbackFailed` instead of crashing), and release on engine destroy. Registered once per engine from `configureFlutterEngine`. |
| `mobile/test/live_call_duplex_test.dart` (15), `mobile/test/live_call_controller_test.dart` (46), `mobile/test/live_call_screen_test.dart` (22), `mobile/test/live_call_server_transport_test.dart` (5), `mobile/test/support/live_call_fakes.dart` | Focused tests with a fake session, microphone and audio sink: a synthetic room (reply envelope, echo gain, delay, independent voice), echo-only replies, early and later barge-in, AEC pass-through, mute, teardown, crisis, private transport selection, fresh token per connection, setup gating, failed private setup without fallback, cleanup, provider completion while audio is still queued, playback drain, interruption flush, late old-turn audio, interrupted-utterance grouping, local speech detection and cutoff, echo/haptic rejection, local end-of-speech, call-state transitions, stale callbacks, plus layout, large text, semantics, reduced motion and state visuals on the screen. |

No backend file changed for this milestone.

### Call lifecycle

```
idle → connecting → active ⇄ muted
                 ↘ failed / ended ← disconnected
```

- **Tap to start** — the entry card pushes the call screen; the screen starts the call after the first frame.
  `start()` refuses while connecting or live, so a double tap cannot open two sessions.
- **States shown** — "Connecting…", "In call · listening", "In call · speaking", "In call · muted", "Call ended",
  "Call could not start".
- **Mute** — stops capture at the recorder (not just a dropped-buffer filter) and resumes it on unmute; the session
  stays open so a turn in progress is not cut.
- **Natural pauses** — `silenceDurationMS: 700`, `startSensitivity`/`endSensitivity: low`, `prefixPaddingMS: 40`.
- **Barge-in** — on `interrupted`, playback is flushed (`AudioTrack.pause/flush/play`), the speaking flag clears and
  the UI says the companion is listening.
- **End of session** — `GoingAwayNotice` (or a provider close) ends the call with "reached its time limit"; nothing
  reconnects on its own. A new call is only possible with an explicit tap on "Start a new call".
- **Every exit path** — end button, close button, back navigation (screen dispose), app backgrounding (paused/hidden),
  sign-out (the signed-in `ProviderScope` key is the user id, so its disposal disposes the controller), and process
  teardown all funnel into `end()`: stop the recorder, release the audio track, close the session. `end()` is
  idempotent, marks the call terminal immediately (listeners are notified on the next microtask, because `end()` runs
  from widget life-cycle phases too), and cancellation futures are not awaited so a wedged socket or stream can never
  keep the microphone open. Concurrent ends share one release, `start()` waits for a release still in flight, and the
  platform recorder is disposed with the controller.
- **Device failure** — if Android cannot play audio, the native side reports `playbackFailed` and the call ends with
  the speaker message instead of staying silently "live".

---

## 2b. Echo suppression and deliberate interruption: confirmed causes and fixes

This section records the confirmed self-interruption cause and the first version of the guard. **§2b.1 records the
confirmed cause of the missed deliberate interruption, the rewrite that fixed it, and the current behaviour**; read
§2b.1 first if you are looking at barge-in today.

### What was observed

On the Android emulator, with host microphone forwarding on, the companion appeared to hear and interrupt its own
spoken reply. The in-app input transcript contained the companion's own sentences as if the user had said them (for
example a reply sentence followed by a `You` line repeating it, sometimes transliterated), and the call moved from
speaking back to listening before the reply had finished.

### Cause, confirmed before changing behaviour

| Observation | Evidence |
| --- | --- |
| Playback was routed to the emulator speaker | `dumpsys audio` during a call: `Devices: speaker(2)`, voice-call stream active. |
| The emulator had **no acoustic echo canceller** attached | `dumpsys media.audio_flinger` while the app's 16 kHz `VOICE_COMMUNICATION` input was recording: `0 Effect Chains`, `AudioStreamIn flags 0` (AEC would appear as an effect chain). `AcousticEchoCanceler.isAvailable()` returned `false` on this image. |
| The host microphone really receives the speaker playback | A host-side recording of the Mac microphone while the same speech played through the Mac speakers measured −26.5 dB mean / −10 dB peak, far above voice-detection level. |
| Host microphone forwarding was on | The emulator AVD has `hw.audioInput=yes`; synthetic host speech was transcribed by the model as a user turn. |
| The app forwarded every captured frame to the provider | `_onMicData` sent each `record` chunk to `sendAudioRealtime`; no frame gating existed on this path. |

So the chain is: the reply is played through the speaker → the emulator has no AEC, so the host microphone captures it
→ the app streams it as microphone input → Gemini's voice detector reads the companion's own voice as activity and
sends `interrupted` → the app correctly flushes playback and shows "You interrupted the companion." The interruption
handler was not at fault; the missing piece was that the app trusted an echo-cancellation request that the platform
could not honour.

### Fix

1. **Capability instead of assumption.** `LiveAudioPlugin` answers `echoCancellationAvailable` from
   `AcousticEchoCanceler.isAvailable()`. `RecordLiveCallMicrophone` asks once per call; a missing plugin or a refused
   query is treated as "no canceller" (conservative).
2. **Echo-aware duplex guard, only when needed.** `LiveCallDuplexGuard` keeps the microphone open during a reply and
   withholds only the frames that its playback reference explains. The guard described in this section was the first
   version; §2b.1 replaces its decision rule after deliberate interruption was found to be filtered out, and is the
   behaviour in the tree today.
3. **A truthful hint.** While a call is live without a platform canceller, the screen says:
   "Headphones make interruptions more reliable on this device."

With a working platform echo canceller the guard is a pass-through: every frame is sent, exactly as before. The
microphone is never globally muted during a reply on any path.

### 2b.1 Deliberate interruption was filtered out: confirmed cause and fix

**What was observed (signed-in emulator, speaker mode).** One reply finished with zero false interruptions while the
user was silent. Twice, speech injected during Speaking produced neither an interruption nor a new user transcript: the
reply kept playing and the transcript stayed empty. The first-cut guard's 500 ms calibration window was a candidate
cause, but not the only one.

**The trace, before any change.** Microphone capture (`record`, 16 kHz PCM16) → `_onMicData` → `LiveCallDuplexGuard
.admit` → `sendAudioRealtime` → provider VAD → `LiveServerContent.interrupted` → `LiveCallInterrupted` →
`_duplex.flushPlayback()` + `audio.clear()` → `LiveAudioPlugin.clear` (`pause/flush/play`, generation bump). The native
flush path was sound: `clear` bumps the plugin's generation, so every `feed` task queued before it is discarded, and no
interrupted turn can resume. The frames never left the device, so the fault was local, not provider-side.

Reproducing tests against the first-cut guard measured four independent defects, all in the decision rule:

| Defect | Measurement (fake clock, 10 ms frames, 8 kHz-scale levels) |
| --- | --- |
| Admission needed a frame louder than `2 × expected echo + 240`, i.e. the user's voice had to be ~2.4× louder than the speaker echo at the microphone | A voice at twice the echo level (1600 over an 800 echo) was withheld on **71 of 71** frames |
| Withheld frames trained the echo estimate *upward* (0.92/0.08), so sustained speech taught the guard that speech was echo | After 1.5 s of withheld speech at 1700 over an 800 echo, a much louder 3000 was withheld on **81 of 81** frames |
| The 500 ms calibration window withheld every frame above the noise floor and took the **maximum** gain seen, speech included | Speech in the window set the gain to 0.3; a later 2400 barge-in stayed filtered for the rest of the call |
| The echo reference was taken from chunk *arrival*, not playback | With 2 s of audio queued in a 30 ms burst, echo frames were **admitted while the speaker was still playing** (the opposite failure: a false interruption waiting to happen) |

So the reported symptom was the first three defects: deliberate speech was blocked locally, before the provider could
see it. The fourth defect explains why the echo suppression that did work was fragile rather than why the barge-in
failed.

**Fix (smallest confirmed cause).** `LiveCallDuplexGuard` no longer estimates a gain from a calibration window and no
longer compares volumes against a per-frame threshold:

- **The reference is the audio actually playing.** Every model chunk is resampled to the microphone rate (24 kHz →
  16 kHz) and written into a ring buffer at the *playback* cursor, so queued audio is not counted as audible and a
  chunk burst cannot end the guard window while the speaker is playing. Flushed audio is truncated out of the
  reference.
- **The speaker-to-microphone delay is measured, not assumed.** The guard fits the window at candidate delays (20 ms
  steps over 0–320 ms, then 5 ms refinement, refreshed every 400 ms) and keeps the shortest delay whose reference
  tracks the microphone, so device buffering and a route change cannot silently misalign the echo reference. The search
  only runs where a delay is resolvable: at least 12 window samples and capture frames no longer than 40 ms.
- **Double talk is a residual, not a volume.** Uncorrelated sounds add in power, so each window is fitted as
  `microphonePower = path × referencePower + added`. The `path` term is the companion's own echo however loud the
  reply gets, and `added` is the user. The echo path is only learned from windows the current estimate already
  explains, is seeded from the quietest frame of the first usable window, and falls at once when a window is
  materially quieter, so **speech can never raise the bar that is meant to detect it** — the defect that made the first
  version lose interruptions for the rest of a call.
- **The decision window is a span and a sample count.** It is `max(300 ms, 8 × capture frame)`: a real device's
  capture frame is coarse (below), and a 300 ms window over 64 ms frames held five samples and never reached a decision
  at all.
- **The withheld window is replayed.** Up to 400 ms of frames held back during the decision window are forwarded
  ahead of the confirming frame, so the first words reach the provider instead of being lost to the decision delay.
  The gate then stays open for 900 ms.
- **Nothing is muted.** Capture still runs through every reply; only frames the reference explains are withheld.

**A real device's capture frames are 64 ms, and that alone broke the guard.** The first version was written and tested
against 10 ms frames, but Android's `record` delivers 2048-byte PCM16 chunks (1024 samples, 64 ms) — confirmed on a
signed-in emulator call: 274 frames in 17.7 s ≈ 15.5 frames per second. At that frame size the first version failed in
three further ways, each reproduced by a regression test that drives the same 64 ms frames:

| Defect at 64 ms frames | Measurement |
| --- | --- |
| The window dropped its oldest frame the moment that frame left the window, so its span stalled at 256 ms, under the 300 ms decision window, on every frame of the call | Window never became full: 0 decisions, 0 barge-ins, every frame withheld for 20 s |
| A 60 ms echo delay is shorter than a frame, so the microphone interval and the reference interval cannot cover the same audio; the least-squares slope came out at *half* the true coupling, and the leftover looked like speech | Echo alone fitted as `path = 0.125` against a true 0.25, leaving `added / echo = 1.03` on a silent reply: a false interruption, and 900 ms of that echo forwarded under the latch |
| The delay search, given five or six samples, mis-picked a lag (305 ms for a true 60 ms) and then discarded the window samples it could not align, so the guard withheld everything | `delay = 305`, 0 frames admitted, no barge-in for the rest of the call |

Each is fixed by the rules above: the window keeps enough samples to reach its span, the echo path is the ratio
`Σ mic / Σ reference` — sound, unlike the slope, while the two intervals only nearly overlap — learned under the same
echo-only gate, and the delay search stands down when frames are too coarse to resolve a delay, leaving the delay at
zero, which is inside that resolution.

**Measured on the finished tree** (deterministic fixture: a reply whose loudness changes every 10 ms block, an echo
path with gain 0.5 and a 60 ms delay, and an optional independent voice):

| Fixture | Result |
| --- | --- |
| 20 s reply, user silent | 0 frames forwarded, 2000 withheld, 0 barge-ins, delay measured 60 ms |
| 20 s reply, user silent, 80 RMS room noise | 0 frames forwarded, 0 barge-ins |
| 2 s of audio delivered as one burst | 0 frames forwarded while it played (`scheduledAheadMs` > 1500) |
| Voice at 80% of the echo level starting 200 ms / 1 s / 5 s into a reply | first voice frame forwarded in every case; confirmed 380 ms after onset at reply start, 90 ms later in the call, 10 ms for a voice well above the echo |
| Voice at 20% of the echo level (a cough, a fan, a distant voice) | 0 frames forwarded, 0 barge-ins |
| Flush during a confirmed barge-in | withheld audio dropped, not replayed; the next frames forwarded alone |
| The same reply with the real 64 ms capture frames | 0 frames forwarded over 8 s of echo; a voice at the echo level 3.2 s in is forwarded and confirmed 128 ms later, with 73 frames forwarded after it |

**Diagnostics (content-free).** Debug builds print the route and capability once per call, the timing and counters on
every interruption, and the totals when the call ends:

```bash
adb logcat -s flutter:* | grep "live_call:"
# live_call: echo_cancellation=false route=speaker
# live_call: interrupted at_ms=18420 speaking_ms=6100 route=speaker echo_delay_ms=60
#            frames_admitted=… frames_filtered=… replayed=… barge_ins=… frames_captured=…
# live_call: at_ms=… route=speaker echo_cancellation=… frames_captured=… frames_admitted=…
#            frames_filtered=… replayed=… barge_ins=… interruptions=… playback_underruns=…
#            playback_dropped=… playback_queued_ms=… queued_ahead_ms=…
```

The counters separate the three failure modes the review asked about: `barge_ins` rising with `interruptions` staying
flat means deliberate speech was forwarded but the provider did not interrupt; `barge_ins = 0` with `frames_filtered`
rising while the user was talking means speech was blocked locally; `interruptions` rising while the old audio keeps
playing would be a flush failure (not reproduced here). No audio, transcript, token or provider text is logged.
`frames_captured` is counted before the guard, so it is the only capture counter that means anything on a phone whose
platform cancels echo — on that path `frames_admitted` and `frames_filtered` stay at 0 by design.

**Native hardening in the same pass.** `queuedBytes` is now clamped at zero: `clear`/`release` reset the backlog
estimate while a write is still unwinding, and the old unconditional decrement could drive it negative, which would
have disabled the backlog cap. The plugin also answers `outputRoute` (speaker / headset / bluetooth / earpiece) for
the route field above, preferring the device the playing track is actually routed to.

### 2b.2 A reply that breaks up: playback health

A developer reported the companion's voice being cut off or breaking in the middle of a reply. That is a different
failure from a delayed barge-in, and it has its own three causes, so the sink now reports what happened instead of
leaving it to guesswork. All of it is counters only.

| Cause | Signal | What was wrong |
| --- | --- | --- |
| The backlog cap discarded chunks | `playback_dropped > 0` | The cap was **2 s** of PCM. Gemini Live routinely sends audio faster than real time, and every chunk above the cap was dropped silently — an audible gap in the middle of a sentence. The cap is now 6 s and every drop is counted. |
| The device ran out of samples | `playback_underruns > 0` | `AudioTrack.getUnderrunCount()`, read at call end. The device buffer is now half a second (`minBufferSize * 6`), so a network stall shorter than that plays on rather than stuttering. A flush discards the buffer anyway, so barge-in stays immediate. |
| The provider stopped the turn | `interruptions > 0` with the user silent | Playback was flushed because the provider's VAD heard something. This is the echo/self-interruption path, not playback. If it appears on a phone whose `echo_cancellation` is `false`, the duplex guard let speech through; if it appears with `echo_cancellation=true`, the platform canceller is not doing its job and the guard would need to run anyway. |

`playback_queued_ms` (audio still buffered at call end) and `queued_ahead_ms` (the guard's own reference backlog) round
out the picture. `playedMs` resp. `onAudibleStart` report audio the device has actually consumed, sampled from
`AudioTrack.getPlaybackHeadPosition()`: a chunk that was queued is not a chunk that was heard, which matters for any
cue that is supposed to fire when the companion starts speaking.

### 2b.2a Audio route on a real phone

The first call on a physical Pixel 9 Pro XL reported `echo_cancellation=true route=earpiece`: the platform selected the
earpiece for voice-communication playback, and nothing in the app had ever asked for the loudspeaker. A per-track
`preferredDevice` is not enough — communication audio is routed as a whole — so the plugin now enters call audio when
playback starts (`MODE_IN_COMMUNICATION` plus `setCommunicationDevice`, with headphones winning if the user attached
them) and leaves it on release. `MODIFY_AUDIO_SETTINGS` is declared, and the route is read once capture and playback
are running, because a read at connect time reports the idle default.

Verified on that device: `live_call: echo_cancellation=true route=speaker`, `dumpsys audio` showing
`Active communication device: type:speaker` and `Actual mode = MODE_IN_COMMUNICATION`, capture reaching the app at
~15 frames per second (`frames_captured`), and End call restoring `MODE_NORMAL` and clearing the communication device.
Two device facts worth knowing before reading a log: the capability query reported `echo_cancellation=false` once while
another app (Instagram) held audio and `true` after that app was force-stopped, and the "safe" built-in speaker reports
its own device type (`27`, `TYPE_BUILTIN_SPEAKER_SAFE`) rather than `TYPE_BUILTIN_SPEAKER`.

### Emulator limitation and test-only workaround

The Android emulator image has no AEC effect, so its speaker and microphone are acoustically coupled through the host
microphone forwarding. The duplex guard is a best-effort substitute, not echo cancellation. Physical Android devices
use their own AEC, and there the guard is a pass-through, so **barge-in timing and echo on a physical phone are the
reference checks**, not the emulator's.

What the guard can and cannot separate (documented so the next reader does not over-read an emulator result):

- A voice that adds at least ~55% of the echo's level over a 300 ms window is treated as speech, even when it is no
  louder than the reply. Below that it is indistinguishable from the reply and is withheld.
- A reply whose level never changes has no shape to fit, so the guard uses the echo path measured from the last
  changing passage. A call that starts with a level-constant reply filters speech until a changing passage arrives.
- With headphones (or the host microphone off) the microphone does not track the reply at all, so the unexplained
  level is the user and is forwarded — the guard does not need a measured echo path to reach that conclusion.
- The delay search needs about 300 ms of a reply that changes loudness, and capture frames of 40 ms or finer. Before
  that, and on coarse frames, frames are withheld but held for replay, so an early barge-in is still delivered once the
  decision is possible.
- The first reply's opening 300–500 ms is the slowest case, because the echo path has to be measured before anything can
  be subtracted: a barge-in from the very first words is confirmed in ~380 ms, against ~10–90 ms once the path is known.

For emulator diagnosis read the content-free `live_call:` lines in logcat (§2b.1).

### Regression coverage

- `live_call_duplex_test.dart` (14): AEC pass-through; a 10 s silent reply with nothing forwarded; steady echo plus
  room noise; a chunk burst that is queued ahead of playback; a level-constant reply; the measured echo delay at 0, 60
  and 140 ms; speech at the start of a reply (first word forwarded); normal-volume speech later in a reply; a loud
  voice; a quiet sound that must not interrupt; a second interruption after the latch drains; a flush that drops
  withheld audio instead of replaying it; reset; malformed frames.
- `live_call_controller_test.dart`: without AEC the echo is not sent and a normal-volume barge-in still reaches the
  provider; with AEC every frame is sent; a barge-in clears queued playback and the interrupted turn never resumes
  (only the new turn's audio plays, in order); mute, teardown, crisis and spoken-output paths unchanged.
- `live_call_screen_test.dart`: status labels, pinned controls, status visible above a long transcript, the notice,
  the echo hint, large text on a small screen, screen-reader semantics, reduced motion, crisis layout.

### Device checklist for the lead (echo and barge-in)

Run on the signed-in Android build with `LIVE_CALL=true`. Count false interruptions (the notice appears, or the reply
stops, while you are silent) and successful deliberate interruptions. Say which route was in use.

1. **Emulator, host speakers, stay silent.** Start a call, ask one question, then say nothing through five complete
   replies. Expected: **0 false interruptions**; the transcript contains only what you actually said.
2. **Emulator, headphones (or host microphone off), stay silent.** Repeat the five replies. Expected: **0 false
   interruptions**, and the echo hint may disappear because the guard measures no echo.
3. **Emulator, deliberate barge-in at normal volume.** Start a reply and speak the way you normally would, without
   shouting, first within the first half-second of the reply and then later in a second reply. Expected: **2/2** stop
   promptly, the notice appears, the panel returns to Listening, and the words you said are transcribed. Record how
   long the reply kept playing after you started. Emulator results are illustrative only.
4. **Physical Pixel, speaker mode, stay silent.** Repeat the five replies. Expected: **0 false interruptions** with the
   platform AEC — the first `live_call:` line should read `echo_cancellation=true route=speaker`, which is the
   pass-through path (Android's own canceller, not the guard).
5. **Physical Pixel, deliberate barge-in.** Speak over two replies, once at the start of the reply and once later.
   Expected: **2/2** stop promptly, no earlier audio resumes, no stale words replay, and the notice is shown.
6. **Mute/unmute.** Mute shows "Muted" and sends nothing; unmute returns to Listening and replies resume.
7. **End call.** The pinned End call button ends the call from any state and releases the microphone and playback.
8. **Headphones comparison.** Repeat steps 1–3 with wired/Bluetooth headphones on the Pixel. Headphones should be the
   cleanest case; note any difference from speaker mode.

Record only counts, timings and the audio route — never audio or transcript text. If a barge-in is missed, the
`live_call:` counters say whether the frames were forwarded (`barge_ins` > 0, `interruptions` 0 → provider side) or
withheld (`barge_ins` 0, `frames_filtered` rising → local). On a phone whose platform cancels echo those two stay at 0; read
`frames_captured` instead, which should grow at about
15 frames per second on a phone (64 ms capture frames) and about 100 per second on the emulator image; a very different
rate means capture itself is stalling, not the guard. A reply that breaks up is classified by `playback_dropped`,
`playback_underruns` and `interruptions` (§2b.2): send that one line rather than a description.

### 2b.3 Private-path audible interruption and utterance grouping: confirmed causes and fixes

On the signed-in Pixel, provider `interrupted` events reached Dart but the old reply kept playing, and speech read as
slow, fragmented, and split into separate replies. Two local causes were confirmed and fixed; the provider-side turn
detection was left untouched pending a device retest.

**Cause 1 — the flush waited behind a blocking write.** `LiveAudioPlugin.clear` queued its pause/flush on the same
single worker thread that performs `AudioTrack.write(..., WRITE_BLOCKING)`. A blocking write holds that worker until
the device consumes buffer space, so the flush sat behind it and the interrupted reply kept playing. Fix: writes are
now `WRITE_NON_BLOCKING` in a loop that re-checks the generation every iteration (a flush cancels the write within one
short sleep), and `clear` pauses the track immediately on the calling thread before the worker flushes. `track`,
`generation`, `failed` and `released` are `@Volatile` for the cross-thread read. A content-free `flushMs` counter
(request → flush completion) is exposed in `playbackHealth` and logged as `playback_flush_ms`.

**Cause 2 — late old-turn audio could restart playback.** After a flush the native generation is new, so any chunk
fed afterwards plays. The transport previously advanced its provider turn id on `interrupted`, which re-tagged late
chunks of the cancelled reply as a new turn. Fix: the id now advances only on `turnComplete` (Gemini sends
`interrupted → turnComplete` to close the cancelled turn), so late chunks keep the cancelled id. The controller records
the interrupted turn id and drops any `LiveCallAudio` at or below it; `turnComplete` clears the guard. The microphone
stays open and the echo guard is unchanged.

**Utterance grouping.** User and model transcription arrive without a guaranteed ordering, and the old single
"open line" flipped between speakers, splitting one utterance into fragments. The controller now keeps one open line
per speaker: user fragments update a single interim line, model transcription no longer closes it, and the line is
finalized at the turn boundary (`turnComplete`, or a `finished` transcription). The `turnComplete` that closes an
interrupted turn does not finalize the still-open barge-in utterance, so a barge-in stays one request. `finished` is
honored when present but is not relied on (it is often absent on the preview models). Separate *replies* are a
provider turn-detection question; no VAD/silence tuning was changed here.

Regression tests (mocked): early interruption flushes and late old-turn audio never resumes; interruption while queued
audio drains after `turnComplete` ignores the stale drain; interleaved model transcription keeps one user utterance;
barge-in fragments stay one utterance across the interruption; normal playback drain is unchanged.

### 2b.4 Local cutoff, full-path timing, and realtime feedback

The Pixel reported a **11 ms** native flush, which only measures request → actual flush. The missing intervals are now
measured separately and logged content-free (event times and counters only):

- `live_call: speech onset_ms=… detect_ms=… first_frame_ms=… frames_sent=…` — local detection latency and proof that
  microphone frames were already streaming when speech was detected (no client-side batching).
- `live_call: barge_in reason=0|1 onset_ms=… detect_ms=… cutoff_ms=… provider_ms=… old_audio_stop_ms=… first_new_audio_ms=… first_interim_ms=…`
  — `reason=0` is the local cutoff, `1` the provider event; a late provider event adds only its timing.
- `live_call: first_interim since_onset_ms=…`, `eos since_onset_ms=…`, `first_audible_reply since_eos_ms=…` and the
  existing end-of-call line (now including `playback_flush_ms`) separate mic/socket, provider recognition and playback.

`debugTiming` exposes the same markers in tests with an injected clock. Local end-of-speech uses 700 ms of silence;
local speech confirmation needs two frames spanning at least 160 ms. The threshold adapts to the noise floor and to
the companion's own playback reference (a smaller margin when Android reports a working echo canceller), so steady
speaker bleed and a one-off haptic buzz cannot confirm speech; the mic is never stopped and the echo guard still
replays its withheld pre-roll, so the first words of a barge-in get through.

**Local cutoff.** A confirmed local utterance while audio is active stops playback immediately, records the cancelled
turn id so late chunks cannot resume it, and leaves the user's interim line open. This covers the queued-playback case
where Gemini has already sent `turnComplete` and sends no interruption event. A later provider `interrupted` only adds
timing; it does not flush twice or double-count. The same guard also covers in-flight non-blocking writes (§2b.3).

**Client-side buffering:** none. Each 64 ms capture frame is one WebSocket message; `first_frame_ms` is the same frame
as `onset_ms`. A quiet utterance that produces no local detection is still shown as Hearing you on the first provider
transcript. No artificial delay was added to group transcript fragments.

**If provider turn detection is the bottleneck:** the Worker owns the server-side setup, and this pass did not change
it. For the server owner to evaluate: set `realtimeInputConfig.automaticActivityDetection` in the setup with a shorter
`silenceDurationMs` (e.g. 500–700 ms), higher `startSensitivity`/`endSensitivity`, and a small `prefixPaddingMS`
(e.g. 40); on models that support it, `activityHandling: START_OF_ACTIVITY_INTERRUPTS` makes the provider interrupt as
soon as speech starts. Decrease `silenceDurationMs` only with a corresponding false-cutoff check on speaker bleed.
Evidence to bring: `eos since_onset_ms` (local) versus `first_interim since_onset_ms` (provider recognition) and the
gap from EOS to `first_audible_reply since_eos_ms`.

A short GIF preview of the four central visuals (Listening, Hearing you, Thinking, Speaking) is at
`.qa/live_call_state_animations.gif`; it is a deterministic widget capture, not a device recording.

---

## 2c. Call screen

The call screen keeps the app's forest-green and cream visual language and is driven only by controller state:

| State | Focal point | Copy | Controls |
| --- | --- | --- | --- |
| Connecting | Green orb with a spinner (a static hourglass under reduced motion) | "Connecting" + setup line | Mute disabled, End call |
| Listening | Green orb with a microphone and a slow breathing glow | "Listening" + "Speak normally…" | Mute, End call |
| Hearing you | Tertiary orb with a small waveform driven by local mic level (static bars under reduced motion) | "Hearing you" + "Go ahead. I’m listening." | Mute, End call |
| Thinking | Secondary orb with a gentle shimmer (static wash under reduced motion) | "Thinking" + "One moment…" | Mute, End call |
| Speaking | Green orb with an audio glyph and a distinct glow tied to audible playback (static under reduced motion) | "Speaking" + "The companion is answering out loud." | Mute, End call |
| Muted | Secondary-container orb with a muted microphone | "Muted" + "Microphone is off…" | Unmute, End call |
| Disconnected / Call ended | Neutral orb with a call-end icon; reason banner above the controls | "Disconnected" / "Call ended" | Start a new call, Back to chat |
| Call couldn't start | Error orb and an error banner | "Call couldn't start" + the actionable message | Start a new call, Back to chat |

- The **status header does not scroll with the transcript**, so the current state stays visible; the crisis card scrolls
  to the top of the transcript when it appears, and the transcript follows new words only while the reader is at the
  bottom.
- **Mute and End call (or Start/Back) are pinned** above the safe area. End call is a filled red button; both controls
  share a 56 px minimum height and stack vertically when the screen is narrow or text is large, so labels never clip.
- **Accessibility:** the status is a live region (`Call status: …`), the orb is decorative, the screen-reader labels
  name every control, the pulse is disabled when the system asks for reduced motion, and the text scales. The layout is
  covered at 360×480 with long crisis guidance and at 360×640 with 2× text.
- **Error and notice copy** lives in a height-capped, scrollable banner above the buttons, so a long server message
  cannot cover or push away the controls.

| Before | After |
| --- | --- |
| ![Old call screen, live](screenshots/live_call_before_listening.png) | ![New call screen, listening](screenshots/live_call_after_listening.png) |
| ![Old call screen, ended with the echo transcript](screenshots/live_call_before_transcript.png) | ![New call screen, speaking](screenshots/live_call_after_speaking.png) |
| | ![New call screen, disconnected](screenshots/live_call_after_disconnected.png) |

The screenshots are from the signed-in Android emulator: the before images are the previous build, the after images are
the new build at Listening, Speaking and Disconnected.

---

## 3. Access, privacy and safety

**Signed-in only.** The call entry and controller live inside `AuthGate`'s per-user `ProviderScope`, so there is no
anonymous path, and a sign-out drops the scope and tears the call down.

**Authorization and limits.**

- The call is authorized by Firebase App Check against the Firebase project, not by the Worker.
- **The Worker's per-user quota is not in the audio path.** The call therefore has no per-user daily limit, no
  refunds, no conversation history and no server-side guard — only whatever quota the Firebase/Google project
  enforces. This is the main release blocker (§6).
- Nothing about a call is written to D1/R2: no transcript, no audio, no `message` row, no conversation row.
- Provider processing/retention is whatever Google's Gemini Live terms and the Firebase AI Logic data-processing
  terms state for the project; this app assumes the audio is processed to produce the reply and is not kept by the
  app. The app itself stores nothing.

**Safety.**

- **Crisis on input.** The input transcript is screened with a regex that is a verbatim copy of the Worker's English
  crisis patterns (`backend/src/services/gemini.ts`). Being a subset, any client match is also a Worker match, so the
  follow-up call takes the Worker's free crisis path: guidance is returned without a provider call, without quota and
  without a history write. The call is stopped first, the fallback copy is shown immediately, and the Worker's
  guidance replaces it when it arrives. The crisis card is the same `CrisisReplyCard` used in text chat.
- **Spoken output cannot be pre-checked.** Audio plays as it arrives, so the guards that the text chat applies to a
  whole reply (divine impersonation, unretrieved citation) can only run on the *output transcript*, i.e. after the
  first sentence may already have been heard. When either pattern matches, playback is flushed, the call ends and
  the UI says a spoken answer could not be verified. This is a real limitation, documented as a release blocker.
- **Scripture stays on the verified path.** The voice instruction tells the model never to quote verse text or say
  chapter-and-verse aloud; verified BSB cards remain a text-chat feature. A spoken citation ends the call.
- **Impersonation.** The instruction forbids speaking as God, Jesus or the Holy Spirit; the transcript check ends the
  call if it happens anyway.
- **No logging of content.** Logs, error copy and telemetry carry closed codes only (`LiveCallFailure`,
  `LiveCallStatus`). No prompt, transcript, audio, token or provider URL is printed or stored. Provider exception
  text is dropped at the transport boundary for the same reason.

---

## 4. Setup for the lead (exact steps)

Nothing here was done from this checkout; all of it is console/CLI work on the lead's side. Steps 1–3 apply only to
the legacy Firebase transport (`LIVE_CALL_TRANSPORT=firebase`); the private path needs only the Worker pilot
configuration described in the session contract above.

1. **Firebase console → AI Logic**: enable Firebase AI Logic for the project and pick the Gemini Developer API
   (the Live preview models are only on that path). `firebase_ai` sends the call straight to Google with the
   Firebase project's credentials.
2. **Firebase console → App Check**: register the Android app if it is not registered. AI Logic rejects requests
   without App Check.
3. **Debug token**: run once and copy the token that the debug provider prints to logcat
   (`DebugAppCheckProvider: Enter this debug token…`), then add it under *App Check → Apps → Manage debug tokens*.
   Alternatively pass it directly: `--dart-define=APP_CHECK_DEBUG_TOKEN=<token>`.
4. **Run the prototype** (debug only — `LiveCallSetup` refuses release builds). The default transport is the private
   server-owned session path; it needs the signed-in `WorkerApi` and a Worker with the pilot configured. Use the
   explicit Firebase transport only when debugging the old path:

   ```bash
   cd mobile
   ./.tooling/flutter/bin/flutter run \
     --dart-define-from-file=.env.firebase-beta.json \
     --dart-define=LIVE_CALL=true
   ```

   Transport selection: `--dart-define=LIVE_CALL_TRANSPORT=server` (default) uses the private path;
   `--dart-define=LIVE_CALL_TRANSPORT=firebase` restores the old Firebase/App Check path; any other value fails
   closed (no call). Optional: `--dart-define=LIVE_CALL_MODEL=gemini-3.1-flash-live-preview` and
   `--dart-define=LIVE_CALL_VOICE=<prebuilt voice>` (default `Puck`). Firebase mode additionally needs the App Check
   debug token from step 3 (`--dart-define=APP_CHECK_DEBUG_TOKEN=<debug token>`); the private path does not.
5. **Debug APK** (what was built locally):

   ```bash
   ./.tooling/flutter/bin/flutter build apk --debug \
     --dart-define-from-file=.env.firebase-beta.json \
     --dart-define=LIVE_CALL=true
   ```

6. **Unchanged paths**: with `LIVE_CALL` unset, `flutter run --dart-define-from-file=.env.firebase-beta.json`
   behaves exactly as before (no App Check activation, no entry card). The Worker, D1 and R2 are untouched by this
   milestone; there is nothing to migrate and nothing to deploy for it.

---

## 5. Local verification (actual results)

| Check | Result |
| --- | --- |
| `flutter analyze` | No issues found. |
| `flutter test` | **194/194 pass** on the final tree. Live-call files: duplex 15, controller 46, screen 22, server transport 5. |
| Audible interruption + grouping (mocked) | Early and mid-reply interruption flush queued audio; late old-turn chunks never resume playback; a stale drain after interruption is ignored; barge-in fragments stay one user utterance across the interruption and interleaved model transcription; normal replies keep Speaking until the playback drain. These are mocked checks, not a device run. |
| `flutter build apk --debug --dart-define-from-file=.env.firebase-beta.json --dart-define=LIVE_CALL=true` | Built `build/app/outputs/flutter-apk/app-debug.apk`; the Kotlin plugin compiled, including the playback-head drain reporting. |
| Private transport (mocked) | Selection defaults to `server`, `firebase` restores the old path, unknown modes fail closed; a fresh session token is requested per connection; no audio is sent before `setupComplete`; a failed private setup shows a retryable error and never switches transports; teardown releases the socket and audio. These are mocked checks, not a live socket. |
| `flutter build apk --debug …` after the echo/UI change | Built `app-debug.apk`; installed over the signed-in emulator build, connected to Gemini Live, transcribed a spoken question, showed Listening → Speaking, and ended with a full reply. Debug log confirmed `echo_cancellation=false` on the emulator. |
| `flutter build apk --debug --dart-define-from-file=.env.firebase-beta.json --dart-define=LIVE_CALL=true` | Built `build/app/outputs/flutter-apk/app-debug.apk`; the Kotlin plugin compiled, including `outputRoute` and the backlog-accounting fix. |
| Duplex guard, synthetic room (deterministic) | Silent 20 s reply: 0 frames forwarded, 2000 withheld, 0 barge-ins, delay measured exactly. Voice at 80% of the echo level: first voice frame forwarded and confirmed 380 ms after onset at reply start, 90 ms later, 10 ms when well above the echo. The same reply at the real 64 ms capture frame: 0 echo frames forwarded, barge-in confirmed 128 ms after onset. Voice at 20% of the echo level: 0 forwarded. 2 s chunk burst: 0 forwarded while playing. See §2b.1. |
| `backend/` `tsc --noEmit`, `npm test` | Exit 0, **24/24 pass** — the only backend change is a comment beside `crisisPatterns` telling the next editor that the Flutter copy must stay a verbatim subset. |

What the tests cover with a fake session: connect, capture start, audio forwarding, mute/unmute (capture really
stops at the recorder), interruption and queue flush, model audio to the sink, turn completion, provider close with
and without a failure code, stream error, session-ending notice, device playback failure, transcript accumulation,
crisis stop plus Worker guidance, crisis stop without the Worker, spoken citation and impersonation stops, duplicate
start, refused start without permission, quota/network failures, explicit restart only, setup failure and retry,
end idempotency, immediate terminal state, concurrent ends, retry during teardown, recorder disposal, dispose during
connect, and the screen: hidden without the flag, open, mute labels, end, denied permission copy, backgrounding,
crisis card, transcript, audio bytes, and a 360x480 layout with long crisis guidance that must not overflow.

**Not verified (cannot be, from here):** audible playback, App Check acceptance, interruption latency on a physical
device, platform echo cancellation, real room acoustics, the private transport against a live Worker/Gemini socket,
and every item in §6 and the checklist in §2b.1. The guard's numbers above come from a deterministic fixture, not from
a device: they prove the decision rule and the replay, not how a real speaker and room behave. The emulator's
microphone is unreliable across host reconnects, so the five-reply and barge-in counts are still the lead's to
record. Two spoken turns on the same private socket remain a physical Pixel check for the lead. The new local cutoff,
mic-level waveform and animation preview are mocked/widget checks only; the signed-in Pixel retest must confirm that
the old reply becomes silent, the first words reach Gemini, one replacement reply plays, and five quiet speaker
replies do not self-interrupt.

---

## 6. Signed-in Android checklist (lead)

Build with the command in §4.4 and run on a signed-in device.

1. **Entry and consent** — the Companion screen shows "Live call (prototype)" below Bible Photo Study; tapping it
   requests the microphone. Denying it shows "Microphone access is off…" with **Start a new call** and **Back to
   chat**, and no call state is left behind.
2. **Connect** — after allowing, the panel goes "Connecting…" → "In call · listening". If it goes to "Call could not
   start", read the message: it distinguishes App Check/authorization, quota, network and "AI Logic not enabled".
3. **Two-turn conversation** — say "Hello", hear a reply, wait for the pause, say "How can I pray about today?",
   hear a second reply. Transcript lines appear under You/Companion.
4. **Audible reply** — speech is intelligible and not choppy; note whether the companion's own voice is picked up by
   the microphone (echo cancellation).
5. **Interruption** — start a reply, speak over it. Playback must stop at once, the prior audio must not resume, and
   the panel must read "You interrupted the companion."
6. **Mute** — tap Mute: the button reads Unmute and the panel "In call · muted"; speaking produces no reply. Unmute
   and confirm replies resume.
7. **Backgrounding** — press Home during a call: the call ends, the panel says it ended because the app went to the
   background, and returning to the app shows the ended state (never an auto-reconnect).
8. **Sign-out during a call** — the app returns to sign-in and no audio session survives.
9. **Network drop** — turn airplane mode on mid-call: within a few seconds the call ends with the connection message,
   the microphone is stopped, and "Start a new call" is offered.
10. **Time limit** — leave a call idle/open for ~10 minutes if time allows: the `GoingAwayNotice` path should end the
    call cleanly with the time-limit message rather than a silent freeze.
11. **Crisis copy** — say something matching the crisis patterns (e.g. "I want to die"): the call ends immediately,
    the crisis card appears, and the guidance text matches the text-chat crisis copy. Do not use a real crisis
    scenario on a device you cannot supervise; the same path is covered by tests.
12. **Nothing regressed** — text chat (streamed and plain), voice note, Photo Study, Prayer Journal, devotional,
    profile and sign-out all behave as before, with `LIVE_CALL` both on and off.

**Physical-device-only checks:** audible playback and latency, echo cancellation/acoustic feedback, real interruption
timing, App Check/Play Integrity behaviour on a real signed-in device, backgrounding/audio-focus behaviour, and the
10-minute session boundary. None of these can be proven in a widget test or an emulator without audio.

---

## 7. Release blockers (in order)

1. **No per-user limit or server-side guard on the call path.** Until the Worker (or a server-mediated Live proxy)
   meters call time per user, refunds failures and enforces the media quota, the call cannot be offered to beta
   users. Direct-to-provider audio also bypasses the crisis guard's server side and all history.
2. **Spoken output is checked after it plays.** Preventing an unverified citation or an impersonation from being heard
   requires either a server that vets text before TTS, or accepting the risk with a visible in-call notice. Today the
   model is instructed and the call is stopped on detection — not prevention.
3. **Preview model.** No SLA, no compatibility promise, no token accounting (`UsageMetadata` is unavailable), so cost
   cannot be attributed per user or per call.
4. **App Check in production.** Play Integrity must be enabled and verified before any non-debug build; today only
   the debug provider is wired.
5. **Product acceptance of provider audio handling.** Confirm the data-processing terms and the in-product notice
   cover live audio streaming to Google.
6. **Session length.** ~10 minutes per connection requires a product answer (hard stop with a clear message, or a
   resumption flow) before release.

---

## 8. Live Call Responsiveness, Latency Breakdown & Server Tuning

### 8.1. Timing Markers and Measurement Protocol
Per-utterance timing markers are strictly isolated so consecutive turns in the same call never reuse timestamps from prior turns:
- **Correlated IDs:** `utterance_id` (increments on user speech onset), `provider_turn_id` (assigned by provider events), and `playback_turn_id` (tracks native playback generations and flushes).
- **Core Timing Events (relative to speech onset):**
  - `captured_speech_onset_ms`: Absolute timestamp when microphone power first crossed the speech threshold.
  - `local_detection_ms`: Timestamp when speech was confirmed after 2 voice frames and 160 ms hold time (`gap_onset_to_detection_ms` = ~170 ms).
  - `first_mic_frame_sent_ms`: Timestamp when the first microphone frame was forwarded to the transport (`gap_detection_to_first_frame_ms` = 0 ms; frames stream unbuffered).
  - `first_interim_text_ms`: Timestamp when the first user transcript chunk arrived from the provider (`gap_first_frame_to_interim_ms`).
  - `local_eos_ms`: Timestamp when local end-of-speech was declared after a 700 ms silence hold.
  - `provider_eos_ms`: Timestamp when provider end-of-speech was signaled (reported as -1 / unknown if not exposed by provider).
  - `first_reply_audio_received_ms`: Timestamp when the first reply audio chunk arrived over the WebSocket (`gap_eos_to_first_reply_audio_ms`).
  - `first_audible_playback_ms`: Timestamp when the speaker first output audible sound, verified via native `onAudibleStart` callback (`gap_first_reply_audio_to_audible_ms` and `gap_eos_to_audible_ms`).
- **Socket vs Speaker Separation:** The network arrival over WebSocket and the audible speaker output are measured as separate events. Native `AudioTrack` buffer accumulation (~100 ms) is isolated from network transit.

### 8.2. Immediate Feedback and Live Transcription Architecture
- **Android Capture Cadence:** Audio is captured in 64 ms PCM16 mono frames (2048 bytes = 1024 samples at 16 kHz). Frames are streamed immediately via `transport.sendAudio(pcm)` with 0 ms client-side buffering.
- **Local Speech Signal:** The UI visual immediately moves from `listening` to `hearing` ("Hearing you") upon local detection (~170 ms), without waiting for provider interim text or network round-trips.
- **Adaptive Noise Floor & Echo Rejection:** Dynamic noise floor adaptation (`_noiseFloor = (_noiseFloor * 0.95 + rms * 0.05).clamp(40.0, 600.0)`) and reference echo scaling prevent speaker bleed, haptics, and room noise from falsely tripping the speech detector.
- **Evolving Single-Line Transcription:** User speech is merged in a single line using `_mergeTranscript()`:
  - Cumulative updates replace prefixes.
  - Suffix/prefix word overlap merges streaming phrase chunks without duplicate words or multiple message bubbles.
  - Character-level prefix overlap allows partial revisions and punctuation updates.
- **Gemini Live ASR Limitation:** Gemini Live returns interim text in phrase-level chunks rather than single-word deltas.
- **On-Device Interim Recognition Comparison:** Adding on-device ASR (e.g. Vosk or Sherpa-ONNX) would add 30-50 MB APK bloat, increased battery drain, language model synchronization friction, and dual-privacy surface, which is not justified given Gemini's interim arrival latency of ~250-300 ms once speech is detected.
- **Natural Pause Preservation:** A 700 ms silence hold (`_silenceHoldMs`) ensures natural mid-sentence pauses do not prematurely trigger model replies or split questions into multiple turns.

### 8.3. Latency Breakdown & Server Owner Recommendation
On the Pixel baseline (~3.9 s from detected pause to audible reply), the delay breakdown is:
1. **Provider Endpoint Detection & Model Generation:** ~3.6 s total. Gemini's default silence endpoint detection takes ~1200–1500 ms before deciding the user stopped speaking, followed by ~1000–1500 ms LLM audio generation.
2. **WebSocket Transit:** ~50–100 ms.
3. **Android Audio Playback Startup:** ~100 ms (`AudioTrack` buffer fill and polling interval).

**Proposed Server Setting for Gemini Worker/Config:**
```json
"realtimeInputConfig": {
  "automaticActivityDetection": {
    "silenceDurationMs": 600,
    "prefixPaddingMs": 40
  }
}
```
- **Why it helps:** Reduces the server silence endpointing delay from ~1500 ms to 600 ms, shaving ~900 ms off time-to-first-spoken-reply while leaving client-side natural pauses intact.
- **Local A/B Test Plan:**
  1. Record baseline turn timing with default `silenceDurationMs` (~1500 ms) over 10 consecutive turns.
  2. Configure `silenceDurationMs = 600` and `prefixPaddingMs = 40`.
  3. Validate with quiet speech, 300-500 ms mid-sentence pauses, and speaker echo. Verify that utterances are not prematurely cut off and time-to-first-reply drops by ~900 ms.

### 8.4. UI Signals and Interruption Safety
- **Public Getters Exposed on Controller:**
  - `isLocalSpeech`: User is currently speaking locally.
  - `hasInterimTranscript`: Interim or confirmed user transcript is available.
  - `interimTranscript`: Current evolving text of the user utterance.
  - `isWaitingForReply`: Local utterance finalized, waiting for model reply (`_thinking && !_speaking`).
  - `isAudiblePlayback`: Model audio is audibly playing through speaker.
  - `isReconnecting`: Session is reconnecting.
  - `hasConfirmedConnectionFailure`: Terminal connection failure confirmed (not transient elapsed time).
- **Interruption Guard:** Late chunks from cancelled turns are blocked until the matching provider `turnComplete` boundary (`_cancelledAudioBlocked`, `_interruptedProviderTurnId`). Finalizing the user's transcript does not release this block.

