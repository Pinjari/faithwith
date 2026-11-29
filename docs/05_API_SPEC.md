# 05 — REST API Specification (Flutter ↔ Cloudflare Worker)

**Status:** active contract for the implemented routes below; planning reference for the planned ones.

**Base URL:** `https://christian-companion-api.habitpause.workers.dev`

**Source of truth for this document:** `backend/src/index.ts`, `backend/src/middleware/firebaseAuth.ts`,
`backend/src/services/{gemini,rag,devotional,bsb}.ts`, `backend/wrangler.jsonc` and the files in `backend/migrations/`.
Shapes below were transcribed from that code. This is a static contract document; see `HANDOFF.md` for the checks
actually run and for live status. Nothing here is a claim of live verification.

| Section | State |
| --- | --- |
| `GET /health` | **Implemented** |
| `GET /v1/devotional/daily` | **Implemented** |
| `GET /v1/profile`, `PUT /v1/profile` | **Implemented** |
| `GET /v1/prayers`, `GET /v1/prayers/:id`, `POST/PATCH/DELETE /v1/prayers` | **Implemented** |
| `POST /v1/chat` | **Implemented** (JSON reply, or an opt-in `text/event-stream` reply on the same route) |
| `POST /v1/scripture/resolve` | **Implemented** (local BSB confirmation, no quota) |
| `POST /v1/voice` | **Implemented** (no TTS, no audio storage) |
| `POST /v1/vision` | **Implemented** (no image storage) |
| `POST /v1/live-call/session`, `POST /v1/feedback/report` | **Local changes** for pilot voice selection and reply reporting |
| `GET /v1/billing/status`, `POST /v1/billing/refresh`, `POST /v1/billing/paywall-impression` | **Implemented locally** — server-verified Companion Plus status, RevenueCat sync, rollout flag, and usage counters |
| `DELETE /v1/account`, `GET /account-deletion` | **Implemented locally** — D1 cascade deletion + `deleted_accounts` tombstone and public Play deletion info route |
| `POST /webhooks/revenuecat` | **Implemented locally** (outside `/v1/*` Firebase auth) — shared-secret verified RevenueCat lifecycle sync |
| `GET /v1/avatar/config` | **Implemented as a placeholder** — needs a token, then always `503 Avatar storage unavailable` |
| `GET /v1/memory`, `DELETE /v1/memory/:id`, chat-history reads | **Planned — not implemented** |
| `POST /v1/call/turn`, `POST /v1/call/end` (Live Call) | **Planned — not implemented**; design and Android gates in `docs/09_LIVE_CALL_MILESTONE.md` |

---

## 1. Cross-cutting behavior

### 1.1 Auth
- Every `/v1/*` route is behind Firebase ID-token verification. `GET /health` is public.
- Send `Authorization: Bearer <firebase_id_token>`. Tokens are verified with RS256 against Google's
  `securetoken@system.gserviceaccount.com` JWKS, cached in the Worker isolate.
- `aud` must equal the Worker's `FIREBASE_PROJECT_ID`; `iss` must be `https://securetoken.google.com/<project>`;
  `exp`, `iat`, `auth_time` and (when present) `nbf` must be sane and unexpired; `sub` becomes the user id.
- Missing/invalid token → `401 {"error":"Unauthorized"}` with `WWW-Authenticate: Bearer`.
- `FIREBASE_PROJECT_ID` unset, or the JWKS fetch failing → `503 {"error":"Authentication unavailable"}`.
- The prayer, conversation and memory tables are all scoped by the verified `sub`, so another user's ids return `404`.
- **Webhook mount:** because the Firebase auth middleware is mounted on `/v1/*`, `POST /webhooks/revenuecat` is
  mounted *outside* `/v1/*` and verified with its own shared secret (`REVENUECAT_WEBHOOK_SECRET`). `GET /account-deletion`
  is likewise public outside `/v1/*` to satisfy Google Play's public deletion instructions URL requirement.

### 1.2 Transport
- CORS is enabled for all routes. Every `/v1/*` response carries `Cache-Control: no-store`.
- JSON routes require `Content-Type: application/json` (parameters allowed); anything else → `415 Use application/json`.
- Upload routes require `multipart/form-data`.
- Request body ceilings: JSON `32 KiB`; voice `5,000,000 + 8,192` bytes; vision `2,000,000 + 8,192` bytes.
  Exceeding a ceiling → `413 {"error":"Body too large"}`.
- Unknown JSON properties are rejected (`400`), not ignored.
- Unhandled server errors return `503 {"error":"Service unavailable"}` and never leak provider detail.

### 1.3 Error table

