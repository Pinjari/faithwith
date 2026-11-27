# 03 — Cloudflare $0 Architecture & Bible RAG Sizing

> **HISTORICAL — superseded as a build plan; still the design rationale for RAG sizing.** The diagram and the pericope
> dimension math remain the reference for how retrieval is meant to work, but several parts describe intent rather than
> code. Current behavior is in [`05_API_SPEC.md`](05_API_SPEC.md).
>
> **Stale model tiers:** the "Fast budget Gemini (Flash-Lite tier)" and "Calibrated high-accuracy Gemini (Pro/Argon tier)"
> labels in §1 step 5 are obsolete. Today's defaults are `gemini-4-hydrogen` for fast work and `gemini-3.8-flash` for deep
> work, with a one-shot `gemini-3.5-flash-lite` fallback for upstream gateway `503`s only. `MODEL_FAST` / `MODEL_DEEP` are
> dashboard-owned Worker vars, and `gemini-3.5-flash-lite` is a fallback, not the fast default.
>
> **Also not implemented:** step 6 ("optional TTS audio generation -> store/serve via R2") and R2 media storage in general.
> `GET /v1/avatar/config` is a `503` placeholder because R2 is unbound. The D1 schema/data-flow, JWKS verification,
> `USE_RAG` toggle and Vectorize sizing **do** match the implementation.

## 1. System Architecture

```text
[Flutter App (Android & iOS)]
  │  - thermion_flutter (3D talking companion + lip-sync)
  │  - Firebase Auth (Google / Apple Sign-In -> JWT)
  │  - RevenueCat SDK (Subscriptions)
  │
  ▼ HTTPS + Bearer JWT
[Cloudflare Worker (Hono API)]
  ├── 1. Verify Firebase JWT (cached Google public JWKS)
  ├── 2. Read user profile (`denomination`, `preferred_translation`, `is_pro`) & `daily_usage` from D1
  ├── 3. Load recent conversation turns + saved `memories` & active `prayer_journal` context
  ├── 4. Smart Toggleable RAG (`USE_RAG === "true"`):
  │      - Skip Vectorize for simple greetings ("Hi", "Amen", "Thanks")
  │      - For emotional struggles, life questions, or Bible study:
  │        a) Embed query (384 dims, multilingual Gemini Embedding)
  │        b) Query Cloudflare Vectorize (`bible-rag`, topK=4)
  │        c) Inject retrieved pericope passages (book, chapter, verse range, translation, text)
  ├── 5. Tiered Gemini Call (via Cloudflare AI Gateway):   # HISTORICAL: tier names stale, see banner
  │      - Casual chat, direct Bible Q&A, image study -> Fast budget Gemini (Flash-Lite tier)
  │      - Grief, anxiety, deep theological nuance -> Calibrated high-accuracy Gemini (Pro/Argon tier)
  ├── 6. Optional TTS audio generation -> store/serve via R2 ($0 egress)
  │      # HISTORICAL / not implemented: no TTS, R2 unbound, audioUrl is always null
  └── 7. Save message in D1 + async memory extraction (`ctx.waitUntil`)
```

## 2. Critical RAG Math: Why Pericope Chunking Beats Verse-by-Verse

Cloudflare Vectorize Free Tier allows **5,000,000 stored dimensions**.

- **BAD (Verse-by-Verse):**
  - Protestant Bible = 31,102 verses × 384 dims = **11,943,168 dimensions** -> **EXCEEDS free tier by 2.4x**, AND causes AI to pull single verses out of context!
- **GOOD (Pericope / Passage Chunking — 3 to 6 verses per chunk):**
  - 31,102 verses grouped by natural section headings / paragraphs = **~5,800–6,500 passage chunks**
  - 6,200 chunks × 384 dims = **2,380,800 dimensions** (less than HALF the 5M free limit!)
  - Leaves **~2.6M free dimensions** for:
    - Deuterocanonical passages (for Catholic/Orthodox users)
    - Curated topical prayers, Psalms by emotion, and study context notes
  - **Bonus:** Retrieval accuracy is dramatically higher because each vector carries full paragraph meaning.

## 3. Multilingual Strategy (Global Users, Single Index)
- Index the clean public-domain **BSB English** pericopes using a **cross-lingual embedding model** (`gemini-embedding-001` with `outputDimensionality: 384`).
- When a user writes in **Spanish, Portuguese, Tagalog, Hindi, French, or Swahili**, the cross-lingual embedding matches the exact English pericope in Vectorize, and Gemini responds naturally in the user's language (or you can fetch the matching verse from `bible.helloao.org` in their local language).

## 4. Instant RAG Toggle
Change `"USE_RAG": "false"` in Cloudflare Dashboard -> Workers -> Settings -> Variables to disable Vectorize lookups globally in seconds without an app update.
