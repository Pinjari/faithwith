import { Hono, type Context } from 'hono';
import { bodyLimit } from 'hono/body-limit';
import { cors } from 'hono/cors';
import { HTTPException } from 'hono/http-exception';
import { z } from 'zod';
import { privacyHtml, termsHtml } from './legal';
import { firebaseAuth } from './middleware/firebaseAuth';
import { registerBibleRoutes } from './bibleRoutes';
import {
  crisisFollowUp, crisisReply, deepModel, failureLog, failureReason, fastModel,
  generateReply, medicalEmergencyReply, readStudyImage, safetyReply, screenOverQuotaSafety, transcribeVoice,
} from './services/gemini';
import { localScripturePassages, retrievePassages } from './services/rag';
import { loadRoutingPolicy } from './services/llm/policy';
import type { LlmImage } from './services/llm/types';
import { dailyDevotional } from './services/devotional';
import { passageCandidates, resolvePassage } from './services/bsb';
import { reviewedLiveCallStarter, reviewedStarterById, reviewedStarterIdForText, reviewedStarterVariants, reviewedSuggestion, starterSuggestions } from './services/chatSuggestions';
import { completeReviewedSend, reviewedFeedback, reviewedRequestHash, writeReviewedVariant } from './services/reviewedChat';
import { createLiveCallSession, liveCallVoice } from './services/liveCall';
import { liveRelay } from './services/liveRelay/index';
import {
  buildUsageSnapshot, isSafetySuppressed, isVerifiedPlus, normalizeIanaTimeZone,
  normalizePlusStorefront, parseDbTimestampMs, plusLimitsForStorefront, readServerConfig,
  readUsageCounters, refundTurnAtomic, reserveTurnAtomic, resolveQuotaWindow,
  type StorefrontCode, type UserQuotaRow,
} from './services/quota';
import {
  BillingConfigError, BillingProviderOutageError, processRevenueCatWebhook,
  reconcilePendingSubscriptions, reconcileUidWithRevenueCat, syncCreditPacksForUser,
  verifyWebhookAuthorization,
} from './services/billing';
import {
  buildCreditUsageSnapshot, creditPackList, readCredits, refundCreditsAtomic,
  spendCreditsAtomic, type CreditUsageSnapshot,
} from './services/credits';
import {
  estimateCostMicros, normalizePlatform, normalizeStorefront, pricePhaseFromEnv,
  recordTelemetry, type ModelUsageSample,
} from './services/telemetry';

// Wrangler generates literal types for vars; dashboard edits are valid at runtime.
export type Env = {
  [K in Exclude<keyof CompanionBindings, 'BIBLE_ENABLED' | 'BIBLE_DAILY_DOWNLOADS' | 'BIBLE_READ_LIMITER' | 'BIBLE_SEARCH_LIMITER'>]: CompanionBindings[K] extends string ? string : CompanionBindings[K]
} & {
  FIREBASE_PROJECT_ID?: string; GEMINI_API_KEY: string; CF_AIG_TOKEN?: string; ANTHROPIC_API_KEY?: string;
  OPENAI_API_KEY?: string;
  MODEL_FAST?: string; MODEL_DEEP?: string;
  LIVE_CALL_MODEL?: string; LIVE_CALL_TEST_UID?: string; LIVE_CALL_PILOT_UIDS?: string;
  LIVE_CALL_ADDITIONAL_PILOT_UID?: string;
  LIVE_CALL_ACCESS?: string; LIVE_CALL_FREE_DAILY_STARTS?: string;
  LIVE_CALL_MANUAL_ACTIVITY?: string;
  FREE_DAILY_TEXT_LIMIT?: string; FREE_MONTHLY_TEXT_LIMIT?: string;
  FREE_DAILY_MEDIA_LIMIT?: string; FREE_MONTHLY_MEDIA_LIMIT?: string;
  FREE_ACTIVE_PRAYER_LIMIT?: string;
  PLUS_DAILY_TEXT_LIMIT?: string; PLUS_MONTHLY_TEXT_LIMIT?: string;
  PLUS_DAILY_MEDIA_LIMIT?: string; PLUS_MONTHLY_MEDIA_LIMIT?: string;
  PLUS_ACTIVE_PRAYER_LIMIT?: string;
  PLUS_DAILY_TEXT_LIMIT_IN?: string; PLUS_MONTHLY_TEXT_LIMIT_IN?: string;
  PLUS_DAILY_MEDIA_LIMIT_IN?: string; PLUS_MONTHLY_MEDIA_LIMIT_IN?: string;
  PLUS_ACTIVE_PRAYER_LIMIT_IN?: string;
  PLUS_DAILY_TEXT_LIMIT_US?: string; PLUS_MONTHLY_TEXT_LIMIT_US?: string;
  PLUS_DAILY_MEDIA_LIMIT_US?: string; PLUS_MONTHLY_MEDIA_LIMIT_US?: string;
  PLUS_ACTIVE_PRAYER_LIMIT_US?: string;
  SAFETY_SCREEN_DAILY_LIMIT?: string;
  PAYWALL_SELLING_ENABLED?: string; PRICE_PHASE?: string;
  LAUNCH_PRICE_INR?: string; LAUNCH_PRICE_USD?: string;
  ALLOW_SANDBOX_PURCHASES?: string;
  REVENUECAT_SECRET_API_KEY?: string; REVENUECAT_WEBHOOK_SECRET?: string;
  CREDITS_ENABLED?: string;
  BIBLE_ENABLED?: string; BIBLE_DAILY_DOWNLOADS?: string;
  BIBLE_READ_LIMITER?: RateLimit; BIBLE_SEARCH_LIMITER?: RateLimit;
  FREE_DAILY_CREDITS?: string; PLUS_WEEKLY_CREDITS?: string; PLUS_DAILY_CREDIT_CAP?: string;
  CREDIT_COST_TEXT?: string; CREDIT_COST_MEDIA?: string;
  PACK_SMALL_FREE?: string; PACK_SMALL_PLUS?: string;
  PACK_LARGE_FREE?: string; PACK_LARGE_PLUS?: string;
  PACK_SMALL_PRODUCT_ID?: string; PACK_LARGE_PRODUCT_ID?: string;
};
export type AppEnv = { Bindings: Env; Variables: {
  uid: string; requestSignal: AbortSignal; signedInWithPassword: boolean;
} };
type Ctx = Context<AppEnv>;
const app = new Hono<AppEnv>();

class ApiError extends HTTPException {
  readonly payload: Record<string, unknown>;
  readonly extraHeaders?: Record<string, string>;

  constructor(status: HTTPException['status'], message: string, payload: Record<string, unknown> = {}, extraHeaders?: Record<string, string>) {
    super(status, { message });
    this.payload = message ? { error: message, ...payload } : payload;
    this.extraHeaders = extraHeaders;
  }
}

const text = (max: number) => z.string().trim().min(1).max(max);
const language = z.string().max(35).regex(/^[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})*$/i);
const profile = z.object({
  displayName: text(100).nullable().optional(), preferredLanguage: language,
  denomination: z.enum(['general', 'catholic', 'protestant', 'orthodox']),
  preferredTranslation: z.enum(['BSB', 'WEB', 'KJV']),
  timezone: text(64).nullable().optional(),
}).strict();
const chat = z.object({
  message: text(4000), conversationId: z.string().regex(/^[\w-]{1,100}$/).optional(),
  mood: text(48).optional(), language: language.optional(), includePrayer: z.boolean().optional(),
  includeAudio: z.boolean().optional(),
  suggestion: z.object({ id: z.string().max(80).regex(/^[sf]\.[a-z0-9-]+\.[a-z0-9-]+\.v\d+$/),
    catalogVersion: text(32) }).strict().optional(),
}).strict();
const replyReport = z.object({
  source: z.enum(['chat', 'live_call']),
  reason: z.enum(['inaccurate_scripture', 'harmful', 'theology', 'unhelpful', 'other']),
  reply: text(8000),
  citations: z.array(z.object({ reference: text(100), translation: text(24) }).strict()).max(16),
  note: text(500).optional(),
  conversationId: chat.shape.conversationId,
}).strict().refine(p => p.source === 'chat' || !p.conversationId);
const status = z.enum(['active', 'answered']);
const prayer = z.object({ title: text(160), body: text(4000), scriptureRef: text(160).nullable().optional() }).strict();
// Per-save idempotency key: generated once by the client for a save and reused across retries of that
// same save. Scoped to the authenticated user by the unique index in migration 0002.
const saveKey = z.string().regex(/^[\w-]{8,100}$/);
const prayerSave = prayer.extend({ saveKey: saveKey.optional() });
const patchPrayer = prayer.partial().extend({ status: status.optional(), answeredNote: text(2000).nullable().optional() })
  .refine(p => Object.keys(p).length > 0);
const fields = 'id, title, body, scripture_ref AS scriptureRef, status, answered_note AS answeredNote, answered_at AS answeredAt, created_at AS createdAt, updated_at AS updatedAt';
type StoredPrayer = { title: string; body: string; scriptureRef: string | null };
const USER_QUOTA_COLS = `id, preferred_language AS language, denomination, preferred_translation AS translation,
  chat_epoch, timezone, timezone_changed_at, active_quota_tz, active_day_date, active_day_reset_at,
  active_month_key, active_month_reset_at, billing_plan, billing_status, billing_store,
  billing_storefront, billing_period_start, billing_period_end, will_renew, is_pro, pro_expires_at,
  safety_suppressed_until, paywall_offer_seen_at`;

type FullUserRow = UserQuotaRow & {
  language: string;
  denomination: string;
  translation: string;
  chat_epoch: number;
};

async function loadOrCreateUser(db: D1Database, uid: string): Promise<FullUserRow> {
  const [, rows] = await db.batch([
    ensureUser(db, uid),
    db.prepare(`SELECT ${USER_QUOTA_COLS} FROM users WHERE id=?`).bind(uid),
  ]);
  return rows.results[0] as FullUserRow;
}

function requestHints(c: Ctx, userStore?: string | null) {
  const storefront = normalizeStorefront(c.req.header('x-companion-storefront') ?? c.req.header('cf-ipcountry'));
  const platform = normalizePlatform(c.req.header('x-companion-platform') ?? userStore);
  return { storefront, platform };
}

function effectiveStorefront(user: Pick<UserQuotaRow, 'billing_storefront'>, c: Ctx): StorefrontCode | null {
  return (
    normalizePlusStorefront(user.billing_storefront) ??
    normalizePlusStorefront(
      c.req.header('x-companion-storefront') ?? c.req.header('cf-ipcountry') ?? c.req.query('storefront'),
    )
  );
}

async function body<T extends z.ZodTypeAny>(c: Ctx, schema: T): Promise<z.output<T>> {
  if (c.req.header('content-type')?.split(';')[0].trim().toLowerCase() !== 'application/json')
    throw new HTTPException(415, { message: 'Use application/json' });
  const result = schema.safeParse(await c.req.json().catch(() => null));
  if (!result.success) throw new HTTPException(400, { message: 'Invalid request body' });
  return result.data;
}

