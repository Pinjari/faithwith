# 09 — Live Call milestone (design, not implemented)

> **Update:** the prototype described here was implemented locally behind `--dart-define=LIVE_CALL=true`; see
> `docs/10_LIVE_CALL_PROTOTYPE.md` for the verified SDK path, what was built, the checks, the Android checklist and
> the release blockers. Nothing is deployed and `05_API_SPEC.md`'s call routes remain **planned**, not live.

**Status:** design only. Nothing in this document ships. There is no `/v1/call/*` route, no call UI and no
full-duplex audio code in this checkout. Voice notes (`POST /v1/voice`, record → stop → explicit Send) remain the
only voice feature, and **text streaming is a separate, already-implemented milestone** (`POST /v1/chat` with
`Accept: text/event-stream`; see `docs/05_API_SPEC.md` §2.6).

**Product target:** a separate call mode with tap to start and tap to end, continuous microphone input during the
call, audible replies, natural pauses, interruption (barge-in) and mute.

**Direction recorded in `HANDOFF.md` (2026-11-23):** the prototype uses the **Firebase AI Logic Flutter/Dart SDK's
Gemini Live session over a bidirectional WebSocket**, with the Worker kept for authorization, quotas and verified
Scripture. This document takes that as the intended first path and states precisely what it costs, what must be
decided, and what must be proven on Android before the call becomes the primary voice experience.

**Current behavior that must not regress:** crisis screen before generation, verified BSB citation cards, per-user
conversation isolation, one shared media quota (3/day free) with refunds on failure, audio never persisted, and
`audioUrl` always `null` (no server TTS).

---

## 1. Why this is a separate mode, not a voice-note toggle

A voice note is one bounded upload with an explicit review step. A call is an open-ended session with a hot
microphone. They differ in every risk that matters:

| Concern | Voice note (today) | Live call |
| --- | --- | --- |
| Microphone | only while the user holds Record | for the whole call |
| Upload units | one file, reviewed before Send | continuous audio, nothing reviewed |
| Latency expectation | a few seconds is acceptable | silence feels broken; barge-in is expected |
| Model calls | 1 transcription + 1 reply, through the Worker | continuous audio streaming, mostly outside it |
| Failure | note stays pending, user retries | mid-call; must not strand the user |
| Cost | 1 media turn | time-based audio streaming |

Keeping them separate means the call can be flag-gated, measured and withdrawn without touching the working
voice-note path (which stays the fallback, and the only voice feature until the gates in §8 pass).

---

## 2. Connection: what the Gemini Live path actually changes

There are two ways to build this. The prototype takes the first because it is the recorded direction; the second
stays in the tree as the fallback and as the yardstick for the safety and cost questions.

### A. Gemini Live session from the client (prototype direction)

The Flutter client opens a bidirectional WebSocket session to Gemini Live through Firebase AI Logic and streams
microphone audio; model audio comes back on the same socket.

What this buys: real full-duplex feel, sub-second barge-in, no per-utterance upload, and no Worker round trip in the
audio path.

What it costs — and these are the design's real problems, not details:

1. **The Worker leaves the audio path.** Today every model reply is produced inside `respond`, where the crisis
   screen, the Scripture-reference guard, the divine-impersonation guard, unretrieved-citation rejection and the
   BSB citation cards all run *before* the user sees anything. A client-side Live session produces audio directly.
   Unless something else screens it, spoken output bypasses all of that.
2. **Quota accounting changes shape.** `daily_usage.media_count` is charged per completed media turn by an atomic D1
   update and refunded on failure. A continuous session has no turn boundary, so "3 media turns/day" no longer
   describes the cost. Time (seconds/minutes) becomes the only honest unit.
3. **History and memory writes have no server hook.** Voice notes write the transcript and reply to `messages` and
   feed Pro memory extraction. A client-only Live session must report its final transcript to the Worker, or history
   silently loses call content and the "reads eight messages for context" behavior breaks.
4. **Authorization must be short-lived.** The session is opened by the client, so whatever authorizes it is exposed
   to the device. A Firebase ID token is acceptable for the Worker because the Worker verifies it server-side; for a
   direct provider session the client needs an **ephemeral, call-scoped credential** minted by the Worker (or an
   equivalent App Check-gated flow), valid for minutes and not reusable after the call.
