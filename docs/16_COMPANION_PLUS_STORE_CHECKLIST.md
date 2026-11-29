# 16 — Companion Plus Store Setup, Rollout, & Verification Checklists

**Status:** Local Worker & Flutter implementation complete and locally tested with mocks/SQLite (`companion-plus` branch). Store console setup, price-point availability, RevenueCat dashboard keys, remote D1 migration (`0007`), and device billing runs are **pending console confirmation / user authorization**.

---

## 1. Identifiers & Secrets Required (Do Not Commit)

| Item | Status | Notes |
| --- | --- | --- |
| Final Android `applicationId` & iOS `bundleId` | `com.niyatway.biblecompanion` (**Firebase registration pending**) | Configured in Gradle & Xcode (`docs/05_API_SPEC.md` §6); register matching Firebase Android/iOS apps and store records before submission. |
| RevenueCat Entitlement ID | Configured in code: `companion_plus` | Create matching entitlement in RevenueCat dashboard. |
| RevenueCat Offerings & Monthly Package | Default current offering (`$rc_monthly`) | Map both Apple monthly product ID and Google Play monthly subscription + base plan to `companion_plus`. |
| RevenueCat Public SDK Keys (`REVENUECAT_IOS_API_KEY`, `REVENUECAT_ANDROID_API_KEY`) | **Pending console confirmation** | Pass via Flutter `--dart-define` / `.env.firebase-beta.json` at build time; never hardcode in repo. |
| Worker Secrets (`REVENUECAT_SECRET_API_KEY`, `REVENUECAT_WEBHOOK_SECRET`) | **Pending console confirmation** | Set via `wrangler secret put` (prod) or ignored `backend/.dev.vars` (local). |
| Public Play Account Deletion URL | Worker route ready: `GET /account-deletion` | Publish Worker and paste `https://<worker-host>/account-deletion` in Play Console Data Safety → Delete account URL. |
| Terms & Privacy URLs (`TERMS_URL`, `PRIVACY_URL`) | Configurable via `--dart-define` | Confirm hosted URLs match App Store Connect / Play Console privacy policy & EULA links. |

---

## 2. Phase 1 Store Setup Checklist (Launch Pricing)

Target customer-facing prices (**India & US only; auto-renewing monthly; no trials, annuals, promo codes, or other storefronts**):
- **India (`IN`):** ₹499/month — **pending console confirmation** (verify exact ₹499 price tier availability in App Store Connect India INR and Play Console IN INR; if unavailable, record the nearest Apple/Play price points for approval before publishing).
- **United States (`US`):** US$15.00/month — **pending console confirmation** (verify exact $14.99 vs $15.00 tier availability in App Store Connect US USD — Apple Standard Tiers commonly list $14.99 rather than $15.00; record exact available Apple & Play price points for approval).

### App Store Connect (Phase 1)
1. Create one Subscription Group (`Companion Plus`).
2. Create one auto-renewing **Monthly** (`1 month`) subscription product inside that group.
3. Set storefront availability strictly to **India (`IN`)** and **United States (`US`)** (remove/disable other territories).
4. Configure **Base Currency / Price**: US price target US$15.00 (confirm exact Apple price point) and India price target ₹499 (confirm exact Apple price point). Do **not** configure Introductory Offers, Free Trials, or Offer Codes.
5. Add App Review information, localized display name/description (`Companion Plus`), Subscription Terms & Privacy Policy links, and verify App Store Server Notifications / Shared Secret in RevenueCat.