function ensureUser(db: D1Database, uid: string) {
  return db.prepare('INSERT INTO users(id) VALUES (?) ON CONFLICT(id) DO NOTHING').bind(uid);
}
app.use('*', cors());
app.use('/v1/*', async (c, next) => {
  c.header('Cache-Control', 'no-store');
  // Hono can replace the request while buffering a size-limited body.
  c.set('requestSignal', c.req.raw.signal);
  await next();
});
app.use('/v1/*', firebaseAuth);
app.use('/v1/bible/*', async (c, next) => {
  if (c.env.BIBLE_ENABLED !== 'true') throw new HTTPException(404, { message: 'Not found' });
  await next();
});
const maxVoiceBytes = 5_000_000;
const maxVisionBytes = 2_000_000;
const rejectLarge = (c: Ctx) => c.json({ error: 'Body too large' }, 413);
const jsonLimit = bodyLimit({ maxSize: 32 * 1024, onError: rejectLarge });
const bibleSyncLimit = bodyLimit({ maxSize: 3 * 1024 * 1024, onError: rejectLarge });
const voiceLimit = bodyLimit({ maxSize: maxVoiceBytes + 8192, onError: rejectLarge });
const visionLimit = bodyLimit({ maxSize: maxVisionBytes + 8192, onError: rejectLarge });
app.use('/v1/*', (c, next) => {
  if (c.req.path === '/v1/bible/annotations/sync') return bibleSyncLimit(c, next);
  const limit = c.req.path === '/v1/voice' ? voiceLimit : c.req.path === '/v1/vision' ? visionLimit : jsonLimit;
  return limit(c, next);
});
function logRequestFailure(error: unknown) {
  const failure = failureLog(error);
  const limit = error instanceof Error
    ? /Your account has exceeded D1's free tier daily row (read|write) limit\b/i.exec(error.message)?.[1]?.toLowerCase()
    : undefined;
  if (!limit) {
    console.error(JSON.stringify({ event: 'request_failed', ...failure }));
    return undefined;
  }
  console.error(JSON.stringify({ event: 'request_failed', ...failure, reason: `d1_daily_${limit}_limit` }));
  const now = new Date();
  return Math.ceil((new Date(now).setUTCHours(24, 0, 0, 0) - now.getTime()) / 1000);
}

app.onError((err, c) => {
  if (err instanceof ApiError) {
    if (err.extraHeaders) {
      for (const [k, v] of Object.entries(err.extraHeaders)) c.header(k, v);
    }
    return c.json(err.payload, err.status);
  }
  if (err instanceof HTTPException) return c.json({ error: err.message }, err.status);
  // Content-free: the record names the failure class, model stage and model only — never user text,
  // media, transcripts or provider URLs.
  const retryAfterSeconds = logRequestFailure(err);
  if (retryAfterSeconds !== undefined) c.header('Retry-After', String(retryAfterSeconds));
  return c.json({ error: 'Service unavailable' }, 503);
});
registerBibleRoutes(app, body, ensureUser, (status, code, headers) => {
  throw new ApiError(status, '', { code }, headers);
});
app.get('/health', c => {
  c.header('Cache-Control', 'no-store');
  return c.json({ ok: true, ragEnabled: c.env.USE_RAG === 'true',
    models: { fast: fastModel(c.env), deep: deepModel(c.env) }, timestamp: new Date().toISOString() });
});

app.get('/account-deletion', c => {
  c.header('Cache-Control', 'no-store');
  return c.html(`<!doctype html>
<html lang="en">
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Faith With — Account Deletion</title></head>
<body style="font-family:system-ui,-apple-system,sans-serif;max-width:640px;margin:40px auto;padding:0 20px;line-height:1.5">
<h1>Delete Your Faith With Account</h1>
<p>You can delete your account directly inside the Faith With app:</p>
<ol>
  <li>Open the app and sign in to your account.</li>
  <li>Open the top-right <strong>Menu → Profile</strong>.</li>
  <li>Select <strong>Delete account</strong> and confirm deletion.</li>
</ol>
<h2>What is deleted immediately</h2>
<p>Deleting your account permanently removes your profile, Chat conversations and messages, Prayer Journal entries, Noah's notes, voice continuity excerpts, and Firebase login credentials.</p>
<h2>Subscriptions &amp; retention</h2>
<p><strong>Important:</strong> Deleting your app account does not automatically cancel an active Apple App Store or Google Play subscription. Cancel your subscription in your Apple Account or Google Play Store subscriptions settings to avoid future renewals. Content-free billing audit records and anonymized aggregate telemetry may be retained up to 90 days as required for financial reconciliation.</p>
</body></html>`);
});

app.get('/privacy', c => c.html(privacyHtml));
app.get('/terms', c => c.html(termsHtml));

app.post('/webhooks/revenuecat', async c => {
  c.header('Cache-Control', 'no-store');
  const authResult = verifyWebhookAuthorization(c.req.header('Authorization'), c.env.REVENUECAT_WEBHOOK_SECRET);
  if (authResult === 'unconfigured') return c.json({ error: 'Webhook verification unavailable' }, 503);
  if (authResult === 'unauthorized') return c.json({ error: 'Unauthorized' }, 401);
  if (c.req.header('content-type')?.split(';')[0].trim().toLowerCase() !== 'application/json') {
    return c.json({ error: 'Use application/json' }, 415);
  }
  const rawBody = await c.req.json().catch(() => null);
  if (!rawBody) return c.json({ error: 'Invalid webhook payload' }, 400);
  try {
    const res = await processRevenueCatWebhook(c.env, rawBody);
    return c.json(res.body, res.status as 200 | 400);
  } catch (err) {
    if (err instanceof BillingConfigError || err instanceof BillingProviderOutageError) {
      return c.json({ error: 'Service unavailable' }, 503);
    }
    throw err;
  }
});
app.get('/v1/avatar/config', c => c.json({ error: 'Avatar storage unavailable' }, 503));

app.get('/v1/devotional/daily', c => {
  const requested = c.req.queries('lang') ?? ['en'];
  const parsed = language.safeParse(requested[0]);
  if (requested.length !== 1 || !parsed.success)
    return c.json({ error: 'Invalid devotional language' }, 400);
  return c.json(dailyDevotional(new Date(), parsed.data));
});

app.get('/v1/profile', async c => {
  const saved = await c.env.DB.prepare(
    `SELECT display_name AS displayName, preferred_language AS preferredLanguage, denomination,
      preferred_translation AS preferredTranslation, timezone FROM users WHERE id=?`
  ).bind(c.get('uid')).first<{
    displayName: string | null; preferredLanguage: string; denomination: string;
    preferredTranslation: string; timezone: string | null;
  }>();
  if (!saved) {
    return c.json({ displayName: null, preferredLanguage: 'en', denomination: 'general', preferredTranslation: 'BSB' });
  }
  const { timezone, ...base } = saved;
  return c.json(timezone ? { ...base, timezone } : base);
});

app.put('/v1/profile', async c => {
  const p = await body(c, profile);
  const uid = c.get('uid');
  let nextTz: string | undefined;
  let tzChanged = false;
  if (p.timezone !== undefined && p.timezone !== null) {
    const normalized = normalizeIanaTimeZone(p.timezone);
    if (!normalized) return c.json({ error: 'Invalid timezone' }, 400);
    const existing = await c.env.DB.prepare('SELECT timezone, timezone_changed_at FROM users WHERE id=?')
      .bind(uid).first<{ timezone: string | null; timezone_changed_at: string | null }>();
    if (existing?.timezone !== normalized) {
      const changedMs = parseDbTimestampMs(existing?.timezone_changed_at);
      if (existing?.timezone && changedMs !== null) {
        const remainingMs = changedMs + 86_400_000 - Date.now();
        if (remainingMs > 0) {
          c.header('Retry-After', String(Math.ceil(remainingMs / 1000)));
          return c.json({ error: 'Timezone can only be changed once every 24 hours' }, 429);
        }
      }
      tzChanged = true;
    }
    nextTz = normalized;
  }

  await c.env.DB.prepare(`INSERT INTO users(id, display_name, preferred_language, denomination, preferred_translation, timezone, timezone_changed_at)
    VALUES (?1, ?2, ?3, ?4, ?5, ?6, CASE WHEN ?7 THEN datetime('now') ELSE NULL END)
    ON CONFLICT(id) DO UPDATE SET display_name=excluded.display_name,
    preferred_language=excluded.preferred_language, denomination=excluded.denomination,
    preferred_translation=excluded.preferred_translation,
    timezone=COALESCE(?6, users.timezone),
    timezone_changed_at=CASE WHEN ?7 THEN datetime('now') ELSE users.timezone_changed_at END,
    updated_at=datetime('now')`)
    .bind(uid, p.displayName ?? null, p.preferredLanguage, p.denomination, p.preferredTranslation,
      nextTz ?? null, tzChanged ? 1 : 0).run();
  const base = {
    displayName: p.displayName ?? null,
    preferredLanguage: p.preferredLanguage,
    denomination: p.denomination,
    preferredTranslation: p.preferredTranslation,
  };
  return c.json(nextTz ? { ...base, timezone: nextTz } : base);
});

async function buildCurrentUsage(
  db: D1Database,
  user: UserQuotaRow,
  window: ReturnType<typeof resolveQuotaWindow>,
  config: ReturnType<typeof readServerConfig>,
  now: Date,
): Promise<ReturnType<typeof buildUsageSnapshot> | CreditUsageSnapshot> {
  if (config.creditsEnabled) {
    const credits = await readCredits(db, user, config, now, window);
    return buildCreditUsageSnapshot(window, credits, config);
  }
  const counts = await readUsageCounters(db, user.id, window);
  return buildUsageSnapshot(window, counts);
}

