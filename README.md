# Christian Companion — Flutter + Cloudflare Worker (free beta)

A multilingual Christian encouragement and Bible-study companion. A Flutter app talks to a Hono Cloudflare Worker that
verifies Firebase ID tokens, applies safety guardrails, optionally retrieves public-domain Scripture, and calls Gemini
through Cloudflare AI Gateway. The app is in a **free beta**: there are no subscriptions, no paid tier in the client, and
no audio or 3D avatar yet.

## What exists today

**Backend** (`backend/`, Hono + D1 + optional Vectorize):

| Route | State |
| --- | --- |
| `GET /health` | Implemented, public. Reports `ok`, `ragEnabled`, resolved `models.fast` / `models.deep`, `timestamp`. |
| `GET /v1/devotional/daily?lang=` | Implemented. Editorial 3-entry BSB rotation per UTC day; reflections in `en`, `es`, `pt`, `fr`, `tl`/`fil`, `hi`, English fallback. |
| `GET /v1/profile`, `PUT /v1/profile` | Implemented. Display name, language, denomination, preferred translation. |
| `/v1/prayers` CRUD (+ `GET /v1/prayers/:id`) | Implemented. Paging, active/answered filter, free cap of 10 cards, and retry-safe saves via a per-save `saveKey`. |
| `POST /v1/chat` | Implemented. Text chat with mood, citations, usage counters. |
| `POST /v1/voice` | Implemented. M4A/Ogg upload, transcription + reply. No TTS, no audio stored. |
| `POST /v1/vision` | Implemented. JPEG/WebP page or study-note OCR + explanation, plus unverified `passageCandidates`. No image stored. |
| `POST /v1/scripture/resolve` | Implemented. Confirms a reference against the local labeled BSB source; no quota and no provider call. |
| `GET /v1/avatar/config` | Placeholder only — `503 Avatar storage unavailable` even with a valid token (R2 unbound). |

Free quotas are 10 text turns and 3 media turns (voice + vision shared) per UTC day; Pro rows get unlimited turns and
`null` remaining counters, but there is no purchase path yet. Not built: `GET /v1/memory`, `DELETE /v1/memory/:id`,
`DELETE /v1/account`, `POST /v1/webhooks/revenuecat`, and any chat-history read route. See
[`docs/05_API_SPEC.md`](docs/05_API_SPEC.md) for the exact contract, error table and planned routes.

**Flutter app** (`mobile/`): a real app, not a template. Firebase Google sign-in (optional Apple path behind a config
flag), the daily devotional, chat with Scripture citation cards, press-to-talk voice notes, Bible photo study with JPEG
conversion and a confirm-the-passage step, the Prayer Journal with recoverable saves, and preferences — all against the
live Worker. `OFFLINE_PREVIEW=true` runs the same UI on
fixtures with no network. Deferred: RevenueCat, TTS audio, R2/avatar, 3D lip-sync. Setup is in
[`mobile/README.md`](mobile/README.md).

Live base URL: `https://christian-companion-api.habitpause.workers.dev`.
Model defaults: `gemini-4-hydrogen` (fast) and `gemini-3.8-flash` (deep), with a one-shot `gemini-3.5-flash-lite`
fallback for upstream `503`s. `MODEL_FAST` / `MODEL_DEEP` are dashboard-owned Worker variables.

## Design points worth keeping

1. **Guardrails before prose.** A local crisis screen returns fixed compassionate guidance with `crisis: true` and no
   model call. Companion prose containing a Scripture reference, a divine-impersonation phrase, or an unretrieved
   citation id fails the request rather than being shown.
2. **Copyright-safe Scripture.** Only public-domain BSB is indexed and displayed; NIV/ESV/NLT/NKJV/CSB are deliberately
   avoided. Citation cards are rendered from the retrieval index, never from model text. Photo Study additionally requires
a user-confirmed reference resolved against the local BSB seed; OCR or model references alone never render a card.
3. **Budget-shaped RAG.** Pericope (3–6 verse) chunks instead of single verses: ~6,000 chunks at 384 dims ≈ 2.3M stored
   dimensions, comfortably inside Vectorize's 5M free limit — and better retrieval context. `USE_RAG` is the only switch.
4. **Every reserved turn is refunded on failure**, including `422`, provider `503` and guardrail rejections.

Unverified or outstanding: R2 activation, avatar serving, TTS, RevenueCat, Apple sign-in end to end, live Pro quota
behavior, and full authenticated smoke coverage of every route. `HANDOFF.md` tracks the per-step verification record.

## Folder contents

- `docs/01_MARKET_AND_PRODUCT_STRATEGY.md` — market/pricing research (**historical**)
- `docs/02_FLUTTER_4WEEK_MASTER_PLAN.md` — original build plan (**historical**)
- `docs/03_ARCHITECTURE_AND_RAG_SIZING.md` — stack diagram + pericope RAG math (**historical**, stale model tiers)
- `docs/04_THEOLOGY_AND_GUARDRAILS.md` — anti-impersonation, denominational handling, crisis limits (**active**)
- `docs/05_API_SPEC.md` — implemented vs planned REST contract, errors, quotas, model routing (**active**)
- `docs/06_3D_AVATAR_LIPSYNC_SPEC.md` — Blender/`thermion_flutter` target spec (**active spec, unbuilt**)
- `docs/07_CHATGPT_SETUP_PROMPT.md` — original bootstrap prompt (**historical**)
- `docs/08_NEXT_BATCH_PLAN.md` — planning for deletion, retention, privacy disclosure and iOS sign-in (planning only)
- `prompts/` — companion system prompt + memory-extraction prompt
- `backend/` — Worker source, D1 migrations, tests, BSB pericope ingestion script
- `mobile/` — Flutter app, tests, Firebase beta config helper

## Toolchain

- Backend: Node `>=24`, Wrangler 4, TypeScript, `node:test`. Run from `backend/`: `npm install`, `npm run
  db:migrate:local`, `npm run typecheck`, `npm test`, `npm run dev`.
- Flutter: verified with **Flutter 3.50.1 / Dart 3.14.0** (stable). `mobile/pubspec.lock` requires Dart `>=3.13.0` and
  Flutter `>=3.47.0`, and `mobile/pubspec.yaml` declares `sdk: '>=3.13.0 <4.0.0'`.

No credentials, service-account files or Firebase config JSON are committed. Local secrets stay in ignored files.