| Status | Body | Where it comes from |
| --- | --- | --- |
| `400` | `{"error":"Invalid request body"}` | JSON body failed schema validation |
| `400` | `{"error":"Invalid devotional language"}` | repeated or malformed `lang` |
| `400` | `{"error":"Invalid prayer filter or page"}` | bad `status`, `limit` or `offset` |
| `400` | `{"error":"Provide one audio file"}` / `{"error":"Provide one image file"}` | missing, empty, or duplicated multipart file field |
| `400` | `{"error":"Invalid upload fields"}` | unknown/duplicated metadata field on an upload |
| `401` | `{"error":"Unauthorized"}` | missing, expired or unverifiable token |
| `403` | `{"error":"Free prayer journal is full","code":"prayer_limit_reached",...}` / `{"error":"Plus prayer journal active limit reached","code":"prayer_limit_reached",...}` | active prayer cap reached (`10` Free / `100` Plus) on save or reopen |
| `409` | `{"error":"Save key already used for a different prayer","code":"save_conflict"}` | a `saveKey` replay whose title, body or `scriptureRef` differs from the stored entry |
| `404` | `{"error":"Prayer not found"}` | unknown id, or another user's id |
| `404` | `{"error":"Conversation not found"}` | `conversationId` belongs to another user |
| `413` | `{"error":"Body too large"}` | JSON or upload body over the ceiling |
| `415` | `{"error":"Use application/json"}` | JSON route without a JSON content type |
| `415` | `{"error":"Use multipart/form-data"}` | upload route without multipart |
| `415` | `{"error":"Upload an M4A or Ogg audio file"}` | extension or container signature is not M4A/Ogg |
| `415` | `{"error":"Upload a JPEG or WebP image"}` | signature bytes are not JPEG or WebP |
| `422` | `{"error":"No intelligible speech detected"}` | transcription returned an empty transcript |
| `422` | `{"error":"No readable text detected"}` | image OCR returned empty text |
| `429` | `{"error":"Daily text limit reached" \| "Monthly text limit reached" \| "Daily media limit reached" \| "Monthly media limit reached","code":"quota_exceeded","limitKind":"daily" \| "monthly","resetAt":"ISO-8601","plan":"free" \| "plus","offerEligible":bool,"usage":{...}}` | daily or monthly tier quota exhausted (or timezone/refresh rate limit); includes `Retry-After` |
| `503` | `{"error":"Authentication unavailable"}` | auth not configured, or JWKS unreachable |
| `503` | `{"error":"Avatar storage unavailable"}` | `GET /v1/avatar/config` placeholder |
| `503` | `{"error":"Service unavailable"}` | provider failure, gateway error, or a guardrail rejection |

`429` sends `Retry-After` as the number of seconds remaining until the next reset in the user's active timezone (`UTC` fallback if unknown), or until the 24h timezone-change / 10-minute refresh lock expires. There is no `5xx` other than `503`, and no `500` is produced by this Worker.

`422` means the model reached the provider successfully but found nothing usable (silent audio, blank page). Both `422`
cases — like every other failure after the quota is reserved — refund that turn, so the user does not lose a daily credit.
Rejected companion prose (an unverified Scripture reference, divine impersonation, or an unretrieved citation id) is
retried-or-refunded the same way and surfaces as `503`, not as partial content. The response body stays generic, but
the Worker logs one content-free record per terminal failure:

```json
{"event":"request_failed","reason":"upstream_429","stage":"voice_transcription","model":"gemini-4-hydrogen",
 "upstream":{"status":429,"providerStatus":"RESOURCE_EXHAUSTED","providerCode":429,"retryAfterSeconds":17,
              "quotaReasons":["RATE_LIMIT_EXCEEDED"]}}
```

`reason` is a closed code: `upstream_<status>` (for example `upstream_503`), `timeout`, `incomplete_response`,
`invalid_json`, `invalid_response`, `prose_rejected`, `network_error`, or `internal_error`. `stage` is one of
`chat`, `voice_transcription`, `voice_reply`, `vision` or `memory`, so a voice failure names whether transcription or
reply generation failed. `model` is the model id actually attempted (after a 503 fallback, the fallback id).
`upstream` appears only for a gateway non-2xx and contains closed values only: the HTTP status, the provider status
token, the provider code, a bounded retry delay in seconds, and up to four provider reason/quota identifiers.
Provider message text, prompts, transcripts, media, tokens and gateway URLs are never logged. Model fallback events
log `{"event":"model_fallback","stage","from","to"}`; a cancelled or disconnected stream logs
`{"event":"stream_client_closed",…}`.

---

## 2. Implemented routes

### 2.1 `GET /health` (public)
```json
{
  "ok": true,
  "ragEnabled": false,
  "models": { "fast": "gemini-4-hydrogen", "deep": "gemini-3.8-flash" },
  "timestamp": "2026-11-23T01:02:03.456Z"
}
```
`ragEnabled` is `USE_RAG === "true"`. `models` reports the *resolved* ids: a dashboard `MODEL_FAST` / `MODEL_DEEP`
override wins over the built-in default. `Cache-Control: no-store`. No auth, no other documented status.

### 2.2 `GET /v1/devotional/daily?lang=en`
Editorial rotation of three public-domain BSB entries, one per UTC day. No AI, storage or Vectorize call.

```json
{
  "date": "2026-11-23",
  "language": "en",
  "verse": {
    "reference": "Psalm 23:1",
    "excerpt": "The LORD is my shepherd; I shall not want.",
    "translation": "BSB",
    "language": "en"
  },
  "reflection": "...",
  "conversationStarter": "..."
}
```
- `lang` is optional (defaults to `en`). Supplying it twice, or with a value that fails
  `^[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})*$`, returns `400`.
- Reflection and starter are editorial in `en`, `es`, `pt`, `fr`, `tl`/`fil` and `hi`; any other well-formed tag falls
  back to English, and `language` reports the language actually used.
