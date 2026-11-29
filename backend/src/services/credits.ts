import {
  isVerifiedPlus,
  parseDbTimestampMs,
  resolveQuotaWindow,
  type PlanTier,
  type QuotaWindow,
  type ServerBillingConfig,
  type UserQuotaRow,
} from './quota';

const WEEK_MS = 7 * 86_400_000;

export interface CreditBalanceSnapshot {
  totalAvailable: number;
  planRemaining: number;
  planLimit: number;
  dailyCapRemaining: number | null;
  dailyCapLimit: number | null;
  bonusRemaining: number;
  planResetAt: string;
  dailyCapResetAt: string | null;
}

export interface CreditUsageSnapshot {
  plan: PlanTier;
  isPro: boolean;
  remainingText: number;
  remainingMedia: number;
  dailyTextRemaining: number;
  dailyTextLimit: number;
  monthlyTextRemaining: number;
  monthlyTextLimit: number;
  dailyMediaRemaining: number;
  dailyMediaLimit: number;
  monthlyMediaRemaining: number;
  monthlyMediaLimit: number;
  dailyResetAt: string;
  monthlyResetAt: string;
  credits: CreditBalanceSnapshot;
}

export type CreditLimitKind = 'daily' | 'weekly' | 'daily_cap';

export type CreditSpendResult =
  | { allowed: true; credits: CreditBalanceSnapshot }
  | { allowed: false; limitKind: CreditLimitKind; resetAt: string; credits: CreditBalanceSnapshot };

interface ResolvedCreditPeriod {
  plan: PlanTier;
  window: QuotaWindow;
  bonusCredits: number;
  planLimit: number;
  dailyCapLimit: number | null;
  dayPeriodKey: string;
  weekPrefix: string | null;
  planResetAt: string;
  dailyCapResetAt: string | null;
}

function buildSnapshotFromTotals(
  period: Pick<ResolvedCreditPeriod, 'plan' | 'planLimit' | 'dailyCapLimit' | 'planResetAt' | 'dailyCapResetAt'>,
  bonusCredits: number,
  planPeriodSpent: number,
  planDaySpent: number,
): CreditBalanceSnapshot {
  const planRemaining = Math.max(0, period.planLimit - planPeriodSpent);
  const dailyCapRemaining =
    period.dailyCapLimit === null ? null : Math.max(0, period.dailyCapLimit - planDaySpent);
  const usablePlan =
    dailyCapRemaining === null ? planRemaining : Math.min(planRemaining, dailyCapRemaining);
  return {
    totalAvailable: usablePlan + bonusCredits,
    planRemaining,
    planLimit: period.planLimit,
    dailyCapRemaining,
    dailyCapLimit: period.dailyCapLimit,
    bonusRemaining: bonusCredits,
    planResetAt: period.planResetAt,
    dailyCapResetAt: period.dailyCapResetAt,
  };
}

/**
 * Ensures `credit_balances` exists for `user.id`, manages `plus_anchor_at` initialization
 * and lapse clearing, and computes the active Free day or Plus 7-day anchor period.
 */
