# 01 — Deep Market & Product Strategy (Christian AI Companion)

> **HISTORICAL — superseded.** This is the original starter-kit research note, kept for product rationale and pricing
> assumptions only. Do not treat its feature list, tier limits or revenue figures as a description of the shipped app.
> Current, verified state is in [`05_API_SPEC.md`](05_API_SPEC.md), [`../README.md`](../README.md) and `../HANDOFF.md`.
> Known drift from the current build: personalized audio prayers / TTS, a talking 3D avatar, and RevenueCat
> subscriptions are **not implemented**; the companion is a text/voice/vision chat with a Prayer Journal, and the free
> tier's 10 text + 3 media turns/day and 10-card journal cap are the only live limits.

## 1. Why the Christian App Market Is a Strong Solo-Dev Bet
- **Proven High Willingness to Pay:** Leading Christian faith/AI apps (e.g., Bible Chat reaching ~$1.5M/mo estimated revenue, alongside Hallow, Glorify, and Pray.com) prove users gladly subscribe ($7.99–$12.99/mo or $49–$69/yr) for daily peace, Scripture clarity, and guided prayer.
- **High-LTV Global Footprint:** Strong paid conversion in the US, UK, Canada, Australia, and Europe, paired with massive organic volume in Brazil (Portuguese), Latin America (Spanish), Philippines (English/Tagalog), Sub-Saharan Africa, and India.
- **Your Unique Angle:** Most Bible AI apps are plain text chatboxes. Combining **Scripture-grounded encouragement + a friendly talking 3D companion + Prayer Journal** stands out immediately in short-form vertical videos (TikTok / Reels / Shorts) and app store screenshots.

## 2. Winning Retention Loop (Why Users Open Every Day)
Do not launch "just a chat box." Build around a simple 2-minute daily ritual:
1. **Daily Heart Check-In:** Open app -> 3D friend greets you -> tap mood (*Anxious, Grateful, Tired, Tempted, Lonely, Hopeful*) or speak via mic.
2. **Scripture + Encouragement:** AI responds warmly with 1–2 verified Bible passages (full pericope context, never out-of-context fragments).
3. **Pray Together (1 Tap):** Companion generates a short, personal audio prayer tied to your exact situation while the 3D character speaks calmly.
4. **Prayer Journal & Answered Prayers:** Save any struggle as a prayer card; weeks later, mark it **"Answered"**—this builds deep emotional attachment and long-term retention.
5. **Study Lens (Image Upload):** Snap a photo of a printed Bible page, church notes, or devotional book to ask "Explain this passage simply."

## 3. Critical Legal Rule: Bible Translation Copyrights
**DO NOT** ingest NIV, ESV, NLT, NKJV, or CSB into your RAG database—their publishers prohibit unauthorized commercial/AI use and will get your app pulled.

**Use 100% Free, Commercial-Safe Public Domain Translations:**
| Translation | Style | License | Best Use |
|---|---|---|---|
| **Berean Standard Bible (BSB)** | Modern, clear, scholarly English | **CC0 Public Domain** (since 2023) | **Default English RAG + display** (`github.com/BSB-publishing/bsb-data`) |
| **World English Bible (WEB)** | Modern English (includes Catholic Deuterocanon edition) | **Public Domain** | Backup + Catholic canon support |
| **King James Version (KJV)** | Classic traditional English | **Public Domain** | Optional toggle for traditional readers |
| **AO Lab Free Use Bible API (`bible.helloao.org`)** | 1,000+ translations in 100+ languages (ES, PT, FR, HI, TL, SW, etc.) | **MIT / Open & Public Domain** (commercial use allowed, no API key) | Global multilingual Bible lookup |

## 4. Monetization Model (RevenueCat)
- **Free Tier:**
  - Daily Heart Check-In + Verse of the Day
  - 10 text chat turns/day + 3 voice/image turns/day
  - Up to 10 saved Prayer Journal cards
- **Pro Tier ($7.99/mo or $49.99/yr with 7-day free trial):**
  - Unlimited text, press-to-talk voice replies, and Bible page photo study
  - Personalized audio prayers & deep long-term companion memory
  - Unlimited Prayer Journal + Answered Prayer timeline
  - Extra translation toggles & companion voice/expression styles