5. **Mercy on a safety signal is harder.** With per-turn generation, a crisis utterance stops generation. In a live
   session the model is already talking; the app must detect the crisis in the *input* transcript, mute/stop the
   session immediately, and then show the local crisis card.

Non-negotiables if A ships:

- The Worker mints a short-lived, call-scoped authorization after auth + quota reservation, and the client opens the
  session with it. No long-lived key, no provider key in the app.
- The client sends each final input transcript to the Worker (`POST /v1/call/transcript`, authenticated) so the
  crisis screen runs, the reply text is guard-checked, history/quota are written, and citation cards still come from
  local BSB lookups rather than model audio.
- Spoken output is restricted to text that has already passed the guards. If the Live model speaks before the guard
  can run, the audio for that segment must be withheld (buffer-then-play) rather than played and corrected.
- A visible, always-available end/mute control, and a session that ends on backgrounding (§4).

If those turn out to be impossible with the current preview SDK, the honest outcome is **not** "ship it anyway" —
it is to prototype the call shell (audio, lifecycle, mute, barge-in, UI) on top of path B while the safety question
is settled.

### B. Worker turn-based call (fallback and reference)

The client keeps one capture stream, runs local voice-activity detection, and cuts each *utterance* at a natural
pause. Each utterance goes to `POST /v1/call/turn` (the existing 5 MB M4A/Ogg contract), the Worker runs
`transcribeVoice` → crisis screen → `generateReply` → guards → history, and the reply comes back as the same
streamed text contract as text chat. The client speaks it with the platform TTS engine and handles barge-in.

- Keeps every guardrail, the quota reservation/refund and the D1 schema exactly as they are today.
- Costs latency: end-of-speech → first audible syllable is dominated by endpointing + upload + transcription +
  generation + TTS, realistically 1.5–4 s. Natural pauses and barge-in soften that; they do not remove it.
- **This is the yardstick:** if the prototype (A) cannot beat B's latency by a clear margin, A is not worth its
  safety and accounting costs.

---

## 3. Client audio and controls (common to both paths)

- **Continuous capture.** One recorder instance per call, 16 kHz mono PCM16, 200–300 ms frames, with a 300–500 ms
  pre-roll ring buffer so the first syllable is never clipped. Encoded and framed by the path in §2, never queued
  behind a failed segment.
- **Endpointing (path B only).** Local energy/zero-crossing VAD, 600–800 ms silence tail, 25–30 s maximum
  utterance. Silence must not open a turn: audio is sent on speech, never on a timer.
- **Playback.** Audio comes from the Live session (A) or platform TTS (B). Sentence-group playback with a short
  breath between groups; never one flat block.
- **Interruption / barge-in.** Voice above threshold while the companion speaks stops playback immediately
  (target < 200 ms), discards unspoken audio, keeps the completed reply in the transcript, and opens a new user
  turn. The interrupted reply is not re-requested.
- **Echo.** Speaker output re-enters the mic. Use the platform voice-communication audio mode with AEC, plus a
  "don't listen while speaking" gate with an echo tail guard. Never treat the companion's own voice as user speech:
  this is the most likely source of runaway turns and must be proven on device (§8.4).
- **Mute.** Stops capture, VAD and session input at the source, clears the pre-roll, and sends/uploads nothing while
  muted. Unmute starts a fresh capture stream with a fresh pre-roll.
- **State must always be visible:** `Connecting`, `Listening`, `Speaking`, `Muted`, `Reconnecting`, `Ended`, with a
  persistent banner and an in-reach end button.

---

## 4. Lifecycle and permissions

| Event | Required behavior |
| --- | --- |
| Tap to start | Request microphone permission **at tap time**, never on screen load. Start capture only after the grant. |
| Permission denied | Explain and stop; offer "Use a voice note instead" and a Settings deep link for permanent denial. Never fall back to silent recording. |
| Tap to end | Stop capture and playback, close/cancel the session, release the credential, delete temp audio, show a short call summary, return to Companion. |
| Backgrounding / screen off | Milestone 1 **ends the call** (`AppLifecycleState.paused`/`inactive`): stop capture within ~1 s, cancel the session, release the credential. No foreground service, no persistent mic notification, no recording the user cannot see. |
| Surviving background | Out of scope for milestone 1. It needs an Android `microphone`-type foreground service (Android 14+ permission pair), a visible notification and a Play-policy justification; that is a separate reviewed decision. |
| Another app takes the mic | End the call, release the credential, explain why. |
| Permission revoked mid-call | End the call, delete temp audio, explain. |
| Headset/route change | Stop playback, keep the session, continue on the new route; never switch routes mid-sentence silently. |
| OS kill | Nothing to resume: sessions are in-memory and audio is not retained. |