async function resolveCreditPeriod(
  db: D1Database,
  user: UserQuotaRow,
  config: ServerBillingConfig,
  now = new Date(),
  existingWindow?: QuotaWindow,
): Promise<ResolvedCreditPeriod> {
  const window = existingWindow ?? resolveQuotaWindow(user, config, now);
  const plus = isVerifiedPlus(user, now);
  const plan: PlanTier = plus ? 'plus' : 'free';
  const nowIso = now.toISOString();

  if (plus) {
    const [, balanceRow] = await db.batch([
      db.prepare('INSERT INTO users(id) VALUES (?) ON CONFLICT(id) DO NOTHING').bind(user.id),
      db
        .prepare(
          `INSERT INTO credit_balances(user_id, bonus_credits, plus_anchor_at, updated_at)
           VALUES (?1, 0, ?2, datetime('now'))
           ON CONFLICT(user_id) DO UPDATE SET
             plus_anchor_at = COALESCE(credit_balances.plus_anchor_at, ?2),
             updated_at = CASE
               WHEN credit_balances.plus_anchor_at IS NULL THEN datetime('now')
               ELSE credit_balances.updated_at
             END
           RETURNING bonus_credits, plus_anchor_at`,
        )
        .bind(user.id, nowIso),
    ]);
    const row = balanceRow.results[0] as { bonus_credits: number; plus_anchor_at: string | null } | undefined;
    const anchorMs = parseDbTimestampMs(row?.plus_anchor_at) ?? now.getTime();
    const elapsedMs = Math.max(0, now.getTime() - anchorMs);
    const weekNumber = Math.floor(elapsedMs / WEEK_MS);
    const weekPrefix = `plus:${anchorMs}:w${weekNumber}:`;
    return {
      plan,
      window,
      bonusCredits: row?.bonus_credits ?? 0,
      planLimit: config.credits.plusWeeklyCredits,
      dailyCapLimit: config.credits.plusDailyCap,
      dayPeriodKey: `${weekPrefix}${window.dayDate}`,
      weekPrefix,
      planResetAt: new Date(anchorMs + (weekNumber + 1) * WEEK_MS).toISOString(),
      dailyCapResetAt: window.dayResetAt,
    };
  }

  const [, , , balanceResult] = await db.batch([
    db.prepare('INSERT INTO users(id) VALUES (?) ON CONFLICT(id) DO NOTHING').bind(user.id),
    db
      .prepare(
        `INSERT INTO credit_balances(user_id, bonus_credits, plus_anchor_at, updated_at)
         VALUES (?1, 0, NULL, datetime('now'))
         ON CONFLICT(user_id) DO NOTHING`,
      )
      .bind(user.id),
    db
      .prepare(
        `UPDATE credit_balances
         SET plus_anchor_at = NULL, updated_at = datetime('now')
         WHERE user_id = ?1 AND plus_anchor_at IS NOT NULL`,
      )
      .bind(user.id),
    db.prepare('SELECT bonus_credits FROM credit_balances WHERE user_id = ?1').bind(user.id),
  ]);
  const bonusRow = balanceResult.results[0] as { bonus_credits: number } | undefined;
  return {
    plan,
    window,
    bonusCredits: bonusRow?.bonus_credits ?? 0,
    planLimit: config.credits.freeDailyCredits,
    dailyCapLimit: null,
    dayPeriodKey: `free:${window.dayDate}`,
    weekPrefix: null,
    planResetAt: window.dayResetAt,
    dailyCapResetAt: null,
  };
}

/**
 * Reads the current credit balance breakdown for Free or verified Plus users.
 */
export async function readCredits(
  db: D1Database,
  user: UserQuotaRow,
  config: ServerBillingConfig,
  now = new Date(),
  existingWindow?: QuotaWindow,
): Promise<CreditBalanceSnapshot> {
  const period = await resolveCreditPeriod(db, user, config, now, existingWindow);

  if (period.plan === 'plus' && period.weekPrefix !== null) {
    const [weekRes, dayRes, bonusRes] = await db.batch([
      db
        .prepare(
          `SELECT COALESCE(SUM(CASE WHEN kind='spend' THEN amount WHEN kind='refund' THEN -amount ELSE 0 END), 0) AS spent
           FROM credit_ledger
           WHERE user_id = ?1 AND bucket = 'plan' AND period_key LIKE ?2`,
        )
        .bind(user.id, `${period.weekPrefix}%`),
      db
        .prepare(
          `SELECT COALESCE(SUM(CASE WHEN kind='spend' THEN amount WHEN kind='refund' THEN -amount ELSE 0 END), 0) AS spent
           FROM credit_ledger
           WHERE user_id = ?1 AND bucket = 'plan' AND period_key = ?2`,
        )
        .bind(user.id, period.dayPeriodKey),
      db.prepare('SELECT bonus_credits FROM credit_balances WHERE user_id = ?1').bind(user.id),
    ]);
    const weekSpent = (weekRes.results[0] as { spent: number } | undefined)?.spent ?? 0;
    const daySpent = (dayRes.results[0] as { spent: number } | undefined)?.spent ?? 0;
    const bonus = (bonusRes.results[0] as { bonus_credits: number } | undefined)?.bonus_credits ?? period.bonusCredits;
    return buildSnapshotFromTotals(period, bonus, weekSpent, daySpent);
  }

  const [dayRes, bonusRes] = await db.batch([
    db
      .prepare(
        `SELECT COALESCE(SUM(CASE WHEN kind='spend' THEN amount WHEN kind='refund' THEN -amount ELSE 0 END), 0) AS spent
         FROM credit_ledger
         WHERE user_id = ?1 AND bucket = 'plan' AND period_key = ?2`,
      )
      .bind(user.id, period.dayPeriodKey),
    db.prepare('SELECT bonus_credits FROM credit_balances WHERE user_id = ?1').bind(user.id),
  ]);
  const daySpent = (dayRes.results[0] as { spent: number } | undefined)?.spent ?? 0;
  const bonus = (bonusRes.results[0] as { bonus_credits: number } | undefined)?.bonus_credits ?? period.bonusCredits;
  return buildSnapshotFromTotals(period, bonus, daySpent, daySpent);
}