- `verse` is always the same English BSB text for every locale — translations are not localized per language.

### 2.3 `GET /v1/profile`
Returns the saved row, or defaults when the user has no row yet:
```json
{ "displayName": null, "preferredLanguage": "en", "denomination": "general", "preferredTranslation": "BSB" }
```

### 2.4 `PUT /v1/profile`
```json
{ "displayName": "Ada", "preferredLanguage": "en", "denomination": "catholic", "preferredTranslation": "BSB", "timezone": "America/New_York" }
```
- `displayName`: optional, nullable, trimmed, 1–100 chars when present.
- `preferredLanguage`: required, max 35 chars, same language-tag pattern as `lang`.
- `denomination`: required, one of `general`, `catholic`, `protestant`, `orthodox`.
- `preferredTranslation`: required, one of `BSB`, `WEB`, `KJV`.
- `timezone`: optional, nullable IANA timezone name (validated with `Intl.DateTimeFormat`; fixed numeric offsets rejected `400`). Changes from an existing non-null timezone are rate-limited to at most once every 24 hours (`429` + `Retry-After`) and take effect at the **next** daily/monthly reset, not mid-day.
- Strict object: extra keys → `400`. Success returns `200` with the stored values (`timezone` included when set) and `displayName` coerced to `null` when omitted. Fields the client did not send are overwritten with defaults/nulls — this is a full replace, not a patch (except `timezone` when omitted keeps the existing value).

### 2.5 Prayer Journal

Prayer object returned by every prayer route:
```json
{
  "id": "b7c0…",
  "title": "Peace at work",
  "body": "Please help me stay calm in Monday's review.",
  "scriptureRef": "Psalm 23:1-4",
  "status": "active",
  "answeredNote": null,
  "answeredAt": null,
  "createdAt": "2026-11-23 01:02:03",
  "updatedAt": "2026-11-23 01:02:03"
}
```

| Route | Request | Response |
| --- | --- | --- |
| `GET /v1/prayers?status=&limit=&offset=` | `status` optional: `active` or `answered`; `limit` 1–100 (default 50); `offset` 0–1,000,000 (default 0) | `200 {"prayers":[ … ]}`, newest `updated_at` first |
| `GET /v1/prayers/:id` | — | `200` prayer object, else `404` |
| `POST /v1/prayers` | `{"title","body","scriptureRef"?,"saveKey"?}` — `title` 1–160, `body` 1–4000, `scriptureRef` 1–160 or `null`, `saveKey` `^[\w-]{8,100}$` | `201` prayer object; `200` with the existing object when the same `saveKey` is replayed unchanged; `409` when that key is replayed with different content; `403` when a free user is at the cap |
| `PATCH /v1/prayers/:id` | any non-empty subset of `title`, `body`, `scriptureRef`, `status`, `answeredNote` (≤2000, nullable) | `200` prayer object, else `404` |
| `DELETE /v1/prayers/:id` | — | `204` with no body, else `404` |

- Patch semantics: `status:"answered"` stamps `answeredAt` once (later patches do not move it) and keeps or replaces
  `answeredNote`. A patch that leaves the prayer `active` (either `status:"active"` or no status on an already-active
  card) clears `answeredNote`, and setting `status:"active"` also clears `answeredAt`. An explicit `scriptureRef: null`
  clears the reference.
- Free tier stores at most **10 active** prayers; verified Plus stores at most **100 active** prayers. Answered
  prayers stay readable after downgrade and do not count toward the active cap. At the cap, `POST /v1/prayers`
  and `PATCH /v1/prayers/:id` reopening an answered prayer (`status:"active"`) return `403` (`code: "prayer_limit_reached"`,
  with `plan`, `activeLimit`, `offerEligible`). Editing an already-active prayer remains allowed.
- `saveKey` makes a save retry-safe. The client generates one key per save attempt and reuses it when retrying
the same save after a network error or timeout. The unique `(user_id, save_key)` index (migration `0002`)
ensures concurrent retries and a lost response resolve to one stored row; an unchanged replay returns `200` with
that row, does not consume the cap, and never duplicates entries. A replay whose `title`, `body` or `scriptureRef`
differs from the stored entry returns `409 {"error":"Save key already used for a different prayer","code":"save_conflict"}`:
the stored entry is never overwritten and no second entry is created, the client keeps the edited draft and tells
the user the original save may already exist. If the first attempt never stored a row (for example a `403` at the
cap), the key is still unused, so a later retry saves the edited content normally. A new save key with identical text
is a separate entry. Keys are scoped to the authenticated user.

### 2.6 `POST /v1/chat`
```json
{
  "conversationId": "conv_001",
  "message": "I am really stressed about losing my job and providing for my family.",
  "mood": "anxious",
  "language": "en",
  "includeAudio": true,
  "includePrayer": true
}
```
| Field | Rules |
| --- | --- |
| `message` | required, trimmed, 1–4000 chars |
| `conversationId` | optional, `^[\w-]{1,100}$`; server generates one when absent |
| `mood` | optional, 1–48 chars; `anxious`/`sad`/`lonely` route to the deep model |
| `language` | optional; defaults to the stored `preferredLanguage` |
| `includePrayer` | optional boolean; `false` suppresses `suggestedPrayer` |
| `includeAudio` | **accepted but ignored** — there is no TTS |

