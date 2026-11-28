# Chat AI provider fallback

Implemented locally on `ai-fallback` from `120314c`, the last commit on `companion-plus`. All test inputs, images, keys, and provider responses were synthetic.

## Behavior

- Chat and both stages of Photo Study use Gemini first and Claude Haiku 5.5 as backup. Both adapters receive the same system prompt, structured payload, Scripture context, and output schema. The Worker validates the complete answer before exposing it, including Noah’s identity, answer boundaries, citation IDs, and model-flagged crisis handling.
- Timeout, network failure, empty response, and HTTP 429, 500, 502, 503, or 504 allow one backup attempt per generation stage. A completed structured Chat reply with a blank answer also qualifies. In an SSE request, status and heartbeat events can precede failover. Once upstream model text starts, a broken stream ends with the existing client error event and discards the incomplete answer. Explicit provider safety blocks and refusals return the existing localized safety reply.
- The first-text deadline is eight seconds by default. Upstream streams that start in time can run up to the configured total of 25 seconds. A buffered upstream response has to complete within the initial deadline because its first token is unavailable separately. Haiku uses low effort for routine Chat and OCR and medium for turns already classified as deeper. [Anthropic effort guidance](https://platform.claude.com/docs/en/build-with-claude/effort)
- Five retryable primary failures within 60 seconds open a shared D1 circuit for two minutes. Further eligible requests skip the primary while it is open. Provider safety outcomes and client disconnects do not increment the breaker.
- Text and photo prompt crisis and medical checks run before quota, OCR, retrieval, and generation. Image text becomes available only after OCR and is treated as quoted source material. The existing over-quota Gemini safety classifier still handles locally unrecognized cases at the quota limit.
- Each turn reserves one text or media unit across both the daily and monthly counters. Successful failover keeps that reservation. A terminal failure releases it once, including a broken stream with no completed reply. Existing safety, invalid input, and cancellation refund behavior still applies. Attempts for a turn share a random telemetry ID unrelated to the user or conversation. Attempt records include provider, model, stage, latency, reported usage and fallback or failure codes. Usage can be unknown when a provider fails.

## Files changed

| Files | Change |
| --- | --- |
| [backend/src/services/llm/](../backend/src/services/llm/) | Shared provider interface, Gemini gateway and streaming adapter, Anthropic Messages API adapter, bounded response reader, failure classification, and circuit routing. |
| [backend/src/services/gemini.ts](../backend/src/services/gemini.ts), [backend/src/index.ts](../backend/src/index.ts) | Shared prompt and validation for Chat and Photo Study, pre-OCR medical gate, and telemetry within the existing quota lifecycle. |
| [backend/migrations/0010_llm_fallback.sql](../backend/migrations/0010_llm_fallback.sql), [backend/src/services/telemetry.ts](../backend/src/services/telemetry.ts) | Shared breaker state and content-free model attempt telemetry with standard-rate estimates. |
| [backend/wrangler.jsonc](../backend/wrangler.jsonc), [backend/.dev.vars.example](../backend/.dev.vars.example) | Provider selection, model, feature flag, and per-provider deadlines. |
| [backend/test/routes.test.mjs](../backend/test/routes.test.mjs), [backend/test/gemini.test.mjs](../backend/test/gemini.test.mjs) | Synthetic route, provider parity, and cost regression checks. |
| This report, [HANDOFF.md](../HANDOFF.md), [MEMORY.md](../MEMORY.md) | Implementation, verification, and project continuity. |

## Scenario-to-test matrix

| Scenario | Test coverage |
| --- | --- |
| Gemini succeeds on the first attempt and both providers receive the same context | `routes` · **provider-routed Chat succeeds once on Gemini and sends the same grounded context to Haiku** |
| HTTP 429, 500, 502, 503, 504, network failure, empty envelope or body, timeout | `routes` · **each retryable failure uses Haiku exactly once**, with a subtest per trigger |
| Both providers fail, existing friendly error, one refund, no messages saved | `routes` · **both providers failing refunds exactly one reservation and returns the existing friendly error** |
| SSE timeout before text, mid-stream failure, successful primary stream | `routes` · **SSE falls back before text, uses a first-token deadline, and ends cleanly after partial text** |
| Completed SSE with a blank answer | `routes` · **an empty completed upstream SSE reply can fall back before any client text** |
| Missing or blank Anthropic key | `routes` · **a missing Haiku key preserves Gemini-only Chat behavior** |
| JSON Chat or Photo Study request receives an abort signal | `routes` · **disconnected JSON Chat and Photo Study cancel the primary and refund without Haiku** |
| Five failures in a rolling minute, direct fallback, and two-minute recovery | `routes` · **primary circuit opens on five failures within 60 seconds and closes after two minutes** |
| Crisis and medical bypass for Chat, SSE, and photo prompts | `routes` · **local crisis and medical responses bypass providers and RAG before text, SSE, or photo quota** |
| Gemini prompt, streaming and image safety blocks, and Anthropic refusal | `routes` · **provider refusals return the existing safety reply without crossing providers** |
| Image and explanation on Haiku, same OCR instruction, one media charge | `routes` · **Photo Study uses Haiku for image OCR and explanation under one media reservation** |
| Shared answer boundaries and localized crisis results through both adapters | `gemini` · **everyday numerals**, **crisis signals and model triage**, and both **identity** tests, each run for Gemini and Anthropic |
| Per-turn cost estimates and known versus unavailable usage | `gemini` · **model cost estimates use standard rates and include reported reasoning and cache tokens** |

## Estimated cost per turn

Standard paid API rates checked November 28, 2026. The example uses 2,000 uncached input tokens and 300 billed output tokens for a single generation. Gemini counts thinking tokens as output. Actual provider token counts vary. Photo Study makes separate OCR and explanation calls, and a failed primary attempt can still incur provider charges.

| Model | Input / output per million tokens | Example turn |
| --- | ---: | ---: |
| Claude Haiku 5.5, prompts up to 100,000 tokens | $0.10 / $0.50 | $0.00035 |
| Gemini 4 Hydrogen, default fast model | $1.50 / $7.50 | $0.00525 |
| Gemini 3.8 Flash, default deep model | $0.75 / $3.75 through December 31, 2026 | $0.002625 |
| Gemini 3.5 Flash-Lite, existing Gemini-only fallback | $0.30 / $2.50 | $0.00135 |

Haiku’s long-context tier is $0.50 input and $2.50 output per million tokens. Gemini 3.8 Flash rises to $1.50 input and $7.50 output per million tokens on January 1, 2027. [Anthropic standard pricing](https://platform.claude.com/docs/en/about-claude/pricing) · [Google Gemini API pricing](https://aistudio.google.com/docs/pricing)

## Local Haiku smoke test

1. In Claude Console, select the organization you want billed and check its API credit balance. In **API keys → Create key**, choose yourself as the linked account for local testing and select one specific workspace, such as Default. The adapter can use a workspace-scoped key by itself. An all-workspaces key requires an additional workspace header. Add `ANTHROPIC_API_KEY=<your key>` to the existing git-ignored `backend/.dev.vars`. [Claude Console billing](https://platform.claude.com/settings/billing) · [Claude API key setup](https://platform.claude.com/docs/en/get-api-key) · [Cloudflare local secret setup](https://developers.cloudflare.com/workers/configuration/secrets/#local-development-with-secrets)
2. From `backend/`, run the fully mocked `npm test` suite or opt into the following live smoke test. It simulates a Gemini 503 before two synthetic Chat turns, one JSON and one SSE. The only outbound requests are two billable Anthropic Messages API calls. Local SQLite and mock Firebase authentication are built into the test.

   ```sh
   LIVE_ANTHROPIC_SMOKE=1 node --env-file=.dev.vars --import ./test/register.mjs \
     --test --test-name-pattern='live Haiku smoke' test/routes.test.mjs
   ```

3. A pass confirms that both Chat turns completed through `claude-haiku-5-5` with `upstream_503` in telemetry and one quota charge each. To run the separate Photo Study smoke, replace the name pattern with `'live Haiku Photo Study smoke'`. It uploads a generated WebP study note and simulates a Gemini 503 at both the OCR and explanation stages. The test verifies the extracted text, the explanation, and two metered Haiku calls under one media reservation.
4. To test cancellation, use the name pattern `'live Haiku streaming cancellation'`. It cancels the local SSE reader after the Worker consumes a real Haiku text delta, with a simulated Gemini 503 on the canceled turn. One completed mocked turn seeds the quota and history. The test verifies the upstream abort, daily and monthly usage moving from one to two and back to one, and no change to the saved messages.

## Scope and rollout

- Recorded voice still uses Gemini for transcription and the reply. Adding redundancy would require a backup speech-to-text path for M4A and Ogg, followed by the existing transcript safety checks before answer generation.
- Live Talk still uses Gemini’s bidirectional audio session. A backup would need session provisioning, real-time audio input and output, interruption and reconnect handling, and a way to resume without replaying already spoken audio.
- Scripture embeddings, the over-quota safety classifier, and the memory-extraction helper remain Gemini-only. The routed path keeps Gemini’s initial fast/deep choice within one primary attempt. Gemini-only post-draft escalation and the fixed prayer outage response are available on the legacy path when the flag is off.
- Before a future rollout, apply migration `0010` and provision `ANTHROPIC_API_KEY` as a Worker secret. A missing or blank key or `AI_FALLBACK_ENABLED=false` keeps the legacy Gemini path.
- Before enabling failover for real users, confirm the privacy disclosure and consent cover Anthropic processing Chat and Photo Study content, and check the Anthropic workspace retention settings. The in-app first-use notice currently describes a third-party AI service generically. [Apple App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/#data-use-and-sharing) · [Anthropic API retention](https://privacy.claude.com/en/articles/8956058-i-have-a-zero-data-retention-agreement-with-anthropic-what-products-does-it-apply-to)
- The real Haiku smoke test passed for JSON and SSE Chat on November 28, 2026. Both used synthetic input, a simulated Gemini 503, and local quota storage. Haiku initially repeated the requested verse in prose and the guard rejected it. Clarifying the shared prompt’s opening sentence rule resolved the smoke failure without changing the guard. The final test checks the verified citation card and one quota charge per turn. All 74 mocked backend tests and `git diff --check` also passed.
- The live Photo Study smoke passed locally on November 28, 2026. Haiku 5.5 transcribed the synthetic WebP study note and used its text in the explanation, with a simulated Gemini 503 at each stage. Telemetry recorded both Haiku calls under one turn ID. Daily and monthly media counters each increased by one, and text quota was unused. All 74 mocked backend tests and `git diff --check` passed after the test addition.
- The live Haiku cancellation smoke passed locally on November 28, 2026. After Haiku emitted text for a synthetic prompt, the local client canceled its SSE reader. Haiku’s request signal aborted and telemetry recorded the disconnect. The daily and monthly text counters returned from two to one, and the only saved messages were the pre-existing mocked pair. All 74 default backend tests and `git diff --check` passed.
- Earlier verification included Worker type checking and a bundled workerd test covering JSON Chat, SSE, Photo Study, circuit breaker, first-text timeout, mid-stream failure, telemetry, and refunds with local D1 and synthetic providers. Cancellation with an explicit request signal passed for JSON Chat and Photo Study. Local workerd did not deliver a raw socket-close signal, including to a minimal Worker with the same compatibility flag. Failed attempts still timed out and refunded. Hosted disconnect delivery remains unverified. No hosted migration, deployment, push, or remote configuration changes were made.