/**
 * Builds the `usage` object when `CREDITS_ENABLED` is `"true"`, preserving legacy 1.0 fields.
 */
export function buildCreditUsageSnapshot(
  window: QuotaWindow,
  credits: CreditBalanceSnapshot,
  config: ServerBillingConfig,
): CreditUsageSnapshot {
  const textRemaining = Math.floor(credits.totalAvailable / config.credits.costText);
  const mediaRemaining = Math.floor(credits.totalAvailable / config.credits.costMedia);
  const dailyCreditLimit =
    window.plan === 'plus' ? config.credits.plusDailyCap : config.credits.freeDailyCredits;
  const planCreditLimit =
    window.plan === 'plus' ? config.credits.plusWeeklyCredits : config.credits.freeDailyCredits;
  return {
    plan: window.plan,
    isPro: window.plan === 'plus',
    remainingText: textRemaining,
    remainingMedia: mediaRemaining,
    dailyTextRemaining: textRemaining,
    dailyTextLimit: dailyCreditLimit,
    monthlyTextRemaining: textRemaining,
    monthlyTextLimit: planCreditLimit,
    dailyMediaRemaining: mediaRemaining,
    dailyMediaLimit: dailyCreditLimit,
    monthlyMediaRemaining: mediaRemaining,
    monthlyMediaLimit: planCreditLimit,
    dailyResetAt: credits.dailyCapResetAt ?? credits.planResetAt,
    monthlyResetAt: credits.planResetAt,
    credits,
  };
}

/**
 * Atomically spends `cost` credits (plan bucket first respecting Plus daily cap, then bonus bucket)
 * in a single D1 batch transaction so parallel requests cannot overspend.
 */
