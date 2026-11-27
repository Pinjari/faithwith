# 02 — 4-Week Flutter + Cloudflare Master Build Plan

> **HISTORICAL — superseded.** This was the original four-week plan from the starter kit, not a record of what happened.
> Where it disagrees with the code, the code wins: [`05_API_SPEC.md`](05_API_SPEC.md) lists what is actually served.
> Concretely, the Week 1 route list includes `/v1/memory`, `/v1/account` and `/v1/webhooks/revenuecat`, none of which
> exist; the Week 2–4 items (TTS audio, `thermion_flutter` 3D avatar with lip-sync, R2 media storage, RevenueCat paywall)
> are all unbuilt. Delivered instead: the Phase 1–2 Worker routes, the daily devotional, and a Flutter free beta that uses
> Firebase sign-in against the live Worker. See `../README.md`.

## V1 Launch Scope
- **Onboarding (3 screens):** Choose language -> Pick Christian tradition (General Christian, Catholic, Protestant/Evangelical, Orthodox) + preferred translation (BSB/WEB/KJV) -> Accept clear disclaimer (AI study/encouragement buddy, not God/Jesus/pastor/doctor).
- **Home / Companion Screen:** Talking 3D schoolboy (`thermion_flutter`) + Daily Heart Check-In chips + Chat overlay with tappable Scripture cards.
- **Voice & Vision:** Press-to-talk voice notes (emotion-aware Gemini reply + TTS audio lip-sync) + Bible/notes photo upload (< 1 MB).
- **Prayer Journal Tab:** Save prayers from chat, filter Active vs. Answered.
- **Memory & Account Settings:** View/delete saved AI memories, change tradition/translation, one-tap Account Delete (Play Store / App Store mandatory).
- **Monetization:** RevenueCat Free vs. Pro paywall synced to Cloudflare D1.

---

## Step-by-Step Build Schedule

### Week 1 — Cloudflare Backend, Auth & Pericope Bible RAG
- **Days 1–2:** Install Wrangler, scaffold Hono TypeScript Worker (`backend/`), provision D1 (`christian-companion-db`), Vectorize (`bible-rag`, 384 dims, cosine), R2 (`christian-companion-media`), and Cloudflare AI Gateway. Apply `0001_initial_schema.sql`. Wire Firebase Auth JWT verification.
- **Days 3–5:** Download CC0 **Berean Standard Bible (BSB)** JSON/headings dataset (`BSB-publishing/bsb-data` or `bible.helloao.org`). Group verses into **~6,000 pericope/passage chunks** (3–6 verses each with book/chapter/heading metadata), embed at 384 dims, and upsert to Vectorize. Implement `USE_RAG` toggle + smart router (skip RAG for casual greetings).
- **Days 6–7:** Build `/v1/chat`, `/v1/voice`, `/v1/vision`, `/v1/prayers`, `/v1/devotional/daily`, `/v1/memory`, `/v1/account`, and `/v1/webhooks/revenuecat`. Enforce D1 daily limits before calling Gemini. Test via `curl`.

### Week 2 — Flutter App Core (UI, Auth, Chat, Voice, Vision, Prayers)
- **Days 8–10:** Run `flutter create` + `flutter config --enable-native-assets`. Install packages from `mobile/pubspec.yaml.template`. Wire Firebase Google/Apple Sign-In, Dio JWT interceptor, Riverpod state, and 3-screen onboarding (tradition + translation + disclaimer).
- **Days 11–14:** Set up Flutter `intl` localization (`en`, `es`, `pt`, `fr`, `tl`, `hi`). Build Chat screen with expandable Scripture citation cards, Press-to-Talk mic bar (`record` + `just_audio`), Bible photo upload (`image_picker` + `flutter_image_compress`), and Prayer Journal tab (Active / Answered).

### Week 3 — Talking 3D Schoolboy & Lip-Sync (`thermion_flutter`)
- **Days 15–17:** Finalize Blender schoolboy rig: `Idle`, `Listening`, `Talking`, `Praying` (gentle head bow) animations + shape keys (`jawOpen`, `mouthSmile`, `mouthFunnel`, `browInnerUp`, `eyeBlinkLeft`, `eyeBlinkRight`). Export Draco-compressed `.glb` (3–8 MB) and upload to Cloudflare R2 ($0 egress).
- **Days 18–21:** Implement local `.glb` caching (`avatar_cache_service.dart`), render in `thermion_flutter` `ViewerWidget`, map audio playback RMS amplitude to smoothed `jawOpen` weights at 30–60 FPS, add automatic blinking every 3–5s, and test frame rate on mid-range Android + iOS devices.

### Week 4 — Paywall, Theological QA & Store Launch
- **Days 22–24:** Configure Monthly/Yearly Pro products in Play Console & App Store Connect, wire RevenueCat SDK + Worker webhook. Add optional Home Screen Daily Verse widget (`home_widget`) if ahead of schedule.
- **Days 25–28:** Run theological & safety test suite (anti-impersonation, denominational neutrality/respect, zero fake verses, self-harm crisis protocol, account deletion). Ship Closed Beta (Play Console) + TestFlight, fix crashes, and launch!