async function buildBillingStatusPayload(c: Ctx, uid: string, extra: Record<string, unknown> = {}) {
  const config = readServerConfig(c.env);
  const now = new Date();
  const user = await loadOrCreateUser(c.env.DB, uid);
  const storefront = effectiveStorefront(user, c);
  const window = resolveQuotaWindow(user, config, now, storefront);
  const plusLimits = plusLimitsForStorefront(config, storefront);
  const [usageSnapshot, activePrayerRow] = await Promise.all([
    buildCurrentUsage(c.env.DB, user, window, config, now),
    c.env.DB.prepare("SELECT COUNT(*) AS n FROM prayer_journal WHERE user_id=? AND status='active'")
      .bind(uid).first<{ n: number }>(),
  ]);
  const activePrayersCount = activePrayerRow?.n ?? 0;
  const plus = window.plan === 'plus';
  const safetySuppressed = isSafetySuppressed(user, now);
  const paywallSeen = Boolean(user.paywall_offer_seen_at);
  const offerEligible = config.sellingEnabled && !plus && !safetySuppressed;
  const firstChatOfferEligible = offerEligible && !paywallSeen;

  return {
    sellingEnabled: config.sellingEnabled,
    creditsEnabled: config.creditsEnabled,
    pricePhase: config.pricePhase,
    launchPrices: config.launchPrices,
    storefront,
    plan: window.plan,
    isPro: plus,
    status: user.billing_status,
    store: user.billing_store,
    proExpiresAt: user.pro_expires_at,
    periodStart: plus ? (user.billing_period_start ?? window.monthStart) : null,
    periodEnd: plus ? (user.billing_period_end ?? user.pro_expires_at) : null,
    willRenew: user.will_renew === 1,
    timezone: user.timezone,
    activeTimezone: window.dayTz,
    safetySuppressed,
    safetySuppressedUntil: user.safety_suppressed_until,
    paywallSeen,
    offerEligible,
    firstChatOfferEligible,
    limits: {
      free: config.free,
      plus: plusLimits,
      plusByStorefront: config.plusByStorefront,
    },
    creditPacks: creditPackList(config),
    creditConfig: {
      freeDailyCredits: config.credits.freeDailyCredits,
      plusWeeklyCredits: config.credits.plusWeeklyCredits,
      plusDailyCapCredits: config.credits.plusDailyCap,
      textCost: config.credits.costText,
      mediaCost: config.credits.costMedia,
    },
    usage: {
      ...usageSnapshot,
      activePrayersCount,
      activePrayersLimit: window.limits.activePrayers,
    },
    ...extra,
  };
}

app.get('/v1/billing/status', async c => {
  const uid = c.get('uid');
  if (c.get('signedInWithPassword')) {
    await c.env.DB.prepare(`INSERT INTO credit_balances (user_id, bonus_credits, email_welcome_granted)
      VALUES (?, 500, 1)
      ON CONFLICT(user_id) DO UPDATE SET
        bonus_credits = credit_balances.bonus_credits + excluded.bonus_credits,
        email_welcome_granted = 1,
        updated_at = datetime('now')
      WHERE credit_balances.email_welcome_granted = 0`).bind(uid).run();
  }
  return c.json(await buildBillingStatusPayload(c, uid));
});

const billingRefreshBody = z.object({
  storefront: z.string().max(8).optional(),
  currencyCode: z.string().max(8).optional(),
  platform: z.enum(['ios', 'android']).optional(),
}).strict();

app.post('/v1/billing/refresh', async c => {
  const raw = (await c.req.text()).trim();
  let parsedBody: z.infer<typeof billingRefreshBody> | undefined;
  if (raw) {
    if (c.req.header('content-type')?.split(';')[0].trim().toLowerCase() !== 'application/json') {
      throw new HTTPException(415, { message: 'Use application/json' });
    }
    let decoded: unknown = null;
    try { decoded = JSON.parse(raw); } catch { decoded = null; }
    const parsed = billingRefreshBody.safeParse(decoded);
    if (!parsed.success) throw new HTTPException(400, { message: 'Invalid request body' });
    parsedBody = parsed.data;
  }
  const uid = c.get('uid');
  const { DB } = c.env;
  await ensureUser(DB, uid).run();
  const rateRow = await DB.prepare(
    'SELECT refresh_window_start, refresh_window_count FROM users WHERE id=?',
  ).bind(uid).first<{ refresh_window_start: string | null; refresh_window_count: number }>();

  const nowMs = Date.now();
  const windowStartMs = parseDbTimestampMs(rateRow?.refresh_window_start);
  const withinWindow = windowStartMs !== null && nowMs - windowStartMs < 600_000;
  if (withinWindow && (rateRow?.refresh_window_count ?? 0) >= 10) {
    c.header('Retry-After', String(Math.ceil((windowStartMs + 600_000 - nowMs) / 1000)));
    return c.json({ error: 'Too many refresh requests' }, 429);
  }
  await DB.prepare(
    `UPDATE users
     SET refresh_window_start = CASE
           WHEN refresh_window_start IS NULL OR datetime(refresh_window_start, '+10 minutes') <= datetime('now')
           THEN datetime('now') ELSE refresh_window_start END,
         refresh_window_count = CASE
           WHEN refresh_window_start IS NULL OR datetime(refresh_window_start, '+10 minutes') <= datetime('now')
           THEN 1 ELSE refresh_window_count + 1 END
     WHERE id = ?`,
  ).bind(uid).run();

  const fallbackStorefront =
    normalizePlusStorefront(parsedBody?.storefront) ??
    normalizePlusStorefront(parsedBody?.currencyCode) ??
    normalizePlusStorefront(c.req.header('x-companion-storefront') ?? c.req.header('cf-ipcountry'));

  try {
    await reconcileUidWithRevenueCat(c.env, uid, undefined, { fallbackStorefront });
    return c.json(await buildBillingStatusPayload(c, uid, { verificationDegraded: false }));
  } catch (err) {
    if (err instanceof BillingProviderOutageError) {
      // Keep verified D1 access intact during a RevenueCat outage.
      return c.json(await buildBillingStatusPayload(c, uid, { verificationDegraded: true }));
    }
    if (err instanceof BillingConfigError) {
      return c.json({ error: 'Service unavailable' }, 503);
    }
    throw err;
  }
});

const impressionBody = z.object({
  source: z.enum(['home_first_chat', 'profile', 'limit']).default('home_first_chat'),
  storefront: z.string().max(8).optional(),
  platform: z.enum(['ios', 'android']).optional(),
}).strict();

app.post('/v1/billing/paywall-impression', async c => {
  const payload = await body(c, impressionBody);
  const uid = c.get('uid');
  const user = await loadOrCreateUser(c.env.DB, uid);
  if (payload.source === 'home_first_chat') {
    await c.env.DB.prepare(
      "UPDATE users SET paywall_offer_seen_at = COALESCE(paywall_offer_seen_at, datetime('now')) WHERE id=?",
    ).bind(uid).run();
  }
  const hints = requestHints(c, user.billing_store);
  await recordTelemetry(c.env.DB, {
    eventType: 'paywall_impression',
    tier: isVerifiedPlus(user) ? 'plus' : 'free',
    storefront: payload.storefront ?? hints.storefront,
    platform: payload.platform ?? hints.platform,
    pricePhase: pricePhaseFromEnv(c.env),
  });
  return c.body(null, 204);
});

app.post('/v1/billing/credits/sync', async c => {
  const uid = c.get('uid');
  const config = readServerConfig(c.env);
  const now = new Date();
  const user = await loadOrCreateUser(c.env.DB, uid);
  try {
    await syncCreditPacksForUser(c.env, uid, user, now);
  } catch (err) {
    if (err instanceof BillingProviderOutageError || err instanceof BillingConfigError) {
      return c.json({ error: 'Service unavailable' }, 503);
    }
    throw err;
  }
  const storefront = effectiveStorefront(user, c);
  const window = resolveQuotaWindow(user, config, now, storefront);
  const [usageSnapshot, activePrayerRow] = await Promise.all([
    buildCurrentUsage(c.env.DB, user, window, config, now),
    c.env.DB.prepare("SELECT COUNT(*) AS n FROM prayer_journal WHERE user_id=? AND status='active'")
      .bind(uid).first<{ n: number }>(),
  ]);
  return c.json({
    usage: {
      ...usageSnapshot,
      activePrayersCount: activePrayerRow?.n ?? 0,
      activePrayersLimit: window.limits.activePrayers,
    },
  });
});

app.delete('/v1/account', async c => {
  const uid = c.get('uid');
  await c.env.DB.batch([
    c.env.DB.prepare('INSERT INTO deleted_accounts(user_id) VALUES (?) ON CONFLICT(user_id) DO NOTHING').bind(uid),
    c.env.DB.prepare('DELETE FROM credit_ledger WHERE user_id=?').bind(uid),
    c.env.DB.prepare('DELETE FROM credit_pack_grants WHERE user_id=?').bind(uid),
    c.env.DB.prepare('DELETE FROM credit_balances WHERE user_id=?').bind(uid),
    c.env.DB.prepare('DELETE FROM users WHERE id=?').bind(uid),
  ]);
  return c.json({
    deleted: true,
    storeCancellationNote:
      'Your app account and saved data have been deleted. Deleting your account does not cancel an active Apple App Store or Google Play subscription; cancel in your store subscription settings if needed.',
  });
});