### Google Play Console (Phase 1)
1. Create one Subscription product (`companion_plus_monthly`) and one auto-renewing **Monthly** base plan (`monthly`).
2. Configure **Country / Region availability** strictly to **India (`IN`)** and **United States (`US`)**; keep unavailable in all other countries.
3. Set base plan price: India ₹499 and US US$15.00 (**pending console confirmation** on tax-inclusive IN GST pricing display vs Play price-point rounding). Disable free trials / introductory pricing / promo codes.
4. Enable Play Billing Real-Time Developer Notifications (RTDN) and connect Play service account credentials to RevenueCat.
5. Configure Play Console Data Safety & Account Deletion URL (`https://<worker-host>/account-deletion`).
6. Configure Play Console **App content → App access** using a dedicated `faith-with-production` Email/Password reviewer account and the **"Login with credentials"** instructions in [`mobile/README.md`](../mobile/README.md#emailpassword-access-for-qa-and-google-play-review) (never commit credentials).

### RevenueCat & Worker (Phase 1)
1. Create Entitlement `companion_plus` and attach the Apple product ID and Google Play `<productId>:<basePlanId>` to it.
2. Create `default` Offering with `$rc_monthly` package pointing to that product/base plan.
3. Configure RevenueCat Webhook pointing to `POST https://<worker-host>/webhooks/revenuecat` with `Authorization: Bearer <REVENUECAT_WEBHOOK_SECRET>`.
4. Set Worker runtime vars/secrets (`PAYWALL_SELLING_ENABLED="false"` initially, `PRICE_PHASE="launch"`, `LAUNCH_PRICE_INR="499"`, `LAUNCH_PRICE_USD="15.00"`, `ALLOW_SANDBOX_PURCHASES="false"`, and optional per-storefront Plus caps `PLUS_*_IN` / `PLUS_*_US`, defaulting to `25`/`500`/`5`/`100`/`100`).
5. Run remote D1 migrations `0007_companion_plus.sql` and `0008_plus_storefront_limits.sql` (explicit user authorization required!) so existing users are backfilled (`paywall_offer_seen_at` set) and `billing_storefront` exists before deploying Worker.

---

## 3. Phase 2 Checklist (Permanent Base-Price Reduction, No App Release Required)

Target reduced recurring base prices:
- **India (`IN`):** ₹299/month (**pending console confirmation**).
- **United States (`US`):** US$9.99/month (**pending console confirmation**).

### App Store Connect (Phase 2)
1. Schedule a **Price Decrease** on the **existing** monthly subscription product for **both `IN` and `US` storefronts** (**do not** create a new product).
2. Confirm in App Store Connect that:
   - New buyers immediately see ₹299 (IN) / US$9.99 (US).
   - Existing active subscribers automatically receive the lower price at their next renewal (Apple applies price decreases automatically to existing subscribers without requiring opt-in, cancel, resubscribe, or restore).
3. Record exact effective timestamps per storefront.

### Google Play Console (Phase 2)
1. Update the **same** monthly base plan's prices in **India (₹299)** and **United States (US$9.99)** (**do not** create a second base plan or product).
2. Open **Legacy price cohorts** on that base plan and **end the Phase 1 legacy price cohorts** for `IN` and `US` so existing subscribers move down to ₹299 / US$9.99 on their next eligible renewal rather than staying grandfathered at ₹499 / US$15.00.
3. Verify Play's effective notice window and whether any subscriber whose renewal was already authorized/charged immediately prior to the cohort change stays on the old price for that single cycle before renewing at the lower price (no subscriber should cancel, resubscribe, or restore).

### Worker Flip (Phase 2)
1. After both stores reflect the reduced price in production/sandbox:
   - Update Worker env `PRICE_PHASE="reduced"` (keeping `LAUNCH_PRICE_INR` and `LAUNCH_PRICE_USD` at the Phase 1 baseline so the client only displays `"New lower monthly price"` when `PRICE_PHASE == "reduced"` **and** RevenueCat returns a price strictly lower than the launch price).
2. **Rollback switch:** If telemetry shows a billing/margin/conversion issue, set `PAYWALL_SELLING_ENABLED="false"` immediately (zero app release needed). This hides new Home/Profile/limit offers while keeping existing active subscriptions, status checks, and `Restore purchases` working uninterrupted.

---

## 4. TestFlight & Google Play Internal Testing Scripts (Both Storefronts)

> **Execution status:** All Worker unit/integration tests (`40/40`) and Flutter widget/unit tests passed **locally using mocked RevenueCat/Store clients and local SQLite**. Physical-device sandbox/TestFlight/Play Internal verification is **pending store console & tester setup**.

| # | Scenario | Storefronts | Status | Steps & Expected Result |
| --- | --- | --- | --- | --- |
| T1 | Phase 1 price display vs native checkout | IN, US | Mocked locally; **Device Pending** | Open Paywall from Profile → Upgrade on IN sandbox account & US sandbox account. Verify displayed price/period matches RevenueCat (`₹499 / month`, `$15.00 / month`), `"New lower monthly price"` badge is **absent**, and native Apple/Play checkout sheet shows matching price. |
| T2 | Missing offering / price | IN, US | Mocked locally; **Device Pending** | Temporarily remove/fail offering fetch; verify `Subscribe` is disabled while `Continue free` and `Restore purchases` stay enabled. |
| T3 | Onboarding Skip & First-Chat Home placement | IN, US | Mocked locally; **Device Pending** | Fresh account → tap `Skip intro` → verify Home has NO paywall → send 1 non-crisis Chat → return to Home → paywall opens **once**, preserves any unsent draft, and does NOT reopen on subsequent Chat→Home returns. Repeat for `Open Companion`. |
| T4 | Existing install / offline / safety suppression | IN, US | Mocked locally; **Device Pending** | Upgrade an existing beta install: no paywall on Home return. Trigger crisis reply on new account: 0 quota used, no paywall for 24h across devices, Help & Delete remain reachable. |
| T5 | Pending payment & duplicate-tap guard (Play) | IN, US | Mocked locally; **Device Pending** | Use Play License Tester slow-test card (Pending purchase). Verify Paywall shows pending confirmation banner, blocks second Subscribe tap, and Plus stays inactive until payment settles; on settlement/resume, `POST /v1/billing/refresh` grants Plus. |
| T6 | Paid purchase → real Plus limits enforced | IN, US | Mocked locally; **Device Pending** | Complete Phase 1 purchase → verify Profile shows `Companion Plus` + store Manage link + `25/day, 500/mo` text & `5/day, 100/mo` media & `100` active prayers. Exhaust Plus daily limit (or test override) → verify 429 shows reset time ONLY and **never** shows paywall. |
| T7 | Restore on second device & Account Switch / Transfer | IN, US | Mocked locally; **Device Pending** | Sign into Account A, purchase Plus, then sign out → sign into Account B on same store account → trigger Restore. Verify `Purchases.logIn` switches UIDs, `TRANSFER` webhook reconciles **both** accounts (Account A revoked to Free, Account B granted Plus). |
| T8 | Cancel, Grace, Billing Hold, Refund, Expiry | IN, US | Mocked locally; **Device Pending** | Cancel in Play/App Store sandbox → verify `canceled` stays Plus until period end (`willRenew: false`). Trigger billing issue + grace → active during grace, revoked on hold/expiry/refund. |
| T9 | Sandbox isolation & RevenueCat outage | IN, US | Mocked locally; **Device Pending** | Send `SANDBOX` webhook to prod-configured Worker (`ALLOW_SANDBOX_PURCHASES=false`) → ignored (`is_pro` stays `0`). Simulate RC 5xx → active Plus user keeps verified access. |
| T10 | Phase 2 price reduction & renewal continuity | IN, US | Mocked locally; **Device Pending** | Switch stores to ₹299 / US$9.99 (end Play legacy cohorts; Apple scheduled decrease) and set `PRICE_PHASE=reduced`. Verify new buyers see ₹299 / $9.99 + `"New lower monthly price"` badge; verify Phase 1 active subscriber renews at ₹299 / $9.99 and remains Plus throughout without canceling, resubscribing, or restoring. |
| T11 | In-app Account Deletion & Late Webhook Guard | IN, US | Mocked locally; **Device Pending** | Profile → `Delete account` → verify store-cancellation warning & Manage link → confirm deletion → verify D1 wiped, Firebase user deleted, and late webhook does **not** recreate deleted user row. |

---

## 5. ₹299 India Unit Economics & Break-Even Analysis

> **Summary:** **₹299/month CAN cover average/typical India free + paid Gemini usage only under realistic active usage AND low free-to-paid ratios if routine turns use cheaper models or reviewed starters; heavy Plus usage at full cap (500 text + 100 media/mo) on `gemini-4-hydrogen` / `gemini-3.8-flash` EXCEEDS ₹299 net proceeds and loses money.** Live India paid conversion and actual token distribution remain **pending rollout telemetry** (`telemetry_events`).

### Illustrative Economics at Launch Rates (for operator planning)
Assumptions matching `docs/14_POST_ONBOARDING_PAYWALL_PLAN.md` and current Gemini rates (`gemini-4-hydrogen` ~$0.0094/std turn @ 4k uncached in + 450 out; `gemini-3.5-flash-lite` ~$0.00058/turn; ₹93.50/USD; 18% India GST included in ₹299; 15% Small Business store fee after GST):
1. **Net proceeds per ₹299 subscriber:**
   - Gross ₹299 ÷ 1.18 (18% GST) = ₹253.39 ex-GST.
   - Less 15% store commission = ₹215.38 → **~$2.30 USD net/month** before ~3.5% refund allowance (**~$2.22 USD** after refunds; or **~$1.83 USD** at 30% store fee).
2. **Paid subscriber AI cost range (30 days):**
   - **Full cap stress case** (500 text + 100 media = 600 turns/mo):
     - If routed primarily to `gemini-4-hydrogen` (~$0.0094/turn): ~$5.64+/month → **exceeds $2.22 net proceeds** (negative margin).
     - If routed to `gemini-3.5-flash-lite` / `gemini-3.8-flash` (~$0.002–$0.0038/turn): ~$1.20–$2.28/month → near break-even before free-user subsidy.
   - **Moderate active Plus case** (e.g., 150 text + 15 media = 165 turns/mo):
     - Mixed model routing (~$0.004/turn): ~$0.66/month → leaves **~$1.56 USD/subscriber** to help absorb Free active users (~$0.08–$0.25/active Free user/month depending on prompt size & reviewed-starter hit rate).
3. **Break-even condition:** At **₹299**, achieving >=50% contribution margin after combined Free + Paid AI costs requires **either** keeping paid AI cost ≤ ~$0.75–$1.00/subscriber (via prompt caching, reviewed starters, and Flash/Flash-Lite routing on routine turns) **or** high India Free→Paid conversion (>=4–6%). That is why Phase 1 launches at **₹499** (~$3.71 net after GST + 15% fee) under `PAYWALL_SELLING_ENABLED=false` dark-launch gating while `telemetry_events` measures real token cost, daily vs monthly limit hits, and conversion by storefront (`IN` vs `US`) and price phase (`launch` vs `reduced`).
