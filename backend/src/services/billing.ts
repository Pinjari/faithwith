import { z } from 'zod';
import type { Env } from '../index';
import type { BillingStatus, BillingStore, PlanTier, StorefrontCode, UserQuotaRow } from './quota';
import { isVerifiedPlus, normalizePlusStorefront, parseDbTimestampMs, readServerConfig } from './quota';
import { grantPackPurchaseAtomic, resolvePackForProduct, revokePackGrantAtomic } from './credits';
import { pricePhaseFromEnv, recordTelemetry } from './telemetry';

export class BillingProviderOutageError extends Error {
  constructor(message = 'Subscription verification unavailable') {
    super(message);
    this.name = 'BillingProviderOutageError';
  }
}

export class BillingConfigError extends Error {
  constructor(message = 'Billing not configured') {
    super(message);
    this.name = 'BillingConfigError';
  }
}

const rcSubscriptionSchema = z.object({
  expires_date: z.string().nullable().optional(),
  purchase_date: z.string().nullable().optional(),
  original_purchase_date: z.string().nullable().optional(),
  is_sandbox: z.boolean().optional(),
  store: z.string().optional(),
  country_code: z.string().nullable().optional(),
  price: z
    .object({
      amount: z.number().optional(),
      currency: z.string().optional(),
    })
    .nullable()
    .optional(),
  unsubscribe_detected_at: z.string().nullable().optional(),
  billing_issues_detected_at: z.string().nullable().optional(),
  grace_period_expires_date: z.string().nullable().optional(),
  refunded_at: z.string().nullable().optional(),
});

const rcEntitlementSchema = z.object({
  expires_date: z.string().nullable().optional(),
  purchase_date: z.string().nullable().optional(),
  product_identifier: z.string().optional(),
  is_sandbox: z.boolean().optional(),
  store: z.string().optional(),
});

const rcNonSubscriptionSchema = z.object({
  id: z.string().optional(),
  store_transaction_id: z.string().optional(),
  purchase_date: z.string().nullable().optional(),
  is_sandbox: z.boolean().optional(),
  store: z.string().optional(),
});

const rcSubscriberResponseSchema = z.object({
  subscriber: z.object({
    entitlements: z.record(z.string(), rcEntitlementSchema).optional().default({}),
    subscriptions: z.record(z.string(), rcSubscriptionSchema).optional().default({}),
    non_subscriptions: z.record(z.string(), z.array(rcNonSubscriptionSchema)).optional().default({}),
  }),
});

export type RcSubscriber = z.infer<typeof rcSubscriberResponseSchema>['subscriber'];

export interface EntitlementProjection {
  plan: PlanTier;
  status: BillingStatus;
  store: BillingStore | null;
  storefront: StorefrontCode | null;
  periodStart: string | null;
  periodEnd: string | null;
  willRenew: boolean;
  isPro: boolean;
  proExpiresAt: string | null;
}

export const COMPANION_PLUS_ENTITLEMENT = 'companion_plus';

export function mapStore(raw: string | undefined): BillingStore | null {
  if (raw === 'app_store' || raw === 'APP_STORE') return 'app_store';
  if (raw === 'play_store' || raw === 'PLAY_STORE') return 'play_store';
  return null;
}