`DELETE /v1/chat/history` returns `204` for the signed-in user. It clears Chat
conversations, their messages, Chat reply reports, and legacy saved Chat memories. It leaves the
user account, prayer journal, and usage counters in place. In-flight replies
cannot restore deleted history. A daily Worker job removes Chat content older
than 30 days and legacy memories older than 90 days. The generation path uses
recent conversation messages without sending prayer journal titles or memory facts.

Noah’s notes are separate from Chat history. `GET /v1/notes` returns the
signed-in account’s notes and whether memory is enabled. `PUT /v1/notes/settings`
accepts `{ "enabled": true }` or `false`; new accounts default to off. When enabled,
`POST /v1/notes` stores explicitly saved text (up to 200 characters, 30 notes).
`PATCH /v1/notes/:id` updates content and `DELETE /v1/notes/:id` deletes the note.
Text Chat uses up to three keyword-matched notes; disabling memory stops future
use without deleting the notes. The 30-day history job and Chat history deletion
leave these notes available under their separate controls.

`GET /v1/chat/recent` returns the latest owned conversation with retained messages,
including up to 40 messages in chronological order, saved prayers and citation
cards. It returns `{ "conversationId": null, "messages": [] }` when no recent
conversation exists. It uses the same 30-day cutoff as generation and is
authenticated, `no-store`, and independent of AI and quota.

`POST /v1/live-call/session` accepts an optional `voice` query parameter for the
allowlisted pilot. The supported IDs are `Sulafat` (default), `Achernar`,
`Vindemiatrix`, `Callirrhoe`, `Aoede`, and `Charon`. The response includes the
voice applied to the one-use Gemini session. Unsupported or repeated voice
values return `400`. Calls use automatic activity detection unless the manual
pilot is enabled and the client requests it.

`POST /v1/feedback/report` saves one signed-in user's selected reply. Send `source`
(`chat` or `live_call`), `reason` (`inaccurate_scripture`, `harmful`, `theology`,
`unhelpful`, or `other`), `reply`, and `citations` (an array of `reference` and
`translation` values). An optional `note` is limited to 500 characters. An
optional Chat `conversationId` must belong to the caller. A successful write
returns `201 {"reportId":"…"}`. The route allows up to 10 stored reports per
account in a rolling day and returns `429` at that limit. The daily cleanup
removes reports older than 30 days. Apply migration `0004_reply_reports.sql`
before releasing this Worker. The report stores no audio.

Response:
```json
{
  "conversationId": "conv_001",
  "reply": "That is a heavy weight to carry…",
  "suggestedPrayer": "Lord, please calm my anxious heart tonight…",
  "detectedEmotion": "anxious",
  "avatarExpression": "empathetic",
  "citations": [
    {
      "translation": "BSB",
      "reference": "Philippians 4:6-7",
      "excerpt": "Be anxious for nothing, but in everything, by prayer and petition…"
    }
  ],
  "crisis": false,
  "audioUrl": null,
  "usage": { "remainingText": 9, "remainingMedia": 3, "isPro": false }
}
```
- `suggestedPrayer` is `null` when the user disabled it, when the model returns none, or on crisis replies.
- Citation cards use passage text from the BSB retrieval index or the local verified BSB seed. Text chat and voice notes
  can use the seed for supported references and a few topics when Vectorize returns no passages or is disabled. Replies
  without a relevant passage return empty `citations`. Citation IDs absent from the supplied passages fail the request.
- `audioUrl` is **always `null`**. No TTS is generated and no audio is stored.
- `crisis` is `true` only on the safety-reply path.
- Both turns are written to `messages` after the reply; a crisis reply is not persisted. Pro users may also trigger
  background memory extraction (see §4).

**Crisis reply** (triggered by the local regex screen before any provider call and before quota reservation):
```json
{
  "conversationId": "conv_001",
  "reply": "I'm glad you told me. Your life matters. If you're in immediate danger, contact local emergency services…",
  "suggestedPrayer": null,
  "detectedEmotion": "sad",
  "avatarExpression": "empathetic",
  "crisis": true,
  "citations": [],
  "audioUrl": null,
  "usage": { "remainingText": 10, "remainingMedia": 3, "isPro": false }
}
```
`usage` echoes the counts without consuming a turn. Voice also returns this shape plus `transcript`.

**Opt-in event stream.** Send `Accept: text/event-stream` with the same authenticated JSON request.
Auth and body-validation errors retain their HTTP statuses. Once the stream starts, it sends these events:

- `status` with `{"stage":"preparing"}` when the request is accepted. `{"stage":"generating"}` follows
  when the Worker starts generating a reply and can repeat if it escalates to the deep model. A local
  crisis match can skip generation.
- `complete` with the ordinary chat response above, including any verified cards. The Worker checks
  the full structured model response before displaying any generated text. The completion includes
  `"streamMode":"buffered"` to identify this delivery contract.
- `error` with a status and content-free code if processing fails after the HTTP headers. For example,
  `{"status":429,"code":"quota_exceeded"}` identifies the app quota, while
  `{"status":503,"code":"upstream_429"}` identifies a gateway limit.

