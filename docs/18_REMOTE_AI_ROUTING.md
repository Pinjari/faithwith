# Remote AI routing

The Worker reads one routing policy per Chat or Photo Study turn. Photo OCR and explanation share the same policy. Newly started turns read the latest saved order from D1. Flutter keeps the existing Chat and Photo Study APIs.

## Configure the Worker

After a future release, apply migrations through `0011_llm_routing_policy.sql`. Install each provider's API key as a Worker secret before selecting that provider. Gemini and Haiku keep their existing secrets. OpenAI uses `OPENAI_API_KEY`. Keep the keys out of D1.

With `AI_FALLBACK_ENABLED=true`, use an authorized Cloudflare D1 console to save the complete list atomically. This is an example, with Gemini primary, Haiku first backup, and OpenAI second backup.

```sql
INSERT INTO llm_routing_policy (id, targets_json)
VALUES (
  1,
  '[{"provider":"gemini"},{"provider":"anthropic","model":"claude-haiku-5-5"},{"provider":"openai","model":"gpt-5.4-mini"}]'
)
ON CONFLICT(id) DO UPDATE SET targets_json = excluded.targets_json;
```

- Use one to three distinct providers in priority order. A one-entry list selects the provider without a backup. Omit a model to use that provider’s Worker default. The Gemini default can still select its fast or deeper model based on the turn.
- Select models that accept image input and structured output when the policy includes Photo Study. The OpenAI adapter uses the Responses API with text, image input and strict JSON output. It sets `store: false`. [Responses API](https://developers.openai.com/api/reference/resources/responses/methods/create) · [Default OpenAI model](https://developers.openai.com/api/docs/models/gpt-5.4-mini)
- A missing, malformed or uncredentialed D1 policy falls back to the environment settings. If the environment fallback’s key is also missing, the existing Gemini path stays active. Removing the D1 row restores the environment order. The Worker flag can still restore legacy Gemini routing.
- Each stage attempts a provider at most once. Retryable errors advance through the list, including Anthropic overload. Refusals and safety blocks use the existing safe reply. An interrupted stream after provider text begins ends without using another model. The existing circuit breaker applies to the primary and quota is reserved once per turn.
- Before routing real user traffic to a new provider, verify credentials, provider data settings and consent coverage. Check routing with a synthetic request before leaving a new order enabled.

## Live Talk handoff for Flutter

Open `GET /v1/live-call/relay` as a WebSocket with the existing Firebase bearer token in the upgrade request. Live Talk checks the authenticated Firebase UID across devices. Keep the existing `LIVE_CALL_TEST_UID` secret and use the optional comma-separated `LIVE_CALL_PILOT_UIDS` secret to admit additional pilot accounts. Older app builds can keep using `POST /v1/live-call/session` and the direct Gemini transport.

Apply migration `0013_live_call_usage.sql` before deploying the new Worker. Each
Firebase account has ten upstream voice starts per UTC day across relay
connections, direct credentials, and generated reviewed follow-ups. Failed
upstream starts also count. The relay caps each connection at five minutes.
The database stores the UID, date, and count. Daily cleanup removes earlier
days, and account deletion removes the account's usage rows.

The relay checks user transcripts for known crisis and medical emergency
patterns. It buffers up to 20 seconds of reply audio in memory and releases it
after a completed turn with a screened user transcript and an assistant
transcript that passes the spoken checks. It withholds audio when either
transcript is missing or a check fails. The relay does not persist recordings
or transcripts. Voice still goes to the configured provider. The legacy direct
route relies on client-side safety checks, so keep it restricted to the pilot.
The transcript checks have limited language and phrase coverage and require
live provider acceptance before a public rollout.

### Socket contract

- The Worker sends `{"type":"ready","protocol":1,"activityDetection":"manual"}` after an upstream handshake. Wait for it before sending controls or audio. The socket session lasts up to five minutes.
- Client controls are `{"type":"activity.start"}`, `{"type":"activity.end"}`, and `{"type":"interrupt","turnId":"…","playedMs":420}`. Send start before each utterance and end after its final audio frame. An interrupt clears the identified reply. Send a separate start before streaming the next utterance.
- Send microphone audio as binary mono PCM16LE at 16 kHz. Each frame must have an even byte length and contain at most 32,000 bytes. Play incoming binary mono PCM16LE at 24 kHz. Audio frames belong to the currently streaming reply. On `turn.interrupted`, clear its queued playback before handling further audio.
- The server emits `turn.started` when it accepts a new activity, followed by zero or more `transcript` events. Turn events carry a session-scoped `turnId`. Transcript events add `role` of `user` or `assistant`, `text`, and `final`. Append non-final deltas and replace accumulated text when final is true. User captions can arrive after the reply and should be associated by turn ID. Gemini does not expose input transcript turn IDs, so association uses the most recent input activity.
- `turn.completed` marks the end of provider output. Playback can continue from the local queue. `turn.interrupted` also applies to completed turns whose audio is still queued. The Worker drops subsequent audio from an interrupted turn. OpenAI receives a truncation request using the reported playback position. Gemini uses its native activity interruption.
- `safety.stop` ends the call and discards the queued reply. When it includes `guidance`, the client shows that guidance without submitting the transcript for a second lookup.
- `error` carries `code` and a user-facing `message`, then the socket closes. If every provider fails setup, the upgrade returns HTTP 503. An upstream failure after `ready` ends the session, and reconnecting selects a new provider without replaying audio. Existing consent and saved-call continuity endpoints remain available. The relay itself starts a fresh conversation on each connection.

### Configure voice routing

Apply migration `0012_live_routing_policy.sql` before rollout. With no policy row, the relay uses the existing Gemini Live model. Configure the OpenAI key as a Worker secret before selecting OpenAI. Each session reads the separate voice policy once. Updating it changes future connections while current sessions stay with their provider.

```sql
INSERT INTO live_routing_policy (id, targets_json)
VALUES (1, '[{"provider":"gemini"},{"provider":"openai","model":"gpt-realtime-2.1-mini"}]')
ON CONFLICT(id) DO UPDATE SET targets_json = excluded.targets_json;
```

The relay supports Gemini Live and OpenAI Realtime. Haiku remains available for Chat and Photo Study. Voice setup reuses the existing Noah safety and language instructions. The relay keeps upstream credentials on the Worker and does not store calls, audio, or captions. [Google Live API](https://aistudio.google.com/api-reference/live) · [OpenAI Realtime](https://developers.openai.com/api/docs/guides/realtime-conversations)

To repeat the local integration test from the backend directory, run `node --test test/liveRelay.runtime.mjs`. It uses a real local Worker WebSocket with simulated provider peers and synthetic authentication, audio, and transcripts.

## Local verification

The isolated backend passed 78 mocked tests, and the combined working tree passed all 79. The Worker typechecked in both. In loopback workerd with local D1 and synthetic provider responses, a D1 update switched the next SSE turn to OpenAI and a second update switched the following turn to Haiku. No model requests, hosted migration, or deployment were made for this change.

The Live Talk relay passed its local WebSocket integration test for both simulated voice adapters, routing changes on reconnect, startup failover, interruption and stale audio, transcript delivery, frame validation, and close propagation. All 79 default backend tests and TypeScript checks passed on the integrated working tree.

On November 28, 2026, the committed relay passed a loopback test against Gemini 3.8 Live with synthesized speech and synthetic Firebase authentication. Both input and output captions arrived alongside non-silent PCM audio. Interrupting an active reply stopped its audio before the next utterance, which received a complete reply. A second passing run injected an OpenAI HTTP 503 before session setup and verified the same behavior after fallback to real Gemini. The first failover run reached Gemini but its test assertion sampled a silent opening audio frame. The rerun waited for non-silent audio before interrupting. The mocked two-provider runtime test also passed again. Live OpenAI Realtime remains unverified because its local API key is absent. No Flutter integration, push, or deployment.