export function projectEntitlement(
  subscriber: RcSubscriber,
  options: { allowSandbox: boolean; now?: Date },
): EntitlementProjection {
  const nowMs = (options.now ?? new Date()).getTime();
  const ent = subscriber.entitlements[COMPANION_PLUS_ENTITLEMENT];
  if (!ent) {
    return {
      plan: 'free',
      status: 'none',
      store: null,
      storefront: null,
      periodStart: null,
      periodEnd: null,
      willRenew: false,
      isPro: false,
      proExpiresAt: null,
    };
  }
  const sub = ent.product_identifier ? subscriber.subscriptions[ent.product_identifier] : undefined;
  const isSandbox = ent.is_sandbox === true || sub?.is_sandbox === true;
  if (isSandbox && !options.allowSandbox) {
    return {
      plan: 'free',
      status: 'none',
      store: null,
      storefront: null,
      periodStart: null,
      periodEnd: null,
      willRenew: false,
      isPro: false,
      proExpiresAt: null,
    };
  }
  const store = mapStore(sub?.store ?? ent.store);
  if (!store) {
    return {
      plan: 'free',
      status: 'none',
      store: null,
      storefront: null,
      periodStart: null,
      periodEnd: null,
      willRenew: false,
      isPro: false,
      proExpiresAt: null,
    };
  }

  const storefront = normalizePlusStorefront(sub?.country_code ?? sub?.price?.currency);
  const periodStart = sub?.purchase_date ?? ent.purchase_date ?? null;
  const expiresDate = sub?.expires_date ?? ent.expires_date ?? null;
  const expiresMs = parseDbTimestampMs(expiresDate);
  const graceDate = sub?.grace_period_expires_date ?? null;
  const graceMs = parseDbTimestampMs(graceDate);
  const refundedMs = parseDbTimestampMs(sub?.refunded_at);
  const purchaseMs = parseDbTimestampMs(periodStart);

  if (refundedMs !== null && (purchaseMs === null || refundedMs >= purchaseMs || expiresMs === null || expiresMs <= nowMs)) {
    return {
      plan: 'free',
      status: 'refunded',
      store,
      storefront,
      periodStart,
      periodEnd: expiresDate,
      willRenew: false,
      isPro: false,
      proExpiresAt: sub?.refunded_at ?? expiresDate,
    };
  }

  if (graceMs !== null && graceMs > nowMs) {
    return {
      plan: 'plus',
      status: 'grace',
      store,
      storefront,
      periodStart,
      periodEnd: expiresDate ?? graceDate,
      willRenew: !sub?.unsubscribe_detected_at,
      isPro: true,
      proExpiresAt: graceDate,
    };
  }

  if (sub?.billing_issues_detected_at && (expiresMs === null || expiresMs <= nowMs)) {
    return {
      plan: 'free',
      status: 'billing_retry',
      store,
      storefront,
      periodStart,
      periodEnd: expiresDate,
      willRenew: false,
      isPro: false,
      proExpiresAt: expiresDate,
    };
  }

  if (expiresMs !== null && expiresMs > nowMs) {
    const canceled = Boolean(sub?.unsubscribe_detected_at);
    return {
      plan: 'plus',
      status: canceled ? 'canceled' : 'active',
      store,
      storefront,
      periodStart,
      periodEnd: expiresDate,
      willRenew: !canceled,
      isPro: true,
      proExpiresAt: expiresDate,
    };
  }

  return {
    plan: 'free',
    status: expiresDate ? 'expired' : 'none',
    store,
    storefront,
    periodStart,
    periodEnd: expiresDate,
    willRenew: false,
    isPro: false,
    proExpiresAt: expiresDate,
  };
}

export async function fetchRevenueCatSubscriber(env: Env, uid: string): Promise<RcSubscriber> {
  const apiKey = env.REVENUECAT_SECRET_API_KEY?.trim();
  if (!apiKey) throw new BillingConfigError('RevenueCat secret API key missing');
  const url = `https://api.revenuecat.com/v1/subscribers/${encodeURIComponent(uid)}`;
  let res: Response;
  try {
    res = await fetch(url, {
      method: 'GET',
      headers: {
        Authorization: `Bearer ${apiKey}`,
        Accept: 'application/json',
      },
      redirect: 'manual',
      signal: AbortSignal.timeout(6000),
    });
  } catch {
    throw new BillingProviderOutageError('RevenueCat request failed');
  }
  if (res.status === 404) {
    return { entitlements: {}, subscriptions: {}, non_subscriptions: {} };
  }
  if (!res.ok) {
    throw new BillingProviderOutageError(`RevenueCat HTTP ${res.status}`);
  }
  let json: unknown;
  try {
    json = await res.json();
  } catch {
    throw new BillingProviderOutageError('Invalid RevenueCat response');
  }
  const parsed = rcSubscriberResponseSchema.safeParse(json);
  if (!parsed.success) {
    throw new BillingProviderOutageError('Unexpected RevenueCat payload');
  }
  return parsed.data.subscriber;
}