The first `complete` or `error` ends the stream. SSE comment frames keep the connection active while
the provider is quiet. If the Worker detects a disconnect before the history commit starts, it
cancels provider work and refunds the reservation. A successful history commit keeps the turn charged
even if the connection drops before delivery. The client preserves the draft on interruption and
does not automatically resend. Existing JSON clients use the same route.

### 2.7 `POST /v1/voice` (multipart/form-data)
| Part | Rules |
| --- | --- |
| `audio` | exactly one file. Name must end `.m4a` with `ftyp` at bytes 4–8, or `.ogg` starting with `OggS`. Max **5,000,000** bytes. |
| `conversationId` | optional, `^[\w-]{1,100}$` |
| `language` | optional |

No other parts are allowed (`400 Invalid upload fields`). MIME is derived from extension *and* signature bytes, so a
renamed file is rejected with `415`. There is no `mood` part.

Response = the chat shape plus `transcript` (the recognized speech, in the spoken language). The reply is generated from
that transcript; `audioUrl` is `null` and the upload is never persisted. A detected mood may come from the transcription
and is used for routing, but is not echoed as a separate field. Empty transcript → `422`, quota refunded.

Failed gateway requests during transcription or reply generation emit a `voice_model_failed` diagnostic
with stage, attempted model, the content-free reason, and (for a gateway non-2xx) the same closed `upstream`
evidence as `request_failed`. A gateway `429` stays a generic `503` to the client, is never retried onto the
fallback model, and refunds the media turn. The app's own daily quota rejects with HTTP `429` before calling the
gateway, so an `upstream_429` in the logs is a provider/gateway limit and never the app quota.

### 2.8 `POST /v1/vision` (multipart/form-data)
| Part | Rules |
| --- | --- |
| `image` | exactly one file, JPEG (`FF D8 FF`) or WebP (`RIFF…WEBP`) signature. Max **2,000,000** bytes. |
| `prompt` | optional, trimmed, 1–1000 chars. Defaults to "Explain this Bible page or study note in plain language." |
| `conversationId` | optional, `^[\w-]{1,100}$` |
| `language` | optional |

Response = the chat shape plus `extractedText` and `passageCandidates`. `extractedText` is OCR output and is
unverified input, so the client must show it and offer a retake. `passageCandidates` is up to four reference
strings derived from the OCR text plus one reference the model copied from the page; every candidate is a
suggestion only. Confirming one is a separate `POST /v1/scripture/resolve` call that does **not** consume a
media turn. The server forces `includePrayer:false`, so `suggestedPrayer` is **always `null`** on this route, and
citation cards can only come from retrieved Scripture — never from the image. Empty OCR → `422`, quota refunded.
Neither the image nor `extractedText` is stored; the prompt and the companion reply are stored as a
`vision`-modality message pair.

### 2.9 `POST /v1/scripture/resolve`
Confirms a user-approved reference against the single local BSB source (`backend/src/services/bsb.ts`).
It is authenticated, makes no provider call and never touches `daily_usage`.
```json
{ "reference": "Psalm 23:1-3" }
```
| Field | Rules |
| --- | --- |
| `reference` | required, trimmed, 1–120 chars; `Book chapter:verse` or `Book chapter:verse-endVerse` |

Verified response (`200`):
```json
{
  "verified": true,
  "translation": "BSB",
  "source": "Berean Standard Bible (BSB)",
  "reference": "Psalm 23:1-3",
  "verses": [{ "verse": 1, "text": "The LORD is my shepherd; I shall not want." }],
  "text": "The LORD is my shepherd; I shall not want. …"
}
```
Unverified response (`200`, so the client can show a clear unverified state):
```json
{ "verified": false, "reference": "Psalm 23:9", "reason": "not_in_local_source" }
```
`reason` is `invalid_reference`, `unknown_book`, or `not_in_local_source`. A range is verified only when every
verse in it is present locally; partial matches never return text. The seed source is intentionally small, so
the client must omit the Scripture card whenever `verified` is `false`. Only the resolved `text` is Scripture;
the companion reply stays generated prose and the existing chat citation guard is unchanged.
The seed is pinned to one publisher edition, recorded as `bsbEdition` in `backend/src/services/bsb.ts`:
Berean Standard Bible plain text from https://berean.bible/downloads.htm (`bereanbible.com/bsb.txt`,
Last-Modified 2026-07-31T14:02:14Z, 4,331,393 bytes, SHA-256 `2ac3af1d…ca96`, retrieved 2026-11-23).
Every bundled verse was compared against that release. Psalm superscriptions that the publisher prints inside
verse 1 and a closing quotation mark that ends speech begun in an earlier verse are omitted from the quoted text.

### 2.10 `GET /v1/avatar/config`
Currently a placeholder. It is still behind the `/v1/*` auth middleware, so it returns `401` without a token and, with a
valid token, always `503 {"error":"Avatar storage unavailable"}` because R2 is not bound/active. Implemented behavior is
only this status; no `.glb` URL or `sha256` is served yet. See `docs/06`.

---

## 3. Quotas, Safety Screening & Companion Plus Billing

| Tier | Text | Media (voice + vision share one pool) | Active prayer journal |
| --- | --- | --- | --- |
| Free | 5 / day and 100 / calendar month | 1 / day and 20 / calendar month | 10 active (`403` when full) |
| Plus (`companion_plus`) | 25 / day and 500 / billing period | 5 / day and 100 / billing period | 100 active (`403` when full) |