app.get('/v1/prayers', async c => {
  const filter = c.req.query('status');
  const page = z.object({ limit: z.coerce.number().int().min(1).max(100).default(50),
    offset: z.coerce.number().int().min(0).max(1_000_000).default(0) }).safeParse(c.req.query());
  if ((filter !== undefined && !status.safeParse(filter).success) || !page.success)
    throw new HTTPException(400, { message: 'Invalid prayer filter or page' });
  const params = filter ? [c.get('uid'), filter] : [c.get('uid')];
  const { results } = await c.env.DB.prepare(`SELECT ${fields} FROM prayer_journal WHERE user_id=?
    ${filter ? 'AND status=?' : ''} ORDER BY updated_at DESC, id LIMIT ? OFFSET ?`)
    .bind(...params, page.data.limit, page.data.offset).all();
  return c.json({ prayers: results });
});
app.get('/v1/prayers/:id', async c => {
  const row = await c.env.DB.prepare(`SELECT ${fields} FROM prayer_journal WHERE user_id=? AND id=?`)
    .bind(c.get('uid'), c.req.param('id')).first();
  return row ? c.json(row) : c.json({ error: 'Prayer not found' }, 404);
});
app.post('/v1/prayers', async c => {
  const p = await body(c, prayerSave);
  const { DB } = c.env;
  const uid = c.get('uid');
  const key = p.saveKey ?? null;
  const config = readServerConfig(c.env);
  const user = await loadOrCreateUser(DB, uid);
  const plus = isVerifiedPlus(user);
  const activeLimit = plus
    ? plusLimitsForStorefront(config, effectiveStorefront(user, c)).activePrayers
    : config.free.activePrayers;
  // One statement both deduplicates and enforces the active prayer cap: the NOT EXISTS check handles
  // a sequential retry, and the unique (user_id, save_key) index handles concurrent retries.
  const inserted = await DB.prepare(`INSERT INTO prayer_journal
    (id,user_id,title,body,scripture_ref,save_key) SELECT ?, id, ?, ?, ?, ? FROM users WHERE id=?
    AND (? IS NULL OR NOT EXISTS (SELECT 1 FROM prayer_journal WHERE user_id=? AND save_key=?))
    AND (SELECT COUNT(*) FROM prayer_journal WHERE user_id=? AND status='active') < ?
    ON CONFLICT DO NOTHING RETURNING ${fields}`)
    .bind(crypto.randomUUID(), p.title, p.body, p.scriptureRef ?? null, key, uid, key, uid, key, uid, activeLimit)
    .all();
  if (inserted.results.length) return c.json(inserted.results[0], 201);
  if (key) {
    const existing = await DB.prepare(`SELECT ${fields} FROM prayer_journal WHERE user_id=? AND save_key=?`)
      .bind(uid, key).first<StoredPrayer>();
    if (existing) {
      // The save may already be stored and only the response lost. Replaying the same content is
      // idempotent; replaying a key with edited content is a conflict, never a silent overwrite and
      // never a second entry. A key that was never stored (for example a refused first attempt)
      // reaches the insert above and saves the edited content normally.
      const unchanged = existing.title === p.title && existing.body === p.body &&
        (existing.scriptureRef ?? null) === (p.scriptureRef ?? null);
      if (unchanged) return c.json(existing, 200);
      return c.json({ error: 'Save key already used for a different prayer', code: 'save_conflict' }, 409);
    }
  }
  const hints = requestHints(c, user.billing_store);
  await recordTelemetry(DB, {
    eventType: 'limit_hit',
    tier: plus ? 'plus' : 'free',
    storefront: hints.storefront,
    platform: hints.platform,
    pricePhase: config.pricePhase,
    limitKind: 'prayer',
  });
  return c.json({
    error: plus ? 'Plus prayer journal active limit reached' : 'Free prayer journal is full',
    code: 'prayer_limit_reached',
    plan: plus ? 'plus' : 'free',
    activeLimit,
    offerEligible: config.sellingEnabled && !plus && !isSafetySuppressed(user),
  }, 403);
});
app.patch('/v1/prayers/:id', async c => {
  const p = await body(c, patchPrayer);
  const { DB } = c.env;
  const uid = c.get('uid');
  const prayerId = c.req.param('id');
  const config = readServerConfig(c.env);
  const user = await loadOrCreateUser(DB, uid);
  const plus = isVerifiedPlus(user);
  const activeLimit = plus
    ? plusLimitsForStorefront(config, effectiveStorefront(user, c)).activePrayers
    : config.free.activePrayers;
  const row = await DB.prepare(`UPDATE prayer_journal SET title=COALESCE(?1,title), body=COALESCE(?2,body),
    scripture_ref=CASE WHEN ?3 THEN ?4 ELSE scripture_ref END, status=COALESCE(?5,status),
    answered_at=CASE WHEN ?5='answered' THEN COALESCE(answered_at,datetime('now')) WHEN ?5='active' THEN NULL ELSE answered_at END,
    answered_note=CASE WHEN COALESCE(?5,status)='active' THEN NULL WHEN ?6 THEN ?7 ELSE answered_note END,
    updated_at=datetime('now') WHERE id=?8 AND user_id=?9
      AND (
        COALESCE(?5, status) != 'active'
        OR status = 'active'
        OR (SELECT COUNT(*) FROM prayer_journal WHERE user_id=?9 AND status='active') < ?10
      )
    RETURNING ${fields}`)
    .bind(p.title ?? null, p.body ?? null, Number(p.scriptureRef !== undefined), p.scriptureRef ?? null,
      p.status ?? null, Number(p.answeredNote !== undefined), p.answeredNote ?? null, prayerId, uid, activeLimit).first();
  if (row) return c.json(row);
  const existing = await DB.prepare('SELECT status FROM prayer_journal WHERE id=? AND user_id=?')
    .bind(prayerId, uid).first<{ status: string }>();
  if (!existing) return c.json({ error: 'Prayer not found' }, 404);
  const hints = requestHints(c, user.billing_store);
  await recordTelemetry(DB, {
    eventType: 'limit_hit',
    tier: plus ? 'plus' : 'free',
    storefront: hints.storefront,
    platform: hints.platform,
    pricePhase: config.pricePhase,
    limitKind: 'prayer',
  });
  return c.json({
    error: plus ? 'Plus prayer journal active limit reached' : 'Free prayer journal is full',
    code: 'prayer_limit_reached',
    plan: plus ? 'plus' : 'free',
    activeLimit,
    offerEligible: config.sellingEnabled && !plus && !isSafetySuppressed(user),
  }, 403);
});
app.delete('/v1/prayers/:id', async c => {
  const row = await c.env.DB.prepare('DELETE FROM prayer_journal WHERE id=? AND user_id=? RETURNING id')
    .bind(c.req.param('id'), c.get('uid')).first();
  return row ? c.body(null, 204) : c.json({ error: 'Prayer not found' }, 404);
});

const chatRetentionCutoff = "datetime('now','-30 days')";

const noteBody = z.object({ content: text(200) }).strict();
const notesPreference = z.object({ enabled: z.boolean() }).strict();

app.get('/v1/notes', async c => {
  const uid = c.get('uid');
  const [user, notes] = await c.env.DB.batch([
    c.env.DB.prepare('SELECT notes_enabled AS enabled FROM users WHERE id=?').bind(uid),
    c.env.DB.prepare('SELECT id, content FROM noah_notes WHERE user_id=? ORDER BY rowid DESC LIMIT 30').bind(uid),
  ]);
  return c.json({ enabled: (user.results[0] as { enabled: number } | undefined)?.enabled === 1, notes: notes.results });
});

app.put('/v1/notes/settings', async c => {
  const { enabled } = await body(c, notesPreference);
  await c.env.DB.prepare(`INSERT INTO users(id,notes_enabled) VALUES (?,?)
    ON CONFLICT(id) DO UPDATE SET notes_enabled=excluded.notes_enabled`).bind(c.get('uid'), Number(enabled)).run();
  return c.body(null, 204);
});

app.post('/v1/notes', async c => {
  const { content } = await body(c, noteBody);
  const uid = c.get('uid');
  const note = await c.env.DB.prepare(`INSERT INTO noah_notes(id,user_id,content)
    SELECT ?,id,? FROM users WHERE id=? AND notes_enabled=1
      AND (SELECT count(*) FROM noah_notes WHERE user_id=users.id)<30
    RETURNING id,content`).bind(crypto.randomUUID(), content, uid).first();
  return note ? c.json(note, 201) : c.json({ error: 'Enable notes and keep fewer than 30 saved notes' }, 409);
});

app.patch('/v1/notes/:id', async c => {
  const { content } = await body(c, noteBody);
  const note = await c.env.DB.prepare('UPDATE noah_notes SET content=? WHERE id=? AND user_id=? RETURNING id,content')
    .bind(content, c.req.param('id'), c.get('uid')).first();
  return note ? c.json(note) : c.json({ error: 'Note not found' }, 404);
});

app.delete('/v1/notes/:id', async c => {
  const note = await c.env.DB.prepare('DELETE FROM noah_notes WHERE id=? AND user_id=? RETURNING id')
    .bind(c.req.param('id'), c.get('uid')).first();
  return note ? c.body(null, 204) : c.json({ error: 'Note not found' }, 404);
});

app.get('/v1/chat/suggestions', async c => {
  const kinds = c.req.queries('kind') ?? ['starter'];
  if (kinds.length !== 1 || kinds[0] !== 'starter')
    return c.json({ error: 'Invalid suggestion kind' }, 400);
  const requestedLang = c.req.queries('language');
  if (requestedLang && (requestedLang.length !== 1 || !language.safeParse(requestedLang[0]).success))
    return c.json({ error: 'Invalid suggestion language' }, 400);
  const lang = requestedLang?.[0] ?? (await c.env.DB.prepare(
    'SELECT preferred_language AS language FROM users WHERE id=?',
  ).bind(c.get('uid')).first<{ language: string }>())?.language ?? 'en';
  return c.json(starterSuggestions({ language: lang }));
});

app.get('/v1/chat/recent', async c => {
  const { results } = await c.env.DB.prepare(`
    SELECT conversation_id AS conversationId, role, content, modality,
      suggested_prayer AS suggestedPrayer, detected_emotion AS detectedEmotion,
      CASE WHEN json_valid(citations_json) THEN citations_json ELSE '[]' END AS citationsJson
    FROM messages WHERE user_id=?1 AND created_at >= ${chatRetentionCutoff}
      AND conversation_id = (
        SELECT id FROM conversations WHERE user_id=?1 AND updated_at >= ${chatRetentionCutoff}
          AND EXISTS (SELECT 1 FROM messages AS m WHERE m.conversation_id=conversations.id
            AND m.user_id=?1 AND m.created_at >= ${chatRetentionCutoff})
        ORDER BY updated_at DESC, rowid DESC LIMIT 1
      )
    ORDER BY created_at DESC, rowid DESC LIMIT 40`)
    .bind(c.get('uid')).all<{
      conversationId: string; role: 'user' | 'assistant'; content: string; modality: string;
      suggestedPrayer: string | null; detectedEmotion: string | null; citationsJson: string;
    }>();
  const conversationId = results[0]?.conversationId ?? null;
  const messages = results.reverse().map(({ conversationId: _id, citationsJson, ...message }) =>
    ({ ...message, citations: JSON.parse(citationsJson) as unknown }));
  return c.json({ conversationId, messages });
});

app.post('/v1/chat', async c => {
  const p = await body(c, chat);
  if (c.req.header('accept') === 'text/event-stream') {
    return streamChat(c, progress => respond(c, p, p.message, progress));
  }
  return c.json(await respond(c, p, p.message));
});

app.delete('/v1/chat/history', async c => {
  const { DB } = c.env;
  const uid = c.get('uid');
  await DB.batch([
    DB.prepare('UPDATE users SET chat_epoch=chat_epoch+1 WHERE id=?').bind(uid),
    DB.prepare('DELETE FROM conversations WHERE user_id=?').bind(uid),
    DB.prepare('DELETE FROM memories WHERE user_id=?').bind(uid),
    DB.prepare("DELETE FROM reply_reports WHERE user_id=? AND source='chat'").bind(uid),
  ]);
  return c.body(null, 204);
});

app.post('/v1/feedback/report', async c => {
  const report = await body(c, replyReport);
  const { DB } = c.env;
  const uid = c.get('uid');
  if (report.conversationId && !await DB.prepare('SELECT 1 FROM conversations WHERE id=? AND user_id=?')
    .bind(report.conversationId, uid).first()) throw new HTTPException(404, { message: 'Conversation not found' });

  const reportId = crypto.randomUUID();
  const [, write] = await DB.batch([
    ensureUser(DB, uid),
    DB.prepare(`INSERT INTO reply_reports (id,user_id,source,reason,reply,citations_json,note,conversation_id)
      SELECT ?,?,?,?,?,?,?,? WHERE (SELECT count(*) FROM reply_reports
        WHERE user_id=? AND created_at >= datetime('now','-1 day')) < 10`)
      .bind(reportId, uid, report.source, report.reason, report.reply, JSON.stringify(report.citations),
        report.note ?? null, report.conversationId ?? null, uid),
  ]);
  if (!write.success) throw new Error('Report write failed');
  if (write.meta.changes === 0) throw new HTTPException(429, { message: 'Report limit reached' });
  return c.json({ reportId }, 201);
});

const voiceMemory = '/v1/live-call/continuity';
const voiceMemoryTtl = 30 * 24 * 60 * 60 * 1000;
const exchange = z.object({ user: text(400), reply: text(600) }).strict();
const continuityRequest = z.object({
  continuity: z.object({ resumeId: z.string().uuid().optional(), capture: z.boolean().optional() }).strict(),
}).strict();