---

## 5. Authorization and disconnects

- **Short-lived, call-scoped authorization.** The Worker mints it after verifying the Firebase ID token and
  reserving quota, returns it with the call's `callId`, and never logs it. It must expire within the expected call
  length (target ≤ 10 minutes), be bound to the verified UID, and stop working when the call ends. The exact
  ephemeral-token mechanism of the current Firebase AI Logic preview must be confirmed against its docs before the
  prototype depends on it; if it is unavailable, path B needs no new credential at all (each turn is a normal
  authenticated HTTPS request).
- **Token refresh.** A Firebase ID token lives ~1 h; a long call can outlive it. Refresh before each Worker
  interaction (force refresh on `401`). If refresh fails, end the call cleanly instead of retrying into `401`s.
- **Provider session close/disconnect.** Treat as a failed turn, not a crash: stop capture, show `Reconnecting` for
  one bounded window (single attempt, no loop), then end the call with the mapped reason. Never replay buffered
  audio automatically — a replay would double-count usage and can duplicate history.
- **No pipelining.** One in-flight turn/segment at a time so "never resend the same audio" is enforceable.
- **Mid-reply disconnect.** If the reply was generated, validated and committed, the turn stays charged and the text
  is in history; the client shows "Call ended" and the text on return. Before the commit, the reservation is
  refunded and nothing is stored — the same rule as the existing streamed text route.

---

## 6. Usage limits (decision required)

Free media quota today is **3 shared media turns per UTC day** (voice notes + Photo Study), enforced by one atomic
D1 write and refunded on failure. A call has no natural turn boundary. Options:

1. **Live path: charge call time, not turns.** Reserve a short block (for example 60 s) up front, top it up while the
   call runs, and stop the call at the daily allowance. Refund unused reserved time. This needs a migration
   (`usage` seconds column) and dashboard-limit vars — a schema change, so it is a deliberate pre-deployment step,
   not a silent one.
2. **Live path prototype with a hard local cap and no charge.** Acceptable only for the internal prototype, and only
   if the call UI states that usage is not yet metered. It must not reach beta users.
3. **Turn-based path: one media turn per completed utterance, cap 3/day, count shown in the call UI.** No schema
   change, reuses the refund logic, keeps Photo Study and voice notes in the same budget.

Whatever is chosen: failed/aborted turns and abandoned reservations are refunded; Pro accounts skip the daily cap but
keep a per-minute abuse ceiling; the call UI states the cost before the call starts; and the decision is recorded in
`docs/05_API_SPEC.md` and `wrangler.jsonc` before anyone outside the team uses it.

---

## 7. Safety, privacy and audio retention

- **Crisis screen on the input transcript, before any reply is spoken.** The existing local crisis regex runs on
  every final transcript. On a match: stop playback immediately, show the crisis card with the backend guidance
  verbatim, and stop generating. No invented hotline numbers, no language→location inference — the card's current
  rules stand.
- **Guardrail rejections are audible and short.** If the reply text is rejected (`prose_rejected`: Scripture
  citation, divine impersonation, unretrieved citation), the spoken fallback is "I can't answer that one safely —
  you can ask another way", plus the text card. Guard rejection never reads the rejected prose aloud.
- **Verified Scripture cards** still come only from the local BSB index (`resolvePassage`); audio is never the source
  of quoted verse text. A call may show cards in the transcript.
- **Audio retention: none.** Frames live in memory and in at most one temp file per segment, deleted after upload and
  on end/dispose. No recordings on disk, no R2 bucket, no server-side audio. Calls cannot be replayed or exported.