- All limits live in server config (`wrangler.jsonc` / dashboard Worker vars: `FREE_DAILY_TEXT_LIMIT`, `FREE_MONTHLY_TEXT_LIMIT`, `FREE_DAILY_MEDIA_LIMIT`, `FREE_MONTHLY_MEDIA_LIMIT`, `FREE_ACTIVE_PRAYER_LIMIT`, `PLUS_DAILY_TEXT_LIMIT`, `PLUS_MONTHLY_TEXT_LIMIT`, `PLUS_DAILY_MEDIA_LIMIT`, `PLUS_MONTHLY_MEDIA_LIMIT`, `PLUS_ACTIVE_PRAYER_LIMIT`, per-storefront overrides `PLUS_DAILY_TEXT_LIMIT_IN` / `_US`, `PLUS_MONTHLY_TEXT_LIMIT_IN` / `_US`, `PLUS_DAILY_MEDIA_LIMIT_IN` / `_US`, `PLUS_MONTHLY_MEDIA_LIMIT_IN` / `_US`, `PLUS_ACTIVE_PRAYER_LIMIT_IN` / `_US` defaulting to the base Plus limits, and `SAFETY_SCREEN_DAILY_LIMIT`). Malformed integer values fail with `503`.
- Verified subscribers resolve their Plus limits from persisted `users.billing_storefront` (`'IN' | 'US'`, populated from verified RevenueCat/webhook `country_code` or `currency`, with initial request hint fallback only while `billing_storefront` is `NULL`). Client headers cannot override an already-verified subscriber storefront.
- A turn is allowed only if **both** the daily and monthly counters have room; check and increment occur atomically in one D1 `batch` transaction using a per-request reservation token.
- **Resets:** Daily reset occurs at `00:00` in the user's stored account timezone (`UTC` fallback if unknown); timezone edits take effect at the next reset, never mid-day. Free monthly counters reset at `00:00` on the 1st of the calendar month in the active timezone; Plus monthly counters follow the verified subscription `billing_period_start` / `billing_period_end` (starting fresh on upgrade and renewal, and resuming Free's calendar-month usage on downgrade).
- **Reviewed starter exemption & crisis safety:** Reviewed starter replies (`s.*` in `POST /v1/chat`) keep `/v1/chat` and do not consume quota. Pre-quota crisis matches, speech crises, and model-flagged crises never consume daily or monthly quota, stamp `users.safety_suppressed_until` (+24h across devices), and return `offerEligible: false`.
- **Over-quota safety screening:** When a text or voice turn hits `429`, the Worker runs at most one bounded screening call (`gemini-3.5-flash-lite`, 5s timeout, per-UID cap `SAFETY_SCREEN_DAILY_LIMIT`, default `10`/day). Detected crises return `200` safety guidance with 24h suppression; timeouts, upstream errors, or rate-limited checks are treated as inconclusive and force `offerEligible: false` on the `429` response.
- **Every post-reservation failure refunds both daily and monthly turns:** `422`, provider `503`, guardrail rejection, client disconnect before commit, and model-flagged `crisis: true`.
- **Billing & rollout config:** `PAYWALL_SELLING_ENABLED` (default `"false"`), `PRICE_PHASE` (`"launch" | "reduced"`), `LAUNCH_PRICE_INR` (`"499"`), `LAUNCH_PRICE_USD` (`"15.00"`), `ALLOW_SANDBOX_PURCHASES` (`"false"`).

### 3.1 Billing, Deletion & Webhook Routes

| Route | Auth | Purpose |
| --- | --- | --- |
| `GET /v1/billing/status` | Firebase Bearer | Returns `{ sellingEnabled, creditsEnabled, pricePhase, launchPrices, storefront, plan, isPro, status, store, proExpiresAt, periodStart, periodEnd, willRenew, timezone, activeTimezone, safetySuppressed, safetySuppressedUntil, paywallSeen, offerEligible, firstChatOfferEligible, limits: { free, plus, plusByStorefront }, creditPacks, creditConfig, usage }` |
| `POST /v1/billing/refresh` | Firebase Bearer | Rate-limited (10 / 10 min / UID). Queries RevenueCat (`REVENUECAT_SECRET_API_KEY`), filters sandbox in production, atomically updates `is_pro` / `pro_expires_at` + `billing_plan` / `billing_status`, and preserves verified access during a RevenueCat outage (`verificationDegraded: true`). |
| `POST /v1/billing/credits/sync` | Firebase Bearer | Queries RevenueCat (`subscriber.non_subscriptions`), ignores sandbox purchases unless `ALLOW_SANDBOX_PURCHASES=true`, atomically grants any unrecorded credit pack transaction once (`credit_pack_grants`, `credit_ledger`, `credit_balances.bonus_credits`) using Free or verified-Plus amounts even when `CREDITS_ENABLED=false`, and returns `200 { usage }` (or `503` if billing is unconfigured/unavailable). |
| `POST /v1/billing/paywall-impression` | Firebase Bearer | Marks `paywall_offer_seen_at` when `source === "home_first_chat"` and records content-free telemetry (`204`). |
| `DELETE /v1/account` | Firebase Bearer | Inserts `deleted_accounts` tombstone (preventing late webhook recreation), deletes `credit_ledger`, `credit_pack_grants`, `credit_balances`, and `users` (cascading all remaining D1 data), and returns store cancellation notice (`200`). |
| `GET /account-deletion` | Public | HTML instructions page for Google Play's public account deletion URL requirement. |
| `POST /webhooks/revenuecat` | `REVENUECAT_WEBHOOK_SECRET` | Outside `/v1/*`. Dedupes by `event.id`, drops `SANDBOX` when disabled, rejects stale `event_timestamp_ms`, grants pack purchases on `NON_RENEWING_PURCHASE` (`transaction_id` / `original_transaction_id`), revokes pack grants on `REFUND` or `CANCELLATION` (`cancel_reason: "CUSTOMER_SUPPORT"`) without altering Plus entitlement (floored at 0), reconciles subscriptions (including both sides of `TRANSFER`), ignores `deleted_accounts`, and records content-free proceeds/refund/conversion telemetry. |