function isLiveCallPilot(c: Ctx) {
  const uid = c.get('uid');
  const { LIVE_CALL_TEST_UID, LIVE_CALL_PILOT_UIDS, LIVE_CALL_ADDITIONAL_PILOT_UID } = c.env;
  return Boolean(uid) && (uid === LIVE_CALL_TEST_UID || uid === LIVE_CALL_ADDITIONAL_PILOT_UID ||
    LIVE_CALL_PILOT_UIDS?.split(',').some(entry => entry.trim() === uid) === true);
}

function requireLiveCallAccess(c: Ctx) {
  const { LIVE_CALL_MODEL, LIVE_CALL_ACCESS } = c.env;
  const uid = c.get('uid');
  const allowed = LIVE_CALL_ACCESS === 'all' ? Boolean(uid) : isLiveCallPilot(c);
  if (!LIVE_CALL_MODEL || !allowed)
    throw new HTTPException(404, { message: 'Live Call unavailable' });
  return LIVE_CALL_MODEL;
}

function freeLiveCallDailyStarts(raw: string | undefined): number {
  const trimmed = raw?.trim();
  const parsed = trimmed && /^-?\d+$/.test(trimmed) ? Number(trimmed) : 2;
  return Math.min(10, Math.max(0, parsed));
}

async function reserveLiveCallStart(c: Ctx, uid: string) {
  const day = new Date().toISOString().slice(0, 10);
  const { DB } = c.env;
  let dailyLimit = 10;
  if (!isLiveCallPilot(c)) {
    const user = await loadOrCreateUser(DB, uid);
    if (!isVerifiedPlus(user)) {
      dailyLimit = freeLiveCallDailyStarts(c.env.LIVE_CALL_FREE_DAILY_STARTS);
    }
  }
  const throwQuota = () => {
    const reset = Date.parse(day) + 86_400_000;
    throw new ApiError(429, 'Daily Live Talk limit reached', { code: 'live_call_quota' },
      { 'Retry-After': String(Math.max(1, Math.ceil((reset - Date.now()) / 1000))) });
  };
  if (dailyLimit <= 0) throwQuota();
  const [, reservation] = await DB.batch([
    ensureUser(DB, uid),
    DB.prepare(`INSERT INTO live_call_usage (user_id, usage_date, starts) VALUES (?, ?, 1)
      ON CONFLICT(user_id, usage_date) DO UPDATE SET starts=starts+1 WHERE starts<?
      RETURNING starts`).bind(uid, day, dailyLimit),
  ]);
  if (!reservation.results.length) throwQuota();
}
app.use(voiceMemory, async (c, next) => { requireLiveCallAccess(c); await next(); });
app.use(voiceMemory + '/*', async (c, next) => { requireLiveCallAccess(c); await next(); });

app.put(voiceMemory + '/consent', async c => {
  const { enabled } = await body(c, z.object({ enabled: z.boolean() }).strict());
  const { DB } = c.env;
  const uid = c.get('uid');
  if (enabled) {
    await DB.batch([ensureUser(DB, uid), DB.prepare(
      'INSERT INTO voice_continuity(user_id) VALUES (?) ON CONFLICT(user_id) DO NOTHING',
    ).bind(uid)]);
  } else {
    await DB.prepare('DELETE FROM voice_continuity WHERE user_id=?').bind(uid).run();
  }
  return c.body(null, 204);
});

app.get(voiceMemory + '/latest', async c => {
  const offer = await c.env.DB.prepare(`UPDATE voice_continuity
    SET resume_id=coalesce(resume_id, ?)
    WHERE user_id=? AND updated_at>? RETURNING resume_id, updated_at`)
    .bind(crypto.randomUUID(), c.get('uid'), Date.now() - voiceMemoryTtl)
    .first<{ resume_id: string; updated_at: number }>();
  return c.json(offer ? {
    available: true, resumeId: offer.resume_id, updatedAt: new Date(offer.updated_at).toISOString(),
  } : { available: false });
});

app.delete(voiceMemory, async c => {
  await c.env.DB.prepare('DELETE FROM voice_continuity WHERE user_id=?').bind(c.get('uid')).run();
  return c.body(null, 204);
});

app.post(voiceMemory + '/exclude', async c => {
  await c.env.DB.prepare(`UPDATE voice_continuity
    SET capture_id=NULL, resume_id=NULL, exchange_json=NULL, updated_at=NULL WHERE user_id=?`)
    .bind(c.get('uid')).run();
  return c.body(null, 204);
});

app.put(voiceMemory + '/latest', async c => {
  const snapshot = await body(c, z.object({ captureId: z.string().uuid(), exchange }).strict());
  const result = await c.env.DB.prepare(`UPDATE voice_continuity
    SET capture_id=NULL, resume_id=NULL, exchange_json=?, updated_at=?
    WHERE user_id=? AND capture_id=?`)
    .bind(JSON.stringify(snapshot.exchange), Date.now(), c.get('uid'), snapshot.captureId).run();
  if (!result.meta.changes) throw new HTTPException(409, { message: 'Call cannot be saved' });
  return c.body(null, 204);
});

app.get('/v1/live-call/reviewed-starter', c => {
  requireLiveCallAccess(c);
  return c.json({ manualActivity: c.env.LIVE_CALL_MANUAL_ACTIVITY === 'true' });
});

app.post('/v1/live-call/reviewed-starter', async c => {
  requireLiveCallAccess(c);
  const { message } = await body(c, z.object({ message: text(400) }).strict());
  const starter = reviewedLiveCallStarter(message);
  return starter ? c.json(starter) : c.body(null, 204);
});

app.post('/v1/live-call/reviewed-follow-up', async c => {
  requireLiveCallAccess(c);
  const { message, earlierReplies } = await body(c, z.object({
    message: text(400), earlierReplies: z.array(text(600)).length(4),
  }).strict());
  const starter = reviewedLiveCallStarter(message);
  if (!starter || new Set(earlierReplies).size !== 4 ||
    !earlierReplies.every(reply => starter.variants.includes(reply)))
    throw new HTTPException(400, { message: 'Invalid reviewed reply history' });
  await reserveLiveCallStart(c, c.get('uid'));
  const signal = AbortSignal.any([c.get('requestSignal'), AbortSignal.timeout(12000)]);
  const { reply } = await generateReply(c.env, {
    message: starter.question, language: 'en', denomination: 'general',
    preferredTranslation: 'BSB', includePrayer: false, history: [],
    memories: [], prayers: [], passages: localScripturePassages(starter.citation.reference),
    previousReviewedReplies: earlierReplies,
  }, { voice: true, signal, briefSpokenReply: true });
  if (earlierReplies.includes(reply))
    return c.json({ reply: 'I can try explaining it another way. Which part would you like to talk through?' });
  const spoken = reply.length <= 550 ? reply : reply.slice(0, 550).replace(/\s+\S*$/u, '') + '…';
  return c.json({ reply: spoken });
});

app.get('/v1/live-call/relay', async c => {
  requireLiveCallAccess(c);
  if (c.req.header('Upgrade')?.toLowerCase() !== 'websocket')
    throw new HTTPException(426, { message: 'WebSocket upgrade required' });
  const voices = c.req.queries('voice');
  const voice = liveCallVoice.safeParse(voices?.[0]);
  if ((voices?.length ?? 0) > 1 || !voice.success)
    throw new HTTPException(400, { message: 'Unsupported Live Call voice' });
  const profile = await c.env.DB.prepare('SELECT preferred_language FROM users WHERE id=?')
    .bind(c.get('uid')).first<{ preferred_language: string }>();
  await reserveLiveCallStart(c, c.get('uid'));
  return liveRelay(c.env, c.get('requestSignal'), voice.data, profile?.preferred_language);
});

app.post('/v1/live-call/session', async c => {
  const { GEMINI_API_KEY, LIVE_CALL_MANUAL_ACTIVITY, DB } = c.env;
  const LIVE_CALL_MODEL = requireLiveCallAccess(c);
  if (!GEMINI_API_KEY || !/^gemini-[\w.-]+$/.test(LIVE_CALL_MODEL))
    throw new HTTPException(503, { message: 'Live Call unavailable' });
  const manualActivity = LIVE_CALL_MANUAL_ACTIVITY === 'true' && c.req.query('activityDetection') === 'manual';
  const voices = c.req.queries('voice');
  const voice = liveCallVoice.safeParse(voices?.[0]);
  if ((voices?.length ?? 0) > 1 || !voice.success)
    throw new HTTPException(400, { message: 'Unsupported Live Call voice' });
  const options = (await c.req.text()).trim() ? (await body(c, continuityRequest)).continuity : undefined;
  const uid = c.get('uid');
  await reserveLiveCallStart(c, uid);
  const [previous, userPref] = await Promise.all([
    options?.resumeId ? DB.prepare(`UPDATE voice_continuity SET resume_id=NULL
      WHERE user_id=? AND resume_id=? AND updated_at>? RETURNING exchange_json`)
      .bind(uid, options.resumeId, Date.now() - voiceMemoryTtl).first<{ exchange_json: string }>() : null,
    DB ? DB.prepare('SELECT preferred_language FROM users WHERE id=?').bind(uid).first<{ preferred_language: string }>() : null,
  ]);
  const session = await createLiveCallSession(
    GEMINI_API_KEY, LIVE_CALL_MODEL, c.req.raw.signal, manualActivity, voice.data,
    previous?.exchange_json, userPref?.preferred_language,
  );
  const captureId = options?.capture ? await DB.prepare(
    'UPDATE voice_continuity SET capture_id=? WHERE user_id=? RETURNING capture_id',
  ).bind(crypto.randomUUID(), uid).first<string>('capture_id') : null;
  return c.json({ ...session, ...(captureId ? { captureId } : {}) });
});

type ChatProgress = { signal: AbortSignal; generating: () => void };

// Client-facing refusal copy stays in the app, keyed by this closed code set. `status` is kept for
// older clients that map on HTTP semantics only. Codes distinguish the app's own daily-quota 429
// (`quota_exceeded`) from an upstream provider rate limit (`upstream_429`) on purpose.
function streamErrorBody(error: unknown) {
  if (error instanceof ApiError) {
    return { status: error.status, ...error.payload };
  }
  if (error instanceof HTTPException) {
    const code = error.status === 429 ? 'quota_exceeded' : error.status === 404 ? 'conversation_not_found'
      : error.status === 422 ? 'unintelligible' : 'http_' + error.status;
    return { status: error.status, code };
  }
  return { status: 503, code: failureReason(error) };
}

