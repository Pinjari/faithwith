# Flutter App Architecture & Screen Map

## Core Screens (Keep V1 Focused: 4 Main Views)

1. **Onboarding Flow (First Launch Only):**
   - Step 1: Sign in (Google / Apple)
   - Step 2: Select Christian Tradition (`General Christian`, `Catholic`, `Protestant`, `Orthodox`) + Bible Translation (`BSB`, `WEB`, `KJV`)
   - Step 3: Introduce Noah as an AI companion for encouragement and Bible study. Explain the limits and ask for consent before the first remote Chat request.
2. **Tab 1 — Companion (Main Screen):**
   - Top 45%: Live 3D Schoolboy (`thermion_flutter`) with subtle breathing, eye blinks, mood expressions, and real-time audio lip-sync
   - Quick Row: Daily Heart Check-In mood chips (*Anxious, Grateful, Tired, Lonely, Hopeful*) + Verse of the Day pill
   - Bottom 55%: Clean Material 3 chat stream with expandable Scripture cards, 1-tap **"Pray This Together"** button, **"Save to Prayer Journal"** icon, press-to-talk mic, and camera button
3. **Tab 2 — Prayer Journal:**
   - Segmented tabs: **Active Prayers** | **Answered Prayers**
   - Cards show title, linked Bible verse, date, and 1-tap "Mark as Answered" + gratitude note
4. **Tab 3 — Profile & Settings:**
   - Change Tradition / Translation / Language
   - Manage Saved AI Memories (view & delete)
   - Upgrade to Pro (RevenueCat Paywall)
   - Privacy Policy & Delete Account (`DELETE /v1/account`)

## Feature-First Folder Structure

```text
lib/
├── main.dart
├── app.dart
├── core/
│   ├── config/env.dart
│   ├── network/api_client.dart           # Dio + Firebase JWT interceptor
│   └── theme/app_theme.dart              # Clean Material 3 warm/calm palette
├── l10n/
│   ├── app_en.arb                        # English
│   ├── app_es.arb                        # Spanish
│   ├── app_pt.arb                        # Portuguese (Brazil/Global)
│   ├── app_fr.arb                        # French
│   ├── app_tl.arb                        # Tagalog
│   └── app_hi.arb                        # Hindi
└── features/
    ├── onboarding/                       # Auth + Denomination + Disclaimer
    ├── avatar_3d/
    │   ├── avatar_cache_service.dart     # R2 .glb download + sha256 cache
    │   ├── avatar_viewport.dart          # thermion_flutter ViewerWidget
    │   └── lipsync_controller.dart       # Audio amplitude -> jawOpen + auto blink + Praying pose
    ├── chat/
    │   ├── companion_screen.dart         # 3D backdrop + check-in chips + chat
    │   ├── scripture_card.dart           # Verified BSB/WEB/KJV passage citation chip
    │   ├── prayer_banner.dart            # 1-tap "Pray Together" + "Save Prayer"
    │   ├── voice_recorder_bar.dart       # Press-to-talk audio recorder
    │   └── image_study_sheet.dart        # Bible page / notes camera upload
    ├── prayers/                          # Active & Answered Prayer Journal CRUD
    ├── memory/                           # View & delete saved memories
    └── paywall/                          # RevenueCat Free vs Pro screen
```