### 3.2 Credit System (`CREDITS_ENABLED=true`)

When `CREDITS_ENABLED` is `"false"` (default), `/v1/chat`, `/v1/voice`, and `/v1/vision` keep the per-message daily/monthly counters above and omit `usage.credits`. When `CREDITS_ENABLED` is `"true"`:

- **Allowances & Costs (`wrangler.jsonc` vars):** Free = `FREE_DAILY_CREDITS` (`3`) per local day; Plus = `PLUS_WEEKLY_CREDITS` (`140`) per 7-day period anchored at `credit_balances.plus_anchor_at` (set on first verified Plus check and reset after a lapse) with a `PLUS_DAILY_CREDIT_CAP` (`40`) per local day. Text turns cost `CREDIT_COST_TEXT` (`1`); voice and photo turns cost `CREDIT_COST_MEDIA` (`2`). Reviewed starters (`s.*`) and crisis/medical replies remain free, and failed/crisis turns refund their exact spend back to the original `plan`/`bonus` buckets by `request_id`.
- **Spend Order & Packs:** Turns spend `plan` credits first (respecting `PLUS_DAILY_CREDIT_CAP`), then non-expiring `bonus_credits` (which remain usable after the Plus daily cap or weekly limit). Pack config defaults: `faithwith_credits_small` (`60` Free / `100` Plus) and `faithwith_credits_large` (`180` Free / `300` Plus).
- **`usage` shape (`CREDITS_ENABLED=true`):** Keeps legacy 1.0 fields (`dailyTextRemaining = monthlyTextRemaining = floor(totalAvailable / CREDIT_COST_TEXT)`, `dailyMediaRemaining = monthlyMediaRemaining = floor(totalAvailable / CREDIT_COST_MEDIA)`, `dailyTextLimit` / `dailyMediaLimit` = daily credit allowance/cap, `monthlyTextLimit` / `monthlyMediaLimit` = plan credit allowance, `dailyResetAt` = next daily or daily-cap reset, `monthlyResetAt = planResetAt`) alongside `credits`:
  ```json
  {
    "totalAvailable": 3,
    "planRemaining": 3,
    "planLimit": 3,
    "dailyCapRemaining": null,
    "dailyCapLimit": null,
    "bonusRemaining": 0,
    "planResetAt": "2026-12-01T00:00:00.000Z",
    "dailyCapResetAt": null
  }
  ```
- **429 Out-of-Credits Body (`CREDITS_ENABLED=true`):**
  ```json
  {
    "error": "Daily credit limit reached",
    "code": "credits_exhausted",
    "limitKind": "daily",
    "resetAt": "2026-12-01T00:00:00.000Z",
    "plan": "free",
    "offerEligible": true,
    "packsAvailable": true,
    "usage": { "...": "..." }
  }
  ```
  `limitKind` is `"daily"` (Free), `"daily_cap"` (Plus daily cap), or `"weekly"` (Plus weekly limit). Over-quota bounded safety screening (`text` and `voice`) still runs before returning `429`.

`telemetry_events` retains content-free rows (tokens, cost micros, proceeds, refunds, conversion, limit hits by tier/storefront/price phase, no chat/prayer/audio content and no raw UIDs) for 90 days via the daily `0 3 * * *` cron, which also runs `reconcilePendingSubscriptions` for missed-webhook recovery.

---

## 4. Model routing (current defaults)

| Role | Default id | Override |
| --- | --- | --- |
| Fast: chat, voice transcription, vision OCR + explanation, memory extraction | `gemini-4-hydrogen` | `MODEL_FAST` |
| Deep: anxious/sad/lonely moods, pastoral keyword match, `needsPastoralCare` escalation | `gemini-3.8-flash` | `MODEL_DEEP` |
| One-shot fallback | `gemini-3.5-flash-lite` | not configurable |

- `MODEL_FAST` and `MODEL_DEEP` are dashboard-owned Worker variables (`keep_vars: true`; not in `wrangler.jsonc`). Values
  are trimmed and must match `^[\w.-]+$` through the existing gateway validation. Empty/absent → the default above.
- Escalation to the deep model happens when `mood` is `anxious`, `sad` or `lonely`, when the message matches the pastoral
  keyword screen, or when the fast reply sets `needsPastoralCare` (that flag is internal and never returned).