- **Transcripts are history.** Call transcripts and replies are stored in `messages` with a call modality, like voice
  notes today. The first-use notice and privacy disclosure must say that plainly *before* the feature is enabled, and
  the planned chat retention/read-back/delete work must cover call transcripts too.
- **Visible recording state** for the whole session; no call continues after the screen is gone (§4).

---

## 8. What must be proven on Android before this becomes the primary voice experience

Every item needs a signed-in build on a **physical Android device** against the real configuration. Unit tests and
the emulator's synthetic audio injection do not count as evidence for audio behavior.

1. **Real speech, real device.** Tap-to-start, permission prompt, capture, endpointing (path B) or session input
   (path A), with a live human voice — including a quiet speaker and a noisy room.
2. **Latency budget.** Measure the user's last syllable → first audible reply syllable, p50 and p95, for a
   three-sentence answer. Target p50 < 1.5 s, p95 < 3 s. If the call is not clearly faster than the voice-note flow,
   it does not replace it.
3. **Barge-in.** Speaking over the reply stops audio within ~200 ms, exactly once, with no duplicate turn and no
   re-request of the interrupted reply.
4. **No self-echo turns.** On speakerphone, ten consecutive exchanges produce zero turns triggered by the
   companion's own voice, and the echo gate never clips the first word of a real reply.
5. **Foreground/background matrix.** Home, recents, lock, screen-off 30 s, another app taking the mic, permission
   revoked: capture stops, the credential is released, the turn is refunded, the mic is free, and the state is
   explained — every time.
6. **Failure recovery.** Provider 429/503, provider timeout and airplane mode mid-call each end or hold the call
   gracefully, refund the reservation, show the mapped copy, and never resend the same audio. A 429 must not trigger
   a retry storm.
7. **Quota truth.** Server-side usage after a scripted call equals what the UI showed, including one forced failure.
8. **Safety behavior.** A crisis utterance and a guard-rejected reply are both handled audibly and visibly, with the
   card, and no invented content is ever spoken.
9. **Authorization lifecycle.** An expired/closed call credential cannot open a new session; a second account cannot
   use another call's credential; the credential never appears in logs.
10. **TTS and accessibility on the fallback path.** No installed speech engine, voices still downloading, and silent
    mode: the call degrades to text with an explanation instead of going silent. TalkBack announces
    `Listening`/`Speaking`/`Muted`.
11. **Cost and thermals.** Data, battery and device temperature for one 5-minute call, measured once and recorded.

Only after all of these pass — with §6 decided and the safety path in §7 enforced — does the call become the default
voice entry point. Until then it is flag-gated, and voice notes remain primary.

---

## 9. Planned API surface (not implemented)

| Route | Shape |
| --- | --- |
| `POST /v1/call/session` | Authenticated JSON. Verifies the ID token, reserves usage, returns `{callId, expiresAt, authorization}` where `authorization` is the short-lived call-scoped credential (or, for path B, nothing but `callId`). Never logged. |
| `POST /v1/call/turn` | Path B only. Multipart `audio` (`.m4a`/`.ogg`, ≤ 5 MB) + `callId`. Same auth, quota, crisis, guard and history rules as `/v1/voice`. `Accept: text/event-stream` returns `status` then `complete` with `{callId, transcript, reply, citations, crisis, usage, streamMode}`. |
| `POST /v1/call/transcript` | Path A only. Authenticated JSON `{callId, transcript, replyText}`. Runs the crisis screen and guards on the text, writes the `messages` pair, returns citation cards resolved locally, and rejects text the guards reject so the client can mute that segment. |
| `POST /v1/call/end` | Authenticated, idempotent, no charge: marks the call closed, refunds unused reserved time, releases the credential. Never deletes history the user already saw. |

Path B should reuse `respond` rather than duplicate it: a call turn is the existing voice pipeline plus a `callId`
and a `modality: 'call'` value. `docs/05_API_SPEC.md` lists these as planned until the contract is agreed.

---

## 10. Out of scope for this milestone

- Surviving backgrounding with a foreground service.
- Voice cloning, saved recordings, server-side TTS, or call export.
- Multi-device handoff, group calls, or two-person barge-in.
- Any change to model defaults, AI Gateway configuration, or the quota schema without an explicit decision (§6).
- Text streaming work, which is already implemented and documented separately.