function streamChat(c: Ctx, run: (progress: ChatProgress) => ReturnType<typeof respond>) {
  const cancelled = new AbortController();
  const signal = AbortSignal.any([c.get('requestSignal'), cancelled.signal]);
  const encoder = new TextEncoder();
  const stream = new ReadableStream<Uint8Array>({
    start(controller) {
      function emit(event: string, data: unknown) {
        if (signal.aborted) return;
        // A consumer that has already gone away makes enqueue throw; the turn still finishes below so
        // the refund/history decision is never skipped by a closed stream.
        try { controller.enqueue(encoder.encode(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`)); }
        catch { /* stream already closed */ }
      }
      emit('status', { stage: 'preparing' });
      // Poll the connection while the provider is quiet so workerd can notice a lost client.
      const heartbeat = setInterval(() => {
        if (!signal.aborted && (controller.desiredSize ?? 0) > 0) {
          try { controller.enqueue(encoder.encode(': keep-alive\n\n')); }
          catch { clearInterval(heartbeat); }
        }
      }, 1000);
      c.executionCtx.waitUntil((async () => {
        try {
          const result = await run({ signal, generating: () => emit('status', { stage: 'generating' }) });
          // `streamMode: buffered` is the honest delivery label: the guards and citation cards need the
          // complete reply, so this event carries the whole validated response and no token deltas.
          emit('complete', { ...result, streamMode: 'buffered' });
        } catch (err) {
          if (signal.aborted) {
            // Cancelled or disconnected: respond's refund already ran, and nothing is stored.
            console.warn(JSON.stringify({ event: 'stream_client_closed', ...failureLog(err), reason: 'client_disconnected' }));
            return;
          }
          const retryAfterSeconds = logRequestFailure(err);
          emit('error', { ...streamErrorBody(err), retryAfterSeconds });
        } finally {
          clearInterval(heartbeat);
          if (!cancelled.signal.aborted) controller.close();
        }
      })());
    },
    cancel() { cancelled.abort(); },
  });
  c.header('Cache-Control', 'no-store, no-transform');
  c.header('Content-Type', 'text/event-stream; charset=utf-8');
  return c.body(stream);
}

// Confirms a user-approved reference against the local BSB source. No quota, no provider call, and
// no retained text: an extra media turn is never charged for confirmation.
const scriptureQuery = z.object({ reference: text(120) }).strict();
app.post('/v1/scripture/resolve', async c => {
  const p = await body(c, scriptureQuery);
  return c.json(resolvePassage(p.reference));
});

const mediaFields = chat.pick({ conversationId: true, language: true });
const visionFields = mediaFields.extend({ prompt: text(1000).optional() });
type Modality = 'voice' | 'vision';
type Upload = { file: File } & (
  { modality: 'voice'; mimeType: string } |
  { modality: 'vision'; mimeType: LlmImage['mimeType']; prompt: string }
);

async function mediaForm<T extends z.ZodTypeAny>(c: Ctx, field: 'audio' | 'image', maxBytes: number, schema: T) {
  if (!/^multipart\/form-data\s*;/i.test(c.req.header('content-type') ?? ''))
    throw new HTTPException(415, { message: 'Use multipart/form-data' });
  const form = await c.req.formData().catch(() => null);
  const file = form?.get(field);
  if (!(file instanceof File) || !form || file.size === 0 || form.getAll(field).length !== 1)
    throw new HTTPException(400, { message: 'Provide one ' + field + ' file' });
  if (file.size > maxBytes) throw new HTTPException(413, { message: 'Body too large' });
  const metadata = [...form.entries()].filter(([key]) => key !== field);
  const fields = schema.safeParse(Object.fromEntries(metadata));
  if (!fields.success || metadata.length !== new Set(metadata.map(([key]) => key)).size)
    throw new HTTPException(400, { message: 'Invalid upload fields' });
  return { file, fields: fields.data as z.output<T> };
}

app.post('/v1/voice', async c => {
  const { file, fields } = await mediaForm(c, 'audio', maxVoiceBytes, mediaFields);
  const prefix = new TextDecoder().decode(await file.slice(0, 12).arrayBuffer());
  let mimeType: string;
  if (/\.ogg$/i.test(file.name) && prefix.startsWith('OggS')) mimeType = 'audio/ogg';
  else if (/\.m4a$/i.test(file.name) && prefix.slice(4, 8) === 'ftyp') mimeType = 'audio/mp4';
  else throw new HTTPException(415, { message: 'Upload an M4A or Ogg audio file' });
  return c.json(await respond(c, fields, { file, mimeType, modality: 'voice' }));
});

app.post('/v1/vision', async c => {
  const { file, fields } = await mediaForm(c, 'image', maxVisionBytes, visionFields);
  const prefix = new Uint8Array(await file.slice(0, 12).arrayBuffer());
  let mimeType: LlmImage['mimeType'];
  if (prefix[0] === 0xff && prefix[1] === 0xd8 && prefix[2] === 0xff) mimeType = 'image/jpeg';
  else if (String.fromCharCode(...prefix.slice(0, 4)) === 'RIFF' &&
    String.fromCharCode(...prefix.slice(8, 12)) === 'WEBP') mimeType = 'image/webp';
  else throw new HTTPException(415, { message: 'Upload a JPEG or WebP image' });
  return c.json(await respond(c, { ...fields, includePrayer: false }, {
    file, mimeType, modality: 'vision', prompt: fields.prompt ?? 'Explain this Bible page or study note in plain language.',
  }));
});

type UsageResult = ReturnType<typeof buildUsageSnapshot> | CreditUsageSnapshot;
type ChatParams = Omit<z.infer<typeof chat>, 'message'>;
type ReviewedSend = { id: string; claimed: boolean };
type ChatResult = Awaited<ReturnType<typeof generateReply>> & {
  conversationId: string; audioUrl: null; usage: UsageResult;
  offerEligible?: boolean; transcript?: string; extractedText?: string; passageCandidates?: string[];
};
const clientTurnId = z.string().uuid();

async function respond(c: Ctx, p: ChatParams, input: string | Upload, progress?: ChatProgress) {
  const header = typeof input === 'string' ? c.req.header('X-Client-Turn-Id') : undefined;
  const parsed = header === undefined ? undefined : clientTurnId.safeParse(header);
  if (parsed && !parsed.success) throw new HTTPException(400, { message: 'Invalid chat turn ID' });
  const send = parsed ? { id: parsed.data, claimed: false } : undefined;
  const turn = respondToTurn(c, p, input, progress, send).finally(async () => {
    if (send?.claimed) {
      await c.env.DB.prepare(`DELETE FROM reviewed_chat_sends
        WHERE user_id=? AND send_id=? AND response_json IS NULL`).bind(c.get('uid'), send.id).run();
    }
  });
  if (!progress && (typeof input === 'string' || input.modality === 'vision')) {
    // Keep a reserved turn alive long enough to refund after the client disconnects.
    c.executionCtx.waitUntil(turn.catch(() => {}));
  }
  return turn;
}

async function respondToTurn(c: Ctx, p: ChatParams, input: string | Upload,
  progress?: ChatProgress, send?: ReviewedSend): Promise<ChatResult> {
  const modality = typeof input === 'string' ? 'text' : input.modality;
  const signal = progress?.signal ?? (modality === 'voice' ? undefined : c.get('requestSignal'));
  signal?.throwIfAborted();
  const isMedia = modality !== 'text';
  const env = c.env, db = env.DB, uid = c.get('uid');
  const config = readServerConfig(env);
  const now = new Date();
  const id = p.conversationId ?? crypto.randomUUID();
  const user = await loadOrCreateUser(db, uid);
  const window = resolveQuotaWindow(user, config, now, effectiveStorefront(user, c));
  const lang = p.language ?? user.language;
  const hints = requestHints(c, user.billing_store);
  const usageSamples: ModelUsageSample[] = [];
  const onUsage = (sample: ModelUsageSample) => usageSamples.push(sample);

  const flushUsageTelemetry = async () => {
    const aiTurnId = usageSamples.some(sample => sample.provider) ? crypto.randomUUID() : undefined;
    for (const sample of usageSamples.splice(0)) {
      await recordTelemetry(db, {
        ...sample,
        eventType: 'ai_turn',
        tier: window.plan,
        storefront: hints.storefront,
        platform: hints.platform,
        pricePhase: config.pricePhase,
        aiTurnId,
        estimatedCostMicros: estimateCostMicros(sample),
      }).catch(() => {
        console.warn(JSON.stringify({ event: 'ai_telemetry_unavailable' }));
      });
    }
  };

  const suppressSafety24h = db
    .prepare("UPDATE users SET safety_suppressed_until = datetime('now', '+24 hours') WHERE id = ?")
    .bind(uid);
  const currentUsage = () => buildCurrentUsage(db, user, window, config, now);

  const emergency = typeof input === 'string' ? crisisReply(input, lang) : null;
  const medical = typeof input === 'string' && !emergency ? medicalEmergencyReply(input, lang) : null;
  if (medical) {
    await suppressSafety24h.run();
    return {
      ...medical,
      conversationId: id,
      audioUrl: null,
      offerEligible: false,
      usage: await currentUsage(),
    };
  }
  const recentSafetyTurn = typeof input === 'string' && !emergency && p.conversationId && crisisFollowUp.test(input)
    ? await db.prepare("SELECT id FROM conversations WHERE id=? AND user_id=? AND safety_until > datetime('now')")
      .bind(id, uid).first()
    : null;
  if (emergency || recentSafetyTurn) {
    let responseId = id;
    if (emergency) {
      const mark = (conversationId: string) => db.prepare(`INSERT INTO conversations(id,user_id,safety_until)
        SELECT ?1,id,datetime('now','+10 minutes') FROM users WHERE id=?2 AND chat_epoch=?3
        ON CONFLICT(id) DO UPDATE SET safety_until=excluded.safety_until WHERE conversations.user_id=excluded.user_id RETURNING id`)
        .bind(conversationId, uid, user.chat_epoch).first();
      if (!await mark(id)) {
        responseId = crypto.randomUUID();
        await mark(responseId);
      }
    }
    await suppressSafety24h.run();
    return {
      ...(emergency ?? safetyReply(lang)),
      conversationId: responseId,
      audioUrl: null,
      offerEligible: false,
      usage: await currentUsage(),
    };
  }

  const ensureConversation = () => db.prepare(`INSERT INTO conversations(id,user_id)
    SELECT ?1,id FROM users WHERE id=?2 AND chat_epoch=?3
    ON CONFLICT(id) DO UPDATE SET safety_until=CASE WHEN safety_until > datetime('now') THEN safety_until END
    WHERE conversations.user_id=excluded.user_id RETURNING id,safety_until`)
    .bind(id, uid, user.chat_epoch).first<{ id: string; safety_until: string | null }>();

  let reviewedRepeat: { questionId: string; previousReviewedReplies: string[]; askedForDifferentExplanation: boolean } | undefined;
  if (send && typeof input === 'string') {
    const requestHash = await reviewedRequestHash(input);
    const replay = async () => {
      const prior = await db.prepare(`SELECT s.conversation_id, s.request_hash, s.response_json,
        c.safety_until > datetime('now') AS safety_active
        FROM reviewed_chat_sends s JOIN conversations c ON c.id=s.conversation_id AND c.user_id=s.user_id
        WHERE s.user_id=? AND s.send_id=? AND s.created_at >= ${chatRetentionCutoff}`).bind(uid, send.id).first<{
          conversation_id: string; request_hash: string; response_json: string | null; safety_active: number | null;
        }>();
      if (!prior) return;
      if (prior.request_hash !== requestHash || (p.conversationId && prior.conversation_id !== p.conversationId) || prior.safety_active)
        throw new HTTPException(409, { message: 'Chat turn does not match this request' });
      if (!prior.response_json) throw new HTTPException(409, { message: 'Chat turn is already in progress' });
      const response = JSON.parse(prior.response_json) as ChatResult;
      return { ...response, usage: await currentUsage() };
    };
    const previous = await replay();
    if (previous) return previous;

    const askedForDifferentExplanation = !p.suggestion && reviewedFeedback.test(input);
    const priorQuestion = askedForDifferentExplanation && p.conversationId
      ? await db.prepare(`SELECT reviewed_question_id FROM messages WHERE user_id=? AND conversation_id=?
        AND role='assistant' AND created_at >= ${chatRetentionCutoff}
        ORDER BY created_at DESC, rowid DESC LIMIT 1`).bind(uid, id).first<string>('reviewed_question_id')
      : null;
    const questionId = p.suggestion?.id ?? priorQuestion ?? reviewedStarterIdForText(input);
    const variants = questionId ? reviewedStarterVariants(questionId) : undefined;
    const hit = questionId && variants ? (p.suggestion
      ? reviewedSuggestion(questionId, p.suggestion.catalogVersion, input, lang, user.translation)
      : reviewedStarterById(questionId, lang, user.translation)) : undefined;
    if (questionId && variants && hit?.isStarter) {
      const owned = await ensureConversation();
      if (!owned) throw new HTTPException(404, { message: 'Conversation not found' });
      if (!owned.safety_until) {
        const claimed = await db.prepare(`INSERT INTO reviewed_chat_sends(user_id,send_id,conversation_id,request_hash)
          SELECT ?1,?2,?3,?4 WHERE EXISTS(SELECT 1 FROM users WHERE id=?1 AND chat_epoch=?5)
          AND EXISTS(SELECT 1 FROM conversations WHERE id=?3 AND user_id=?1)
          ON CONFLICT(user_id,send_id) DO NOTHING RETURNING send_id`)
          .bind(uid, send.id, id, requestHash, user.chat_epoch).first();
        if (!claimed) {
          const result = await replay();
          if (result) return result;
          throw new HTTPException(409, { message: 'Chat history was deleted' });
        }
        send.claimed = true;
        signal?.throwIfAborted();
        if (!askedForDifferentExplanation) {
          const { isStarter: _isStarter, ...saved } = hit;
          const response = { conversationId: id, ...saved, audioUrl: null, usage: await currentUsage() };
          const reply = await writeReviewedVariant(db, {
            conversationId: id, userId: uid, epoch: user.chat_epoch, sendId: send.id,
            questionId, message: input, variants, response,
          });
          if (reply !== undefined) {
            await recordTelemetry(db, {
              eventType: 'ai_turn', tier: window.plan, storefront: hints.storefront,
              platform: hints.platform, pricePhase: config.pricePhase, model: 'reviewed_starter', stage: 'chat',
            });
            return { ...response, reply };
          }
        }
        const previous = await db.prepare(`SELECT content FROM messages WHERE user_id=? AND conversation_id=?
          AND reviewed_question_id=? AND reviewed_variant IS NOT NULL AND created_at >= ${chatRetentionCutoff}
          ORDER BY created_at, rowid LIMIT 4`).bind(uid, id, questionId).all<{content: string}>();
        // A failed guarded write is different from switching to Gemini after four distinct variants.
        if (!askedForDifferentExplanation && previous.results.length !== variants.length)
          throw new HTTPException(409, { message: 'Chat history or safety state changed' });
        reviewedRepeat = { questionId, previousReviewedReplies: previous.results.map(row => row.content), askedForDifferentExplanation };
      }
    }
  }

  // Reviewed starter replies (`s.*`) keep the `/v1/chat` route, ownership, and safety rules
  // without consuming daily or monthly quota.
  if (!reviewedRepeat && typeof input === 'string' && p.suggestion?.id.startsWith('s.')) {
    const ownedStarter = await ensureConversation();
    if (!ownedStarter) throw new HTTPException(404, { message: 'Conversation not found' });
    const starterHit = !ownedStarter.safety_until
      ? reviewedSuggestion(p.suggestion.id, p.suggestion.catalogVersion, input, lang, user.translation)
      : undefined;
    if (starterHit?.isStarter) {
      const { isStarter: _isStarter, ...starterResult } = starterHit;
      const [written] = await db.batch([
        db.prepare(`WITH turns(id,role,content,suggested_prayer,detected_emotion,citations_json) AS (
          VALUES (?1,'user',?4,NULL,NULL,NULL),(?5,'assistant',?6,?7,?8,?9))
          INSERT INTO messages(id,conversation_id,user_id,role,content,suggested_prayer,detected_emotion,citations_json,modality)
          SELECT turns.id,?2,?3,role,content,suggested_prayer,detected_emotion,citations_json,?10 FROM turns
          WHERE EXISTS (SELECT 1 FROM users WHERE id=?3 AND chat_epoch=?11) RETURNING id`)
          .bind(crypto.randomUUID(), id, uid, input, crypto.randomUUID(), starterResult.reply, starterResult.suggestedPrayer,
            starterResult.detectedEmotion, JSON.stringify(starterResult.citations), modality, user.chat_epoch),
        db.prepare(`UPDATE conversations SET updated_at=datetime('now') WHERE id=?1 AND user_id=?2
          AND EXISTS (SELECT 1 FROM users WHERE id=?2 AND chat_epoch=?3)`).bind(id, uid, user.chat_epoch),
      ]);
      if (!written.results.length) throw new HTTPException(409, { message: 'Chat history was deleted' });
      await recordTelemetry(db, {
        eventType: 'ai_turn',
        tier: window.plan,
        storefront: hints.storefront,
        platform: hints.platform,
        pricePhase: config.pricePhase,
        model: 'reviewed_starter',
        stage: 'chat',
      });
      return {
        conversationId: id,
        ...starterResult,
        audioUrl: null,
        usage: await currentUsage(),
      };
    }
  }

  // Screen photo prompts before OCR and quota, just as for text Chat.
  if (typeof input !== 'string' && input.modality === 'vision') {
    const promptSafety = crisisReply(input.prompt, lang) ?? medicalEmergencyReply(input.prompt, lang);
    if (promptSafety) {
      await suppressSafety24h.run();
      return {
        conversationId: id,
        ...promptSafety,
        extractedText: '',
        passageCandidates: [],
        audioUrl: null,
        offerEligible: false,
        usage: await currentUsage(),
      };
    }
  }

  const runOverQuotaSafety = async (): Promise<'crisis' | 'safe' | 'inconclusive' | 'skip'> => {
    if (modality !== 'text' && modality !== 'voice') return 'skip';
    if (config.creditsEnabled) {
      await db.prepare(
        'INSERT INTO daily_usage(user_id, usage_date, text_count, media_count) VALUES (?, ?, 0, 0) ON CONFLICT(user_id, usage_date) DO NOTHING',
      ).bind(uid, window.dayUsageKey).run();
    }
    const screenAllowed = await db.prepare(
      `UPDATE daily_usage SET safety_screen_count = safety_screen_count + 1
       WHERE user_id=?1 AND usage_date=?2 AND safety_screen_count < ?3
       RETURNING safety_screen_count`,
    ).bind(uid, window.dayUsageKey, config.safetyScreenDailyLimit).first();
    if (!screenAllowed) return 'inconclusive';
    const outcome = await screenOverQuotaSafety(env, {
      text: typeof input === 'string' ? input : undefined,
      voice: typeof input !== 'string' && input.modality === 'voice' ? { file: input.file, mimeType: input.mimeType } : undefined,
      signal,
      onUsage,
    });
    await flushUsageTelemetry();
    return outcome;
  };

  signal?.throwIfAborted();
  let reservedUsage: UsageResult;
  let creditRequestId: string | undefined;

  if (config.creditsEnabled) {
    creditRequestId = crypto.randomUUID();
    const cost = isMedia ? config.credits.costMedia : config.credits.costText;
    const spend = await spendCreditsAtomic(db, user, window, config, cost, creditRequestId, now);
    const blockedUsage = buildCreditUsageSnapshot(window, spend.credits, config);
    if (!spend.allowed) {
      let offerEligible = config.sellingEnabled && window.plan === 'free' && !isSafetySuppressed(user, now);
      const screenOutcome = await runOverQuotaSafety();
      if (screenOutcome === 'crisis') {
        await suppressSafety24h.run();
        const safe = safetyReply(lang);
        return {
          conversationId: id,
          ...safe,
          ...(modality === 'voice' ? { transcript: '' } : {}),
          audioUrl: null,
          offerEligible: false,
          usage: blockedUsage,
        };
      }
      if (screenOutcome === 'inconclusive') {
        offerEligible = false;
      }
      await recordTelemetry(db, {
        eventType: 'limit_hit',
        tier: window.plan,
        storefront: hints.storefront,
        platform: hints.platform,
        pricePhase: config.pricePhase,
        limitKind: spend.limitKind,
      });
      const resetMs = Date.parse(spend.resetAt);
      const retryAfterSec = Math.max(1, Math.ceil((resetMs - Date.now()) / 1000));
      const limitMessage = spend.limitKind === 'daily_cap'
        ? 'Daily credit cap reached'
        : spend.limitKind === 'weekly'
          ? 'Weekly credit limit reached'
          : 'Daily credit limit reached';
      throw new ApiError(
        429,
        limitMessage,
        {
          code: 'credits_exhausted',
          limitKind: spend.limitKind,
          resetAt: spend.resetAt,
          plan: window.plan,
          offerEligible,
          packsAvailable: true,
          usage: blockedUsage,
        },
        progress ? undefined : { 'Retry-After': String(retryAfterSec) },
      );
    }
    reservedUsage = blockedUsage;
  } else {
    // Atomically check and increment both daily and monthly counters in one D1 transaction.
    const reservation = await reserveTurnAtomic(db, uid, window, isMedia);
    if (!reservation.allowed) {
      let offerEligible = config.sellingEnabled && window.plan === 'free' && !isSafetySuppressed(user, now);
      const screenOutcome = await runOverQuotaSafety();
      if (screenOutcome === 'crisis') {
        await suppressSafety24h.run();
        const safe = safetyReply(lang);
        return {
          conversationId: id,
          ...safe,
          ...(modality === 'voice' ? { transcript: '' } : {}),
          audioUrl: null,
          offerEligible: false,
          usage: buildUsageSnapshot(window, reservation.counts),
        };
      }
      if (screenOutcome === 'inconclusive') {
        offerEligible = false;
      }

      await recordTelemetry(db, {
        eventType: 'limit_hit',
        tier: window.plan,
        storefront: hints.storefront,
        platform: hints.platform,
        pricePhase: config.pricePhase,
        limitKind: reservation.limitKind,
      });

      const resetMs = Date.parse(reservation.resetAt);
      const retryAfterSec = Math.max(1, Math.ceil((resetMs - Date.now()) / 1000));
      const limitMessage = isMedia
        ? (reservation.limitKind === 'monthly' ? 'Monthly media limit reached' : 'Daily media limit reached')
        : (reservation.limitKind === 'monthly' ? 'Monthly text limit reached' : 'Daily text limit reached');

      throw new ApiError(
        429,
        limitMessage,
        {
          code: 'quota_exceeded',
          limitKind: reservation.limitKind,
          resetAt: reservation.resetAt,
          plan: window.plan,
          offerEligible,
          usage: buildUsageSnapshot(window, reservation.counts),
        },
        progress ? undefined : { 'Retry-After': String(retryAfterSec) },
      );
    }
    reservedUsage = buildUsageSnapshot(window, reservation.counts);
  }

  const refundReserved = async (): Promise<UsageResult> => {
    if (creditRequestId) {
      await refundCreditsAtomic(db, uid, creditRequestId);
      return currentUsage();
    }
    const released = await refundTurnAtomic(db, uid, window, isMedia);
    return buildUsageSnapshot(window, released);
  };

  try {
    const markSafety = db.prepare(`UPDATE conversations SET safety_until=datetime('now','+10 minutes') WHERE id=?1 AND user_id=?2
      AND EXISTS(SELECT 1 FROM users WHERE id=?2 AND chat_epoch=?3)`).bind(id, uid, user.chat_epoch);
    signal?.throwIfAborted();
    const owned = await ensureConversation();
    if (!owned) throw new HTTPException(404, { message: 'Conversation not found' });
    if (reviewedRepeat && owned.safety_until)
      throw new HTTPException(409, { message: 'Chat safety state changed' });
    const voice = typeof input !== 'string' && input.modality === 'voice'
      ? await transcribeVoice(env, input.file, input.mimeType, { signal, onUsage }) : null;
    const studyRouting = modality === 'vision' ? await loadRoutingPolicy(env) : undefined;
    const study = typeof input !== 'string' && input.modality === 'vision'
      ? await readStudyImage(env, input.file, input.mimeType, { routing: studyRouting, signal, onUsage }).catch(error => {
        if (failureReason(error) === 'safety_block') return null;
        throw error;
      }) : undefined;
    const photoText = study?.extractedText;
    if (voice?.transcript === '') throw new HTTPException(422, { message: 'No intelligible speech detected' });
    if (photoText === '') throw new HTTPException(422, { message: 'No readable text detected' });
    const message = typeof input === 'string' ? input : input.modality === 'vision' ? input.prompt : voice?.transcript ?? '';
    const speechCrisis = voice ? crisisReply(message, lang) : null;
    const speechMedical = voice && !speechCrisis ? medicalEmergencyReply(message, lang) : null;
    if (speechCrisis || speechMedical) {
      if (speechCrisis) await markSafety.run();
      await suppressSafety24h.run();
      return {
        conversationId: id,
        ...(speechCrisis ?? speechMedical!),
        transcript: message,
        audioUrl: null,
        offerEligible: false,
        usage: await refundReserved(),
      };
    }
    const mood = voice?.mood ?? p.mood;
    const reviewedHit = !reviewedRepeat && typeof input === 'string' && p.suggestion && !owned.safety_until
      ? reviewedSuggestion(p.suggestion.id, p.suggestion.catalogVersion, message, lang, user.translation) : undefined;
    const reviewed = reviewedHit ? (({ isStarter: _s, ...rest }) => rest)(reviewedHit) : undefined;
    const result = study === null ? safetyReply(lang) : reviewed ?? await (async () => {
      const [history, retrievedPassages, notes] = await Promise.all([
        db.prepare(`SELECT role, content FROM messages WHERE conversation_id=? AND user_id=?
          AND created_at >= ${chatRetentionCutoff}
          ORDER BY created_at DESC, rowid DESC LIMIT 8`).bind(id, uid).all<{role:'user'|'assistant'; content:string}>(),
        retrievePassages(env, photoText === undefined ? message : photoText + '\n' + message, mood, signal),
        typeof input === 'string' ? db.prepare(`SELECT content FROM noah_notes WHERE user_id=?1
          AND EXISTS (SELECT 1 FROM users WHERE id=?1 AND notes_enabled=1)
          AND NOT EXISTS (SELECT 1 FROM conversations WHERE id=?2 AND user_id=?1 AND safety_until > datetime('now'))
          ORDER BY rowid DESC LIMIT 30`).bind(uid, id).all<{content: string}>() : {results: []},
      ]);
      signal?.throwIfAborted();
      const passages = !retrievedPassages.length && photoText === undefined ? localScripturePassages(message) : retrievedPassages;
      // shortcut: shared keywords rank notes until relevance tests justify semantic retrieval.
      const keywords = (value: string) => new Set(value.toLowerCase().match(/[\p{L}\p{N}]{4,}/gu) ?? []);
      const currentWords = keywords(message);
      const memories = notes.results.filter(note => [...keywords(note.content)].some(word =>
        currentWords.has(word) && !['please', 'about', 'would', 'could', 'should', 'remember', 'with', 'that', 'this', 'what', 'have'].includes(word)))
        .slice(0, 3).map(note => note.content);
      const generated = await generateReply(env, { message, language: lang, denomination: user.denomination,
        preferredTranslation: user.translation, mood, photoText, includePrayer: p.includePrayer,
        history: history.results.reverse(), memories, prayers: [], passages,
        ...(reviewedRepeat ? {
          previousReviewedReplies: reviewedRepeat.previousReviewedReplies,
          askedForDifferentExplanation: reviewedRepeat.askedForDifferentExplanation,
        } : {}) },
        { voice: modality === 'voice', stream: !!progress, routing: studyRouting, signal, onUsage,
          onStage: stage => { if (stage !== 'validating') progress?.generating(); } });
      if (!generated.crisis && reviewedRepeat?.previousReviewedReplies.includes(generated.reply.trim())) {
        return { ...generated, reply: 'Which part would you like me to explain in a different way?',
          suggestedPrayer: null, citations: [] };
      }
      return generated;
    })();
    signal?.throwIfAborted();
    if (result.crisis) {
      await markSafety.run();
      await suppressSafety24h.run();
      return {
        conversationId: id,
        ...result,
        ...(voice ? { transcript: message } : {}),
        audioUrl: null,
        offerEligible: false,
        usage: await refundReserved(),
      };
    }
    // A reply already generating when history is deleted must not restore either turn.
    const assistantId = crypto.randomUUID();
    const response = { conversationId: id, ...result, ...(voice ? { transcript: message } : {}),
      ...(photoText === undefined ? {} : { extractedText: photoText,
        passageCandidates: passageCandidates(photoText, study?.suggestedReference) }),
      audioUrl: null, usage: reservedUsage };
    const [written] = await db.batch([
      db.prepare(`WITH turns(id,role,content,suggested_prayer,detected_emotion,citations_json,reviewed_question_id) AS (
        VALUES (?1,'user',?4,NULL,NULL,NULL,NULL),(?5,'assistant',?6,?7,?8,?9,?12))
        INSERT INTO messages(id,conversation_id,user_id,role,content,suggested_prayer,detected_emotion,citations_json,modality,reviewed_question_id)
        SELECT turns.id,?2,?3,role,content,suggested_prayer,detected_emotion,citations_json,?10,reviewed_question_id FROM turns
        WHERE EXISTS (SELECT 1 FROM users WHERE id=?3 AND chat_epoch=?11) RETURNING id`)
        .bind(crypto.randomUUID(), id, uid, message, assistantId, result.reply, result.suggestedPrayer,
          result.detectedEmotion, JSON.stringify(result.citations), modality, user.chat_epoch, reviewedRepeat?.questionId ?? null),
      db.prepare(`UPDATE conversations SET updated_at=datetime('now') WHERE id=?1 AND user_id=?2
        AND EXISTS (SELECT 1 FROM users WHERE id=?2 AND chat_epoch=?3)`).bind(id, uid, user.chat_epoch),
      ...(reviewedRepeat && send ? [completeReviewedSend(db, uid, send.id, response, assistantId)] : []),
    ]);
    if (!written.results.length) throw new HTTPException(409, { message: 'Chat history was deleted' });
    return response;
  } catch (err) {
    if (creditRequestId) {
      await refundCreditsAtomic(db, uid, creditRequestId);
    } else {
      await refundTurnAtomic(db, uid, window, isMedia);
    }
    throw err;
  } finally {
    await flushUsageTelemetry();
  }
}

export default {
  fetch: app.fetch,
  async scheduled(_event: ScheduledController, env: Env) {
    const { DB } = env;
    await DB.batch([
      DB.prepare(`DELETE FROM messages WHERE rowid IN (
        SELECT rowid FROM messages WHERE created_at < ${chatRetentionCutoff} ORDER BY created_at LIMIT 1000)`),
      DB.prepare(`DELETE FROM reviewed_chat_sends WHERE rowid IN (
        SELECT rowid FROM reviewed_chat_sends WHERE created_at < ${chatRetentionCutoff} ORDER BY created_at LIMIT 1000)`),
      DB.prepare(`DELETE FROM conversations WHERE rowid IN (
        SELECT rowid FROM conversations WHERE updated_at < ${chatRetentionCutoff} ORDER BY updated_at LIMIT 250)`),
      DB.prepare(`DELETE FROM memories WHERE rowid IN (
        SELECT rowid FROM memories WHERE created_at < datetime('now','-90 days') ORDER BY created_at LIMIT 1000)`),
      DB.prepare(`DELETE FROM reply_reports WHERE rowid IN (
        SELECT rowid FROM reply_reports WHERE created_at < datetime('now','-30 days') ORDER BY created_at LIMIT 1000)`),
      DB.prepare(`DELETE FROM telemetry_events WHERE rowid IN (
        SELECT rowid FROM telemetry_events WHERE created_at < datetime('now','-90 days') ORDER BY created_at LIMIT 1000)`),
      DB.prepare("UPDATE conversations SET safety_until=NULL WHERE safety_until <= datetime('now')"),
      DB.prepare("UPDATE users SET safety_suppressed_until=NULL WHERE safety_suppressed_until <= datetime('now')"),
      DB.prepare("DELETE FROM live_call_usage WHERE usage_date < date('now')"),
      DB.prepare(`UPDATE voice_continuity SET exchange_json=NULL, resume_id=NULL, updated_at=NULL
        WHERE updated_at<=?`).bind(Date.now() - voiceMemoryTtl),
    ]);
    await reconcilePendingSubscriptions(env);
    await DB.prepare('DELETE FROM bible_annotations WHERE deleted=1 AND server_updated_at<?')
      .bind(Date.now() - 90 * 86_400_000).run();
  },
};