export async function isAccountDeleted(db: D1Database, uid: string): Promise<boolean> {
  const row = await db.prepare('SELECT 1 AS ok FROM deleted_accounts WHERE user_id=?').bind(uid).first();
  return row !== null;
}

export async function persistBillingProjection(
  db: D1Database,
  uid: string,
  projection: EntitlementProjection,
  eventTimestampMs?: number,
  options?: { verifiedStorefront?: StorefrontCode | null; fallbackStorefront?: StorefrontCode | null },
): Promise<{ deleted: boolean }> {
  if (await isAccountDeleted(db, uid)) {
    return { deleted: true };
  }
  const existingUser = await db
    .prepare('SELECT billing_plan, billing_status, is_pro, pro_expires_at FROM users WHERE id=?')
    .bind(uid)
    .first<Pick<UserQuotaRow, 'billing_plan' | 'billing_status' | 'is_pro' | 'pro_expires_at'>>();
  const wasPlus = existingUser ? isVerifiedPlus(existingUser) : false;
  const shouldResetPlusAnchor = !projection.isPro || !wasPlus;
  const hasCreditBalances = shouldResetPlusAnchor
    ? (await db.prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name='credit_balances'").first()) !== null
    : false;
  const verifiedStorefront = projection.storefront ?? options?.verifiedStorefront ?? null;
  const fallbackStorefront = options?.fallbackStorefront ?? null;
  const statements: D1PreparedStatement[] = [
    db.prepare('INSERT INTO users(id) VALUES (?) ON CONFLICT(id) DO NOTHING').bind(uid),
    db
      .prepare(
        `UPDATE users
         SET billing_plan = ?2,
             billing_status = ?3,
             billing_store = COALESCE(?4, billing_store),
             billing_storefront = COALESCE(?10, billing_storefront, ?11),
             billing_period_start = ?5,
             billing_period_end = ?6,
             will_renew = ?7,
             last_billing_sync_at = datetime('now'),
             last_billing_event_ms = CASE
               WHEN ?8 IS NULL THEN last_billing_event_ms
               ELSE MAX(COALESCE(last_billing_event_ms, 0), ?8)
             END,
             is_pro = CASE
               WHEN ?2 = 'plus' AND ?3 IN ('active', 'canceled', 'grace') THEN 1
               ELSE 0
             END,
             pro_expires_at = ?9,
             updated_at = datetime('now')
         WHERE id = ?1`,
      )
      .bind(
        uid,
        projection.plan,
        projection.status,
        projection.store,
        projection.periodStart,
        projection.periodEnd,
        projection.willRenew ? 1 : 0,
        eventTimestampMs ?? null,
        projection.proExpiresAt,
        verifiedStorefront,
        fallbackStorefront,
      ),
  ];
  if (hasCreditBalances) {
    statements.push(
      db
        .prepare(
          `UPDATE credit_balances
           SET plus_anchor_at = NULL, updated_at = datetime('now')
           WHERE user_id = ?1 AND plus_anchor_at IS NOT NULL`,
        )
        .bind(uid),
    );
  }
  await db.batch(statements);
  return { deleted: false };
}

export async function syncCreditPacksForUser(
  env: Env,
  uid: string,
  user: Pick<UserQuotaRow, 'billing_plan' | 'billing_status' | 'is_pro' | 'pro_expires_at'>,
  now = new Date(),
): Promise<{ grantedCount: number }> {
  if (await isAccountDeleted(env.DB, uid)) {
    return { grantedCount: 0 };
  }
  const subscriber = await fetchRevenueCatSubscriber(env, uid);
  const config = readServerConfig(env);
  const allowSandbox = env.ALLOW_SANDBOX_PURCHASES === 'true';
  const hasEntitlement = subscriber.entitlements[COMPANION_PLUS_ENTITLEMENT] !== undefined;
  const isPlusNow = hasEntitlement
    ? projectEntitlement(subscriber, { allowSandbox, now }).isPro
    : isVerifiedPlus(user, now);

  let grantedCount = 0;
  for (const [productId, entries] of Object.entries(subscriber.non_subscriptions)) {
    const pack = resolvePackForProduct(config, productId, isPlusNow);
    if (!pack) continue;
    for (const entry of entries) {
      if (entry.is_sandbox === true && !allowSandbox) continue;
      const txId = (entry.store_transaction_id ?? entry.id ?? '').trim();
      if (!txId) continue;
      const res = await grantPackPurchaseAtomic(
        env.DB,
        uid,
        txId,
        pack.productId,
        pack.credits,
        pack.planAtPurchase,
      );
      if (res.granted) grantedCount++;
    }
  }
  return { grantedCount };
}

export async function reconcileUidWithRevenueCat(
  env: Env,
  uid: string,
  eventTimestampMs?: number,
  storefrontOptions?: { verifiedStorefront?: StorefrontCode | null; fallbackStorefront?: StorefrontCode | null },
): Promise<{ projection: EntitlementProjection; deleted: boolean }> {
  if (await isAccountDeleted(env.DB, uid)) {
    return {
      projection: {
        plan: 'free',
        status: 'none',
        store: null,
        storefront: null,
        periodStart: null,
        periodEnd: null,
        willRenew: false,
        isPro: false,
        proExpiresAt: null,
      },
      deleted: true,
    };
  }
  const subscriber = await fetchRevenueCatSubscriber(env, uid);
  const projection = projectEntitlement(subscriber, {
    allowSandbox: env.ALLOW_SANDBOX_PURCHASES === 'true',
  });
  const persisted = await persistBillingProjection(env.DB, uid, projection, eventTimestampMs, storefrontOptions);
  return { projection, deleted: persisted.deleted };
}

export function constantTimeEqual(a: string, b: string): boolean {
  const enc = new TextEncoder();
  const ab = enc.encode(a);
  const bb = enc.encode(b);
  const maxLen = Math.max(ab.length, bb.length);
  let diff = ab.length ^ bb.length;
  for (let i = 0; i < maxLen; i++) {
    diff |= (ab[i] ?? 0) ^ (bb[i] ?? 0);
  }
  return diff === 0;
}

export function verifyWebhookAuthorization(header: string | undefined, secret: string | undefined): 'ok' | 'unconfigured' | 'unauthorized' {
  const expected = secret?.trim();
  if (!expected) return 'unconfigured';
  const provided = header?.trim() ?? '';
  if (!provided) return 'unauthorized';
  if (constantTimeEqual(provided, expected) || constantTimeEqual(provided, `Bearer ${expected}`)) {
    return 'ok';
  }
  return 'unauthorized';
}

const webhookSchema = z.object({
  api_version: z.string().optional(),
  event: z.object({
    id: z.string().min(1).max(200),
    type: z.string().min(1).max(64),
    event_timestamp_ms: z.number().int().nonnegative(),
    environment: z.enum(['PRODUCTION', 'SANDBOX']).optional(),
    app_user_id: z.string().max(256).optional().nullable(),
    original_app_user_id: z.string().max(256).optional().nullable(),
    aliases: z.array(z.string().max(256)).optional(),
    transferred_from: z.array(z.string().max(256)).optional(),
    transferred_to: z.array(z.string().max(256)).optional(),
    entitlement_ids: z.array(z.string()).nullable().optional(),
    store: z.string().optional().nullable(),
    country_code: z.string().max(8).optional().nullable(),
    currency: z.string().max(8).optional().nullable(),
    price: z.number().optional().nullable(),
    price_in_purchased_currency: z.number().optional().nullable(),
    takehome_percentage: z.number().optional().nullable(),
    cancel_reason: z.string().optional().nullable(),
    product_id: z.string().max(128).optional().nullable(),
    transaction_id: z.string().max(256).optional().nullable(),
    original_transaction_id: z.string().max(256).optional().nullable(),
  }),
});

function nonAnonymousUids(candidates: Array<string | null | undefined>): string[] {
  const seen = new Set<string>();
  for (const raw of candidates) {
    const trimmed = raw?.trim();
    if (!trimmed || trimmed.startsWith('$RCAnonymousID:')) continue;
    seen.add(trimmed);
  }
  return [...seen];
}

export async function processRevenueCatWebhook(
  env: Env,
  rawBody: unknown,
): Promise<{ status: number; body: Record<string, unknown> }> {
  const parsed = webhookSchema.safeParse(rawBody);
  if (!parsed.success) {
    return { status: 400, body: { error: 'Invalid webhook payload' } };
  }
  const event = parsed.data.event;
  const db = env.DB;

  const existing = await db
    .prepare('SELECT event_id FROM billing_events WHERE event_id=?')
    .bind(event.id)
    .first();
  if (existing) {
    return { status: 200, body: { ok: true, deduplicated: true } };
  }

  const allowSandbox = env.ALLOW_SANDBOX_PURCHASES === 'true';
  if (event.environment === 'SANDBOX' && !allowSandbox) {
    await db
      .prepare(
        'INSERT INTO billing_events(event_id, user_id, event_type, event_timestamp_ms, store, environment) VALUES (?, ?, ?, ?, ?, ?)',
      )
      .bind(
        event.id,
        event.app_user_id ?? null,
        event.type,
        event.event_timestamp_ms,
        event.store ?? null,
        event.environment,
      )
      .run();
    return { status: 200, body: { ok: true, ignored: 'sandbox' } };
  }

  const uids =
    event.type === 'TRANSFER'
      ? nonAnonymousUids([...(event.transferred_from ?? []), ...(event.transferred_to ?? [])])
      : nonAnonymousUids([event.app_user_id, event.original_app_user_id, ...(event.aliases ?? [])]);

  const config = readServerConfig(env);
  const webhookStorefront =
    normalizePlusStorefront(event.country_code) ?? normalizePlusStorefront(event.currency);

  const isPackProduct = Boolean(
    event.product_id && resolvePackForProduct(config, event.product_id, false),
  );
  const isPackPurchase = event.type === 'NON_RENEWING_PURCHASE' && isPackProduct;
  const isPackRefund =
    isPackProduct &&
    (event.type === 'REFUND' ||
      (event.type === 'CANCELLATION' && event.cancel_reason === 'CUSTOMER_SUPPORT'));

  let reconciledCount = 0;
  let ignoredStale = 0;
  let ignoredDeleted = 0;
  let packGranted = 0;
  let packRevoked = 0;

  if (isPackPurchase) {
    const txId = (event.transaction_id ?? event.original_transaction_id ?? '').trim();
    for (const uid of uids) {
      if (await isAccountDeleted(db, uid)) {
        ignoredDeleted++;
        continue;
      }
      if (!txId) continue;
      const userRow = await db
        .prepare('SELECT billing_plan, billing_status, is_pro, pro_expires_at FROM users WHERE id=?')
        .bind(uid)
        .first<Pick<UserQuotaRow, 'billing_plan' | 'billing_status' | 'is_pro' | 'pro_expires_at'>>();
      const isPlusNow = userRow ? isVerifiedPlus(userRow) : false;
      const pack = resolvePackForProduct(config, event.product_id, isPlusNow);
      if (!pack) continue;
      const grantRes = await grantPackPurchaseAtomic(
        db,
        uid,
        txId,
        pack.productId,
        pack.credits,
        pack.planAtPurchase,
      );
      if (grantRes.granted) packGranted++;
      break;
    }
  } else if (isPackRefund) {
    const txId = (event.transaction_id ?? event.original_transaction_id ?? '').trim();
    if (txId) {
      const revokeRes = await revokePackGrantAtomic(db, txId);
      if (revokeRes.revoked) packRevoked++;
    }
  } else {
    for (const uid of uids) {
      if (await isAccountDeleted(db, uid)) {
        ignoredDeleted++;
        continue;
      }
      const current = await db
        .prepare('SELECT last_billing_event_ms FROM users WHERE id=?')
        .bind(uid)
        .first<{ last_billing_event_ms: number | null }>();
      if (
        current?.last_billing_event_ms !== null &&
        current?.last_billing_event_ms !== undefined &&
        event.event_timestamp_ms < current.last_billing_event_ms
      ) {
        ignoredStale++;
        continue;
      }
      await reconcileUidWithRevenueCat(env, uid, event.event_timestamp_ms, {
        verifiedStorefront: webhookStorefront,
      });
      reconciledCount++;
    }
  }

  // Record content-free commercial telemetry for proceeds, refunds, and conversion.
  const pricePhase = pricePhaseFromEnv(env);
  const priceUsd = typeof event.price === 'number' && Number.isFinite(event.price) ? event.price : 0;
  const takehome =
    typeof event.takehome_percentage === 'number' && Number.isFinite(event.takehome_percentage)
      ? event.takehome_percentage
      : 0.85;
  const purchasedAmount =
    typeof event.price_in_purchased_currency === 'number' && Number.isFinite(event.price_in_purchased_currency)
      ? event.price_in_purchased_currency
      : 0;
  const isRefundEvent =
    event.type === 'REFUND' ||
    (event.type === 'CANCELLATION' && event.cancel_reason === 'CUSTOMER_SUPPORT') ||
    priceUsd < 0;

  if (reconciledCount > 0) {
    if (event.type === 'INITIAL_PURCHASE') {
      await recordTelemetry(db, {
        eventType: 'paid_conversion',
        tier: 'plus',
        storefront: event.country_code,
        platform: event.store,
        pricePhase,
        currency: event.currency,
        amountMicros: Math.round(Math.abs(purchasedAmount) * 1_000_000),
        proceedsUsdMicros: Math.round(Math.abs(priceUsd) * takehome * 1_000_000),
      });
    }
    if (isRefundEvent) {
      await recordTelemetry(db, {
        eventType: 'subscription_refund',
        tier: 'plus',
        storefront: event.country_code,
        platform: event.store,
        pricePhase,
        currency: event.currency,
        amountMicros: Math.round(Math.abs(purchasedAmount) * 1_000_000),
        proceedsUsdMicros: Math.round(Math.abs(priceUsd) * takehome * 1_000_000),
      });
    } else if (event.type === 'INITIAL_PURCHASE' || event.type === 'RENEWAL') {
      await recordTelemetry(db, {
        eventType: 'subscription_proceeds',
        tier: 'plus',
        storefront: event.country_code,
        platform: event.store,
        pricePhase,
        currency: event.currency,
        amountMicros: Math.round(Math.abs(purchasedAmount) * 1_000_000),
        proceedsUsdMicros: Math.round(Math.abs(priceUsd) * takehome * 1_000_000),
      });
    }
  }

  await db
    .prepare(
      'INSERT INTO billing_events(event_id, user_id, event_type, event_timestamp_ms, store, environment) VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(event_id) DO NOTHING',
    )
    .bind(
      event.id,
      uids[0] ?? null,
      event.type,
      event.event_timestamp_ms,
      event.store ?? null,
      event.environment ?? null,
    )
    .run();

  return {
    status: 200,
    body: {
      ok: true,
      reconciledCount,
      ...(packGranted > 0 ? { packGranted } : {}),
      ...(packRevoked > 0 ? { packRevoked } : {}),
      ...(ignoredStale > 0 ? { ignoredStale } : {}),
      ...(ignoredDeleted > 0 ? { ignoredDeleted } : {}),
    },
  };
}

export async function reconcilePendingSubscriptions(env: Env, limit = 50): Promise<number> {
  if (!env.REVENUECAT_SECRET_API_KEY?.trim()) return 0;
  const { results } = await env.DB.prepare(
    `SELECT id FROM users
     WHERE billing_plan = 'plus'
       AND (
         (pro_expires_at IS NOT NULL AND datetime(pro_expires_at) <= datetime('now', '+6 hours'))
         OR last_billing_sync_at IS NULL
         OR datetime(last_billing_sync_at) <= datetime('now', '-12 hours')
       )
     ORDER BY COALESCE(pro_expires_at, '9999-12-31') ASC
     LIMIT ?`,
  )
    .bind(limit)
    .all<{ id: string }>();

  let reconciled = 0;
  for (const row of results) {
    try {
      await reconcileUidWithRevenueCat(env, row.id);
      reconciled++;
    } catch (err) {
      // Preserve verified access during a RevenueCat outage; retry on the next scheduled tick.
      if (err instanceof BillingProviderOutageError) break;
    }
  }
  return reconciled;
}