export async function spendCreditsAtomic(
  db: D1Database,
  user: UserQuotaRow,
  window: QuotaWindow,
  config: ServerBillingConfig,
  cost: number,
  requestId: string,
  now = new Date(),
): Promise<CreditSpendResult> {
  const period = await resolveCreditPeriod(db, user, config, now, window);
  const updateUserWindowStmt = db
    .prepare(
      `UPDATE users SET active_quota_tz=?2, active_day_date=?3, active_day_reset_at=?4
       WHERE id=?1`,
    )
    .bind(user.id, window.dayTz, window.dayDate, window.dayResetAt);

  if (period.plan === 'plus' && period.weekPrefix !== null && period.dailyCapLimit !== null) {
    const weekLike = `${period.weekPrefix}%`;
    const usablePlanSql = `MIN(
      MAX(0, ?3 - COALESCE((SELECT SUM(CASE WHEN kind='spend' THEN amount WHEN kind='refund' THEN -amount ELSE 0 END) FROM credit_ledger WHERE user_id=?1 AND bucket='plan' AND period_key LIKE ?6), 0)),
      MAX(0, ?7 - COALESCE((SELECT SUM(CASE WHEN kind='spend' THEN amount WHEN kind='refund' THEN -amount ELSE 0 END) FROM credit_ledger WHERE user_id=?1 AND bucket='plan' AND period_key=?4), 0))
    )`;
    const [, , , , bonusRes, weekRes, dayRes, spentRes] = await db.batch([
      updateUserWindowStmt,
      db
        .prepare(
          `INSERT INTO credit_ledger(user_id, kind, amount, bucket, period_key, request_id, created_at)
           SELECT ?1, 'spend', MIN(?2, ${usablePlanSql}), 'plan', ?4, ?5, datetime('now')
           WHERE (${usablePlanSql} + (SELECT bonus_credits FROM credit_balances WHERE user_id=?1)) >= ?2
             AND MIN(?2, ${usablePlanSql}) > 0`,
        )
        .bind(user.id, cost, period.planLimit, period.dayPeriodKey, requestId, weekLike, period.dailyCapLimit),
      db
        .prepare(
          `INSERT INTO credit_ledger(user_id, kind, amount, bucket, period_key, request_id, created_at)
           SELECT ?1, 'spend',
             ?2 - COALESCE((SELECT SUM(amount) FROM credit_ledger WHERE user_id=?1 AND request_id=?3 AND kind='spend' AND bucket='plan'), 0),
             'bonus', NULL, ?3, datetime('now')
           WHERE (?2 - COALESCE((SELECT SUM(amount) FROM credit_ledger WHERE user_id=?1 AND request_id=?3 AND kind='spend' AND bucket='plan'), 0)) > 0
             AND (SELECT bonus_credits FROM credit_balances WHERE user_id=?1) >= (?2 - COALESCE((SELECT SUM(amount) FROM credit_ledger WHERE user_id=?1 AND request_id=?3 AND kind='spend' AND bucket='plan'), 0))`,
        )
        .bind(user.id, cost, requestId),
      db
        .prepare(
          `UPDATE credit_balances
           SET bonus_credits = bonus_credits - COALESCE((SELECT SUM(amount) FROM credit_ledger WHERE user_id=?1 AND request_id=?2 AND kind='spend' AND bucket='bonus'), 0),
               updated_at = datetime('now')
           WHERE user_id = ?1
             AND EXISTS (SELECT 1 FROM credit_ledger WHERE user_id=?1 AND request_id=?2 AND kind='spend' AND bucket='bonus')`,
        )
        .bind(user.id, requestId),
      db.prepare('SELECT bonus_credits FROM credit_balances WHERE user_id = ?1').bind(user.id),
      db
        .prepare(
          `SELECT COALESCE(SUM(CASE WHEN kind='spend' THEN amount WHEN kind='refund' THEN -amount ELSE 0 END), 0) AS spent
           FROM credit_ledger
           WHERE user_id = ?1 AND bucket = 'plan' AND period_key LIKE ?2`,
        )
        .bind(user.id, weekLike),
      db
        .prepare(
          `SELECT COALESCE(SUM(CASE WHEN kind='spend' THEN amount WHEN kind='refund' THEN -amount ELSE 0 END), 0) AS spent
           FROM credit_ledger
           WHERE user_id = ?1 AND bucket = 'plan' AND period_key = ?2`,
        )
        .bind(user.id, period.dayPeriodKey),
      db
        .prepare(
          `SELECT COALESCE(SUM(amount), 0) AS spent
           FROM credit_ledger
           WHERE user_id = ?1 AND request_id = ?2 AND kind = 'spend'`,
        )
        .bind(user.id, requestId),
    ]);

    const bonus = (bonusRes.results[0] as { bonus_credits: number } | undefined)?.bonus_credits ?? 0;
    const weekSpent = (weekRes.results[0] as { spent: number } | undefined)?.spent ?? 0;
    const daySpent = (dayRes.results[0] as { spent: number } | undefined)?.spent ?? 0;
    const spentThisReq = (spentRes.results[0] as { spent: number } | undefined)?.spent ?? 0;
    const credits = buildSnapshotFromTotals(period, bonus, weekSpent, daySpent);

    if (spentThisReq >= cost) {
      return { allowed: true, credits };
    }
    const limitKind: CreditLimitKind =
      credits.planRemaining + credits.bonusRemaining < cost ? 'weekly' : 'daily_cap';
    return {
      allowed: false,
      limitKind,
      resetAt: limitKind === 'weekly' ? period.planResetAt : (period.dailyCapResetAt ?? period.planResetAt),
      credits,
    };
  }

  const usableFreeSql = `MAX(0, ?3 - COALESCE((SELECT SUM(CASE WHEN kind='spend' THEN amount WHEN kind='refund' THEN -amount ELSE 0 END) FROM credit_ledger WHERE user_id=?1 AND bucket='plan' AND period_key=?4), 0))`;
  const [, , , , bonusRes, dayRes, spentRes] = await db.batch([
    updateUserWindowStmt,
    db
      .prepare(
        `INSERT INTO credit_ledger(user_id, kind, amount, bucket, period_key, request_id, created_at)
         SELECT ?1, 'spend', MIN(?2, ${usableFreeSql}), 'plan', ?4, ?5, datetime('now')
         WHERE (${usableFreeSql} + (SELECT bonus_credits FROM credit_balances WHERE user_id=?1)) >= ?2
           AND MIN(?2, ${usableFreeSql}) > 0`,
      )
      .bind(user.id, cost, period.planLimit, period.dayPeriodKey, requestId),
    db
      .prepare(
        `INSERT INTO credit_ledger(user_id, kind, amount, bucket, period_key, request_id, created_at)
         SELECT ?1, 'spend',
           ?2 - COALESCE((SELECT SUM(amount) FROM credit_ledger WHERE user_id=?1 AND request_id=?3 AND kind='spend' AND bucket='plan'), 0),
           'bonus', NULL, ?3, datetime('now')
         WHERE (?2 - COALESCE((SELECT SUM(amount) FROM credit_ledger WHERE user_id=?1 AND request_id=?3 AND kind='spend' AND bucket='plan'), 0)) > 0
           AND (SELECT bonus_credits FROM credit_balances WHERE user_id=?1) >= (?2 - COALESCE((SELECT SUM(amount) FROM credit_ledger WHERE user_id=?1 AND request_id=?3 AND kind='spend' AND bucket='plan'), 0))`,
      )
      .bind(user.id, cost, requestId),
    db
      .prepare(
        `UPDATE credit_balances
         SET bonus_credits = bonus_credits - COALESCE((SELECT SUM(amount) FROM credit_ledger WHERE user_id=?1 AND request_id=?2 AND kind='spend' AND bucket='bonus'), 0),
             updated_at = datetime('now')
         WHERE user_id = ?1
           AND EXISTS (SELECT 1 FROM credit_ledger WHERE user_id=?1 AND request_id=?2 AND kind='spend' AND bucket='bonus')`,
      )
      .bind(user.id, requestId),
    db.prepare('SELECT bonus_credits FROM credit_balances WHERE user_id = ?1').bind(user.id),
    db
      .prepare(
        `SELECT COALESCE(SUM(CASE WHEN kind='spend' THEN amount WHEN kind='refund' THEN -amount ELSE 0 END), 0) AS spent
         FROM credit_ledger
         WHERE user_id = ?1 AND bucket = 'plan' AND period_key = ?2`,
      )
      .bind(user.id, period.dayPeriodKey),
    db
      .prepare(
        `SELECT COALESCE(SUM(amount), 0) AS spent
         FROM credit_ledger
         WHERE user_id = ?1 AND request_id = ?2 AND kind = 'spend'`,
      )
      .bind(user.id, requestId),
  ]);

  const bonus = (bonusRes.results[0] as { bonus_credits: number } | undefined)?.bonus_credits ?? 0;
  const daySpent = (dayRes.results[0] as { spent: number } | undefined)?.spent ?? 0;
  const spentThisReq = (spentRes.results[0] as { spent: number } | undefined)?.spent ?? 0;
  const credits = buildSnapshotFromTotals(period, bonus, daySpent, daySpent);

  if (spentThisReq >= cost) {
    return { allowed: true, credits };
  }
  return {
    allowed: false,
    limitKind: 'daily',
    resetAt: period.planResetAt,
    credits,
  };
}