- A single fallback attempt runs per stage (`chat`, `voice_transcription`, `vision`) and only for an **upstream gateway
  503**. Client errors, timeouts/aborts, malformed output and prose rejections are never absorbed. The fallback runs with
  deep thinking disabled and is never retried onto itself. Embeddings have no fallback.
- Generation and embedding calls go through Cloudflare AI Gateway (`AI_GATEWAY_BASE_URL`) with the key passed as the native Gemini query
  parameter; the gateway URL is validated against the expected `gateway.ai.cloudflare.com/v1/<account>/<gateway>/google-ai-studio` shape.
- `USE_RAG=true` additionally embeds the query (`EMBEDDING_MODEL`, 384 dims) and queries Vectorize `bible-rag` with
  `topK: 4`. Greetings and calm single-word openers skip Vectorize, and a retrieval failure can use the local chat seed.

---

## 5. Planned routes (specified here, **not implemented**)

| Planned route | Intent | Notes |
| --- | --- | --- |
| `GET /v1/memory` | List saved companion memories | The `memories` table already exists; there is no read route. |
| `DELETE /v1/memory/:id` | Delete one memory | No route. |
| Chat-history read (e.g. `GET /v1/conversations`, `GET /v1/conversations/:id/messages`) | Rehydrate past threads | `GET /v1/chat/recent` returns up to 40 messages from the latest thread; no multi-thread list endpoint yet. |
| Voice continuity (`PUT /v1/live-call/continuity/*`, `POST /v1/live-call/session`) | Opt-in pilot Live Call & continuity | Implemented locally behind `LIVE_CALL_TEST_UID`; remains outside Companion Plus. |

### 5.1 Cross-call voice continuity (local pilot)

The Flutter app ships an **off-by-default** opt-in. The server owns all saved
content; the client persists only its consent flag for this feature. Capture and resume IDs are held in memory.
Nothing is saved until the person explicitly turns the switch on and the
Worker confirms consent. Enabling while any route is unavailable fails closed,
leaves the switch off, and saves nothing. The app can send one bounded text exchange to the Worker for continuity. Raw audio and full transcripts are never saved for continuity.

| Client call | Required Worker route | Request | Success response | Failure behavior |
| --- | --- | --- | --- | --- |
| `setVoiceContinuityConsent(true/false)` | `PUT /v1/live-call/continuity/consent` | `{"enabled": true}` or `{"enabled": false}` | `204` | Client stays off / reports that the server copy was not confirmed deleted. |
| `voiceContinuityOffer()` | `GET /v1/live-call/continuity/latest` | none | `{"available": true, "resumeId": "…", "updatedAt": "ISO-8601"}` or `{"available": false}` | Offers nothing; call screen shows Retry or Start a new call. Never resumes on failure. |
| `deleteVoiceContinuity()` | `DELETE /v1/live-call/continuity` | none | `204` | Clear message that deletion was not confirmed. |
| `excludeLastVoiceCall()` | `POST /v1/live-call/continuity/exclude` | none | `204` | Message to retry; continuity stays on for later calls. |
| Save on explicit End call | `PUT /v1/live-call/continuity/latest` | `{"captureId":"…","exchange":{"user":"…","reply":"…"}}` | `204` | Stale/revoked captures return `409`. |
| Resume initialization | `POST /v1/live-call/session` | optional body `{"continuity": {"resumeId": "…"}}` | Same one-use session payload as today | A missing/invalid id starts a fresh call with no prior voice context. |

Server requirements for these routes:

- Scoped to the authenticated account on every read, write and resume. After
  sign-out or account switch, the previous account's offer and recap are
  unreachable; the client also drops its in-memory id and scopes the consent
  flag file to the uid.
- At most the **last eligible Voice conversation**. Store a short bounded text
  recap / recent exchange only; no audio, no full transcript. The Worker
  assembles the resumed prompt. Keep this store separate from Chat history and
  Noah's notes, and never surface it in those features.
- A short retention window (proposed: 30 days) and immediate deletion on the
  delete route. Turning consent off deletes the saved recap.
- `resumeId` is one-use. It is consumed when the session is created and must
  not leak into a later fresh call. A fresh session request omits the body.
- Faith questions, admissions and sensitive disclosures are never blocked by
  the setting. The person can exclude the most sensitive call from resumption
  without disabling continuity generally.

Opted-in sessions include `continuity.capture: true` and receive an account-scoped `captureId` when consent is active. Explicit End can save the latest completed exchange (up to 400 and 600 UTF-16 units in the respective fields). A newer capture, completed save, exclusion or deletion invalidates older captures. Deleting also disables consent. The Worker uses retained text only on explicit resume; ordinary calls continue on the existing Gemini connection path.

---

## 6. App & Firebase identifiers

Register matching Firebase apps under `christiancompanion-erp` and place the downloaded configs at `mobile/android/app/google-services.json` and `mobile/ios/Runner/GoogleService-Info.plist` (both gitignored).

| Item | Value |
| --- | --- |
| Firebase project | `christiancompanion-erp` |
| Android `namespace` / `applicationId` | `com.niyatway.biblecompanion` |
| iOS bundle identifier | `com.niyatway.biblecompanion` |

Client setup steps live in `mobile/README.md`. No keys, service-account files or Firebase config JSON are committed or
documented here.