/**
 * Refunds exactly what `requestId` spent back to the original plan/bonus buckets (idempotent).
 */
export async function refundCreditsAtomic(
  db: D1Database,
  uid: string,
  requestId: string,
): Promise<void> {
  await db.batch([
    db
      .prepare(
        `INSERT INTO credit_ledger(user_id, kind, amount, bucket, period_key, request_id, created_at)
         SELECT user_id, 'refund', amount, 'plan', period_key, request_id, datetime('now')
         FROM credit_ledger
         WHERE user_id = ?1 AND request_id = ?2 AND kind = 'spend' AND bucket = 'plan'
           AND NOT EXISTS (
             SELECT 1 FROM credit_ledger
             WHERE user_id = ?1 AND request_id = ?2 AND kind = 'refund' AND bucket = 'plan'
           )`,
      )
      .bind(uid, requestId),
    db
      .prepare(
        `UPDATE credit_balances
         SET bonus_credits = bonus_credits + COALESCE((
               SELECT SUM(amount) FROM credit_ledger
               WHERE user_id = ?1 AND request_id = ?2 AND kind = 'spend' AND bucket = 'bonus'
             ), 0),
             updated_at = datetime('now')
         WHERE user_id = ?1
           AND EXISTS (
             SELECT 1 FROM credit_ledger
             WHERE user_id = ?1 AND request_id = ?2 AND kind = 'spend' AND bucket = 'bonus'
           )
           AND NOT EXISTS (
             SELECT 1 FROM credit_ledger
             WHERE user_id = ?1 AND request_id = ?2 AND kind = 'refund' AND bucket = 'bonus'
           )`,
      )
      .bind(uid, requestId),
    db
      .prepare(
        `INSERT INTO credit_ledger(user_id, kind, amount, bucket, period_key, request_id, created_at)
         SELECT user_id, 'refund', amount, 'bonus', NULL, request_id, datetime('now')
         FROM credit_ledger
         WHERE user_id = ?1 AND request_id = ?2 AND kind = 'spend' AND bucket = 'bonus'
           AND NOT EXISTS (
             SELECT 1 FROM credit_ledger
             WHERE user_id = ?1 AND request_id = ?2 AND kind = 'refund' AND bucket = 'bonus'
           )`,
      )
      .bind(uid, requestId),
  ]);
}

export function creditPackList(config: ServerBillingConfig) {
  return [config.credits.packs.small, config.credits.packs.large];
}

export function resolvePackForProduct(
  config: ServerBillingConfig,
  productId: string | null | undefined,
  isPlus: boolean,
): { productId: string; credits: number; planAtPurchase: PlanTier } | null {
  const id = productId?.trim();
  if (!id) return null;
  for (const pack of creditPackList(config)) {
    if (pack.productId === id) {
      return {
        productId: pack.productId,
        credits: isPlus ? pack.plusCredits : pack.freeCredits,
        planAtPurchase: isPlus ? 'plus' : 'free',
      };
    }
  }
  return null;
}

/**
 * Atomically grants a non-renewing credit pack once per `storeTransactionId`.
 */
export async function grantPackPurchaseAtomic(
  db: D1Database,
  uid: string,
  storeTransactionId: string,
  productId: string,
  credits: number,
  planAtPurchase: PlanTier,
): Promise<{ granted: boolean }> {
  const [, , , , insertRes] = await db.batch([
    db.prepare('INSERT INTO users(id) VALUES (?) ON CONFLICT(id) DO NOTHING').bind(uid),
    db
      .prepare(
        `INSERT INTO credit_balances(user_id, bonus_credits, updated_at)
         VALUES (?1, 0, datetime('now'))
         ON CONFLICT(user_id) DO NOTHING`,
      )
      .bind(uid),
    db
      .prepare(
        `UPDATE credit_balances
         SET bonus_credits = bonus_credits + ?3,
             updated_at = datetime('now')
         WHERE user_id = ?1
           AND NOT EXISTS (
             SELECT 1 FROM credit_pack_grants WHERE store_transaction_id = ?2
           )`,
      )
      .bind(uid, storeTransactionId, credits),
    db
      .prepare(
        `INSERT INTO credit_ledger(user_id, kind, amount, bucket, period_key, request_id, created_at)
         SELECT ?1, 'pack_grant', ?3, 'bonus', NULL, ?2, datetime('now')
         WHERE NOT EXISTS (
           SELECT 1 FROM credit_pack_grants WHERE store_transaction_id = ?2
         )`,
      )
      .bind(uid, storeTransactionId, credits),
    db
      .prepare(
        `INSERT INTO credit_pack_grants(store_transaction_id, user_id, product_id, credits, plan_at_purchase, revoked, created_at)
         VALUES (?1, ?2, ?3, ?4, ?5, 0, datetime('now'))
         ON CONFLICT(store_transaction_id) DO NOTHING
         RETURNING store_transaction_id`,
      )
      .bind(storeTransactionId, uid, productId, credits, planAtPurchase),
  ]);
  return { granted: insertRes.results.length > 0 };
}

/**
 * Marks a pack grant revoked and subtracts its credits from `bonus_credits` (floored at 0).
 */
export async function revokePackGrantAtomic(
  db: D1Database,
  storeTransactionId: string,
): Promise<{ revoked: boolean }> {
  const [, , updateRes] = await db.batch([
    db
      .prepare(
        `UPDATE credit_balances
         SET bonus_credits = MAX(0, bonus_credits - COALESCE((
               SELECT credits FROM credit_pack_grants WHERE store_transaction_id = ?1 AND revoked = 0
             ), 0)),
             updated_at = datetime('now')
         WHERE user_id = (
           SELECT user_id FROM credit_pack_grants WHERE store_transaction_id = ?1 AND revoked = 0
         )`,
      )
      .bind(storeTransactionId),
    db
      .prepare(
        `INSERT INTO credit_ledger(user_id, kind, amount, bucket, period_key, request_id, created_at)
         SELECT user_id, 'pack_revoke', credits, 'bonus', NULL, store_transaction_id, datetime('now')
         FROM credit_pack_grants
         WHERE store_transaction_id = ?1 AND revoked = 0`,
      )
      .bind(storeTransactionId),
    db
      .prepare(
        `UPDATE credit_pack_grants
         SET revoked = 1
         WHERE store_transaction_id = ?1 AND revoked = 0
         RETURNING store_transaction_id`,
      )
      .bind(storeTransactionId),
  ]);
  return { revoked: updateRes.results.length > 0 };
}
