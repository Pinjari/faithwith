import type { Env } from '../index';

export type PlanTier = 'free' | 'plus';
export type PricePhase = 'launch' | 'reduced';
export type StorefrontCode = 'IN' | 'US';
export type BillingStatus = 'none' | 'active' | 'canceled' | 'grace' | 'billing_retry' | 'expired' | 'refunded';
export type BillingStore = 'app_store' | 'play_store';

export interface TierLimits {
  dailyText: number;
  monthlyText: number;
  dailyMedia: number;
  monthlyMedia: number;
  activePrayers: number;
}

export interface CreditPackDefinition {
  id: 'small' | 'large';
  productId: string;
  freeCredits: number;
  plusCredits: number;
}

export interface CreditConfig {
  freeDailyCredits: number;
  plusWeeklyCredits: number;
  plusDailyCap: number;
  costText: number;
  costMedia: number;
  packs: {
    small: CreditPackDefinition;
    large: CreditPackDefinition;
  };
}

export interface ServerBillingConfig {
  sellingEnabled: boolean;
  creditsEnabled: boolean;
  pricePhase: PricePhase;
  launchPrices: { INR: number; USD: number };
  safetyScreenDailyLimit: number;
  free: TierLimits;
  plus: TierLimits;
  plusByStorefront: Record<StorefrontCode, TierLimits>;
  credits: CreditConfig;
}

export interface UserQuotaRow {
  id: string;
  timezone: string | null;
  timezone_changed_at: string | null;
  active_quota_tz: string | null;
  active_day_date: string | null;
  active_day_reset_at: string | null;
  active_month_key: string | null;
  active_month_reset_at: string | null;
  billing_plan: PlanTier;
  billing_status: BillingStatus;
  billing_store: BillingStore | null;
  billing_storefront: StorefrontCode | null;
  billing_period_start: string | null;
  billing_period_end: string | null;
  will_renew: number;
  is_pro: number;
  pro_expires_at: string | null;
  safety_suppressed_until: string | null;
  paywall_offer_seen_at: string | null;
}

export interface UsageCounters {
  dailyText: number;
  monthlyText: number;
  dailyMedia: number;
  monthlyMedia: number;
}

export interface QuotaWindow {
  plan: PlanTier;
  limits: TierLimits;
  dayTz: string;
  dayDate: string;
  dayUsageKey: string;
  dayResetAt: string;
  monthKey: string;
  monthStart: string;
  monthResetAt: string;
  windowChanged: boolean;
}

function parseIntConfig(value: string | undefined, fallback: number, name: string): number {
  if (value === undefined) return fallback;
  const trimmed = value.trim();
  if (!/^\d{1,6}$/.test(trimmed)) throw new Error(`Invalid server config ${name}`);
  return Number(trimmed);
}

function parsePositiveIntConfig(value: string | undefined, fallback: number, name: string): number {
  const parsed = parseIntConfig(value, fallback, name);
  if (parsed < 1) throw new Error(`Invalid server config ${name}`);
  return parsed;
}

function parseProductIdConfig(value: string | undefined, fallback: string, name: string): string {
  if (value === undefined) return fallback;
  const trimmed = value.trim();
  if (!trimmed || trimmed.length > 128) throw new Error(`Invalid server config ${name}`);
  return trimmed;
}

function parsePriceConfig(value: string | undefined, fallback: number, name: string): number {
  if (value === undefined) return fallback;
  const trimmed = value.trim();
  if (!/^\d{1,6}(?:\.\d{1,2})?$/.test(trimmed)) throw new Error(`Invalid server config ${name}`);
  const parsed = Number(trimmed);
  if (!Number.isFinite(parsed) || parsed <= 0) throw new Error(`Invalid server config ${name}`);
  return parsed;
}

export function normalizePlusStorefront(raw: string | null | undefined): StorefrontCode | null {
  const value = raw?.trim().toUpperCase();
  if (!value) return null;
  if (value === 'IN' || value === 'IND' || value === 'INR') return 'IN';
  if (value === 'US' || value === 'USA' || value === 'USD') return 'US';
  return null;
}

export function plusLimitsForStorefront(
  config: ServerBillingConfig,
  storefront?: StorefrontCode | null,
): TierLimits {
  if (storefront === 'IN') return config.plusByStorefront.IN;
  if (storefront === 'US') return config.plusByStorefront.US;
  return config.plus;
}

export function readServerConfig(env: Env): ServerBillingConfig {
  const phaseRaw = (env.PRICE_PHASE ?? 'launch').trim();
  if (phaseRaw !== 'launch' && phaseRaw !== 'reduced') {
    throw new Error('Invalid server config PRICE_PHASE');
  }
  const plusBase: TierLimits = {
    dailyText: parseIntConfig(env.PLUS_DAILY_TEXT_LIMIT, 25, 'PLUS_DAILY_TEXT_LIMIT'),
    monthlyText: parseIntConfig(env.PLUS_MONTHLY_TEXT_LIMIT, 500, 'PLUS_MONTHLY_TEXT_LIMIT'),
    dailyMedia: parseIntConfig(env.PLUS_DAILY_MEDIA_LIMIT, 5, 'PLUS_DAILY_MEDIA_LIMIT'),
    monthlyMedia: parseIntConfig(env.PLUS_MONTHLY_MEDIA_LIMIT, 100, 'PLUS_MONTHLY_MEDIA_LIMIT'),
    activePrayers: parseIntConfig(env.PLUS_ACTIVE_PRAYER_LIMIT, 100, 'PLUS_ACTIVE_PRAYER_LIMIT'),
  };
  return {
    sellingEnabled: env.PAYWALL_SELLING_ENABLED === 'true',
    creditsEnabled: env.CREDITS_ENABLED === 'true',
    pricePhase: phaseRaw,
    launchPrices: {
      INR: parsePriceConfig(env.LAUNCH_PRICE_INR, 499, 'LAUNCH_PRICE_INR'),
      USD: parsePriceConfig(env.LAUNCH_PRICE_USD, 15.0, 'LAUNCH_PRICE_USD'),
    },
    safetyScreenDailyLimit: parseIntConfig(env.SAFETY_SCREEN_DAILY_LIMIT, 10, 'SAFETY_SCREEN_DAILY_LIMIT'),
    free: {
      dailyText: parseIntConfig(env.FREE_DAILY_TEXT_LIMIT, 5, 'FREE_DAILY_TEXT_LIMIT'),
      monthlyText: parseIntConfig(env.FREE_MONTHLY_TEXT_LIMIT, 100, 'FREE_MONTHLY_TEXT_LIMIT'),
      dailyMedia: parseIntConfig(env.FREE_DAILY_MEDIA_LIMIT, 1, 'FREE_DAILY_MEDIA_LIMIT'),
      monthlyMedia: parseIntConfig(env.FREE_MONTHLY_MEDIA_LIMIT, 20, 'FREE_MONTHLY_MEDIA_LIMIT'),
      activePrayers: parseIntConfig(env.FREE_ACTIVE_PRAYER_LIMIT, 10, 'FREE_ACTIVE_PRAYER_LIMIT'),
    },
    plus: plusBase,
    plusByStorefront: {
      IN: {
        dailyText: parseIntConfig(env.PLUS_DAILY_TEXT_LIMIT_IN, plusBase.dailyText, 'PLUS_DAILY_TEXT_LIMIT_IN'),
        monthlyText: parseIntConfig(env.PLUS_MONTHLY_TEXT_LIMIT_IN, plusBase.monthlyText, 'PLUS_MONTHLY_TEXT_LIMIT_IN'),
        dailyMedia: parseIntConfig(env.PLUS_DAILY_MEDIA_LIMIT_IN, plusBase.dailyMedia, 'PLUS_DAILY_MEDIA_LIMIT_IN'),
        monthlyMedia: parseIntConfig(env.PLUS_MONTHLY_MEDIA_LIMIT_IN, plusBase.monthlyMedia, 'PLUS_MONTHLY_MEDIA_LIMIT_IN'),
        activePrayers: parseIntConfig(env.PLUS_ACTIVE_PRAYER_LIMIT_IN, plusBase.activePrayers, 'PLUS_ACTIVE_PRAYER_LIMIT_IN'),
      },
      US: {
        dailyText: parseIntConfig(env.PLUS_DAILY_TEXT_LIMIT_US, plusBase.dailyText, 'PLUS_DAILY_TEXT_LIMIT_US'),
        monthlyText: parseIntConfig(env.PLUS_MONTHLY_TEXT_LIMIT_US, plusBase.monthlyText, 'PLUS_MONTHLY_TEXT_LIMIT_US'),
        dailyMedia: parseIntConfig(env.PLUS_DAILY_MEDIA_LIMIT_US, plusBase.dailyMedia, 'PLUS_DAILY_MEDIA_LIMIT_US'),
        monthlyMedia: parseIntConfig(env.PLUS_MONTHLY_MEDIA_LIMIT_US, plusBase.monthlyMedia, 'PLUS_MONTHLY_MEDIA_LIMIT_US'),
        activePrayers: parseIntConfig(env.PLUS_ACTIVE_PRAYER_LIMIT_US, plusBase.activePrayers, 'PLUS_ACTIVE_PRAYER_LIMIT_US'),
      },
    },
    credits: {
      freeDailyCredits: parseIntConfig(env.FREE_DAILY_CREDITS, 3, 'FREE_DAILY_CREDITS'),
      plusWeeklyCredits: parseIntConfig(env.PLUS_WEEKLY_CREDITS, 140, 'PLUS_WEEKLY_CREDITS'),
      plusDailyCap: parseIntConfig(env.PLUS_DAILY_CREDIT_CAP, 40, 'PLUS_DAILY_CREDIT_CAP'),
      costText: parsePositiveIntConfig(env.CREDIT_COST_TEXT, 1, 'CREDIT_COST_TEXT'),
      costMedia: parsePositiveIntConfig(env.CREDIT_COST_MEDIA, 2, 'CREDIT_COST_MEDIA'),
      packs: {
        small: {
          id: 'small',
          productId: parseProductIdConfig(env.PACK_SMALL_PRODUCT_ID, 'faithwith_credits_small', 'PACK_SMALL_PRODUCT_ID'),
          freeCredits: parsePositiveIntConfig(env.PACK_SMALL_FREE, 60, 'PACK_SMALL_FREE'),
          plusCredits: parsePositiveIntConfig(env.PACK_SMALL_PLUS, 100, 'PACK_SMALL_PLUS'),
        },
        large: {
          id: 'large',
          productId: parseProductIdConfig(env.PACK_LARGE_PRODUCT_ID, 'faithwith_credits_large', 'PACK_LARGE_PRODUCT_ID'),
          freeCredits: parsePositiveIntConfig(env.PACK_LARGE_FREE, 180, 'PACK_LARGE_FREE'),
          plusCredits: parsePositiveIntConfig(env.PACK_LARGE_PLUS, 300, 'PACK_LARGE_PLUS'),
        },
      },
    },
  };
}

export function normalizeIanaTimeZone(raw: string): string | null {
  const tz = raw.trim();
  if (!tz || tz.length > 64) return null;
  if (/^(?:GMT|UTC)?[+-]/i.test(tz)) return null;
  if (tz.toUpperCase() === 'UTC' || tz === 'Etc/UTC') return 'UTC';
  if (!/^[A-Za-z_]+(?:\/[A-Za-z0-9_+-]+)+$/.test(tz)) return null;
  try {
    new Intl.DateTimeFormat('en-US', { timeZone: tz });
    return tz;
  } catch {
    return null;
  }
}

const formatterCache = new Map<string, Intl.DateTimeFormat>();
function partsFormatter(timeZone: string): Intl.DateTimeFormat {
  let fmt = formatterCache.get(timeZone);
  if (!fmt) {
    fmt = new Intl.DateTimeFormat('en-CA', {
      timeZone,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
      hour: '2-digit',
      minute: '2-digit',
      second: '2-digit',
      hour12: false,
      hourCycle: 'h23',
    });
    formatterCache.set(timeZone, fmt);
  }
  return fmt;
}

function zonedParts(date: Date, timeZone: string) {
  const parts = partsFormatter(timeZone).formatToParts(date);
  const map: Record<string, number> = {};
  for (const p of parts) {
    if (p.type !== 'literal') map[p.type] = Number(p.value);
  }
  const hour = map.hour === 24 ? 0 : map.hour;
  return {
    year: map.year,
    month: map.month,
    day: map.day,
    hour,
    minute: map.minute,
    second: map.second,
  };
}

export function localDateKey(date: Date, timeZone: string): string {
  const { year, month, day } = zonedParts(date, timeZone);
  return `${String(year).padStart(4, '0')}-${String(month).padStart(2, '0')}-${String(day).padStart(2, '0')}`;
}

/**
 * Computes the UTC instant corresponding to 00:00:00 on the given local calendar date (YYYY-MM-DD)
 * in `timeZone`, accounting for DST transitions.
 */
export function localMidnightUtc(dateKey: string, timeZone: string): Date {
  const [y, m, d] = dateKey.split('-').map(Number);
  if (timeZone === 'UTC') return new Date(Date.UTC(y, m - 1, d, 0, 0, 0));

  const targetUtcGuess = Date.UTC(y, m - 1, d, 0, 0, 0);
  const offsetAt = (ms: number) => {
    const p = zonedParts(new Date(ms), timeZone);
    return Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second) - ms;
  };
  let candidate = targetUtcGuess - offsetAt(targetUtcGuess);
  candidate = targetUtcGuess - offsetAt(candidate);
  // Handle rare midnight spring-forward where 00:00 wall time does not exist.
  while (localDateKey(new Date(candidate), timeZone) < dateKey) {
    candidate += 60 * 60 * 1000;
  }
  return new Date(candidate);
}

export function nextDailyResetIso(dayDate: string, timeZone: string): string {
  const [y, m, d] = dayDate.split('-').map(Number);
  const nextDay = new Date(Date.UTC(y, m - 1, d + 1, 0, 0, 0)).toISOString().slice(0, 10);
  return localMidnightUtc(nextDay, timeZone).toISOString();
}

export function monthBoundsUtc(monthStr: string, timeZone: string): { startIso: string; resetIso: string } {
  const [y, m] = monthStr.split('-').map(Number);
  const startDate = `${String(y).padStart(4, '0')}-${String(m).padStart(2, '0')}-01`;
  const nextY = m === 12 ? y + 1 : y;
  const nextM = m === 12 ? 1 : m + 1;
  const nextMonthDate = `${String(nextY).padStart(4, '0')}-${String(nextM).padStart(2, '0')}-01`;
  return {
    startIso: localMidnightUtc(startDate, timeZone).toISOString(),
    resetIso: localMidnightUtc(nextMonthDate, timeZone).toISOString(),
  };
}

export function parseDbTimestampMs(raw: string | null | undefined): number | null {
  if (!raw) return null;
  const iso = raw.includes('T') ? raw : raw.replace(' ', 'T') + 'Z';
  const ms = Date.parse(iso);
  return Number.isFinite(ms) ? ms : null;
}

export function isVerifiedPlus(user: Pick<UserQuotaRow, 'billing_plan' | 'billing_status' | 'is_pro' | 'pro_expires_at'>, now = new Date()): boolean {
  if (user.is_pro !== 1 || user.billing_plan !== 'plus') return false;
  if (user.billing_status !== 'active' && user.billing_status !== 'canceled' && user.billing_status !== 'grace') {
    return false;
  }
  const expMs = parseDbTimestampMs(user.pro_expires_at);
  return expMs === null || expMs > now.getTime();
}

export function isSafetySuppressed(user: Pick<UserQuotaRow, 'safety_suppressed_until'>, now = new Date()): boolean {
  const untilMs = parseDbTimestampMs(user.safety_suppressed_until);
  return untilMs !== null && untilMs > now.getTime();
}

export function resolveQuotaWindow(
  user: UserQuotaRow,
  config: ServerBillingConfig,
  now = new Date(),
  storefrontHint?: StorefrontCode | null,
): QuotaWindow {
  const nowMs = now.getTime();
  const plus = isVerifiedPlus(user, now);
  const plan: PlanTier = plus ? 'plus' : 'free';
  const effectiveStorefront = normalizePlusStorefront(user.billing_storefront) ?? storefrontHint ?? null;
  const limits = plus ? plusLimitsForStorefront(config, effectiveStorefront) : config.free;
  const configuredTz = user.timezone ? (normalizeIanaTimeZone(user.timezone) ?? 'UTC') : 'UTC';

  // Daily window: stay on active_quota_tz until active_day_reset_at passes, so
  // mid-day timezone changes take effect at the next reset rather than mid-day.
  const activeDayResetMs = parseDbTimestampMs(user.active_day_reset_at);
  let dayTz: string;
  let dayDate: string;
  let dayResetAt: string;
  let dayChanged = false;
  if (!activeDayResetMs || nowMs >= activeDayResetMs || !user.active_day_date || !user.active_quota_tz) {
    dayTz = configuredTz;
    dayDate = localDateKey(now, dayTz);
    dayResetAt = nextDailyResetIso(dayDate, dayTz);
    dayChanged = user.active_day_date !== dayDate || user.active_day_reset_at !== dayResetAt || user.active_quota_tz !== dayTz;
  } else {
    dayTz = normalizeIanaTimeZone(user.active_quota_tz) ?? configuredTz;
    dayDate = user.active_day_date;
    dayResetAt = user.active_day_reset_at!;
  }

  // Monthly window for Free tracks calendar month in the active timezone; Plus tracks
  // the verified subscription billing period start/end.
  const activeMonthResetMs = parseDbTimestampMs(user.active_month_reset_at);
  let freeMonthKey: string;
  let freeMonthStart: string;
  let freeMonthResetAt: string;
  let monthChanged = false;
  if (!activeMonthResetMs || nowMs >= activeMonthResetMs || !user.active_month_key || !user.active_month_reset_at) {
    const monthTz = configuredTz;
    const monthStr = localDateKey(now, monthTz).slice(0, 7);
    freeMonthKey = `free:${monthStr}`;
    const bounds = monthBoundsUtc(monthStr, monthTz);
    freeMonthStart = bounds.startIso;
    freeMonthResetAt = bounds.resetIso;
    monthChanged = user.active_month_key !== freeMonthKey || user.active_month_reset_at !== freeMonthResetAt;
  } else {
    freeMonthKey = user.active_month_key;
    const monthStr = freeMonthKey.replace(/^free:/, '');
    freeMonthStart = monthBoundsUtc(monthStr, dayTz).startIso;
    freeMonthResetAt = user.active_month_reset_at!;
  }

  let monthKey = freeMonthKey;
  let monthStart = freeMonthStart;
  let monthResetAt = freeMonthResetAt;
  if (plus) {
    const periodStart = user.billing_period_start ?? freeMonthStart;
    const periodEnd = user.billing_period_end ?? user.pro_expires_at ?? freeMonthResetAt;
    monthKey = `plus:${periodStart}`;
    monthStart = periodStart;
    monthResetAt = periodEnd;
  }

  return {
    plan,
    limits,
    dayTz,
    dayDate,
    dayUsageKey: plus ? `plus:${dayDate}` : dayDate,
    dayResetAt,
    monthKey,
    monthStart,
    monthResetAt,
    windowChanged: dayChanged || monthChanged,
  };
}

export function buildUsageSnapshot(window: QuotaWindow, counts: UsageCounters) {
  const dailyTextRemaining = Math.max(0, window.limits.dailyText - counts.dailyText);
  const monthlyTextRemaining = Math.max(0, window.limits.monthlyText - counts.monthlyText);
  const dailyMediaRemaining = Math.max(0, window.limits.dailyMedia - counts.dailyMedia);
  const monthlyMediaRemaining = Math.max(0, window.limits.monthlyMedia - counts.monthlyMedia);
  return {
    plan: window.plan,
    isPro: window.plan === 'plus',
    remainingText: Math.min(dailyTextRemaining, monthlyTextRemaining),
    remainingMedia: Math.min(dailyMediaRemaining, monthlyMediaRemaining),
    dailyTextRemaining,
    dailyTextLimit: window.limits.dailyText,
    monthlyTextRemaining,
    monthlyTextLimit: window.limits.monthlyText,
    dailyMediaRemaining,
    dailyMediaLimit: window.limits.dailyMedia,
    monthlyMediaRemaining,
    monthlyMediaLimit: window.limits.monthlyMedia,
    dailyResetAt: window.dayResetAt,
    monthlyResetAt: window.monthResetAt,
  };
}

export async function readUsageCounters(db: D1Database, uid: string, window: QuotaWindow): Promise<UsageCounters> {
  const [dailyRow, monthlyRow] = await db.batch([
    db.prepare('SELECT text_count, media_count FROM daily_usage WHERE user_id=? AND usage_date=?')
      .bind(uid, window.dayUsageKey),
    db.prepare('SELECT text_count, media_count FROM monthly_usage WHERE user_id=? AND period_key=?')
      .bind(uid, window.monthKey),
  ]);
  const d = dailyRow.results[0] as { text_count: number; media_count: number } | undefined;
  const m = monthlyRow.results[0] as { text_count: number; media_count: number } | undefined;
  return {
    dailyText: d?.text_count ?? 0,
    dailyMedia: d?.media_count ?? 0,
    monthlyText: m?.text_count ?? 0,
    monthlyMedia: m?.media_count ?? 0,
  };
}

export type ReservationResult =
  | { allowed: true; counts: UsageCounters }
  | { allowed: false; limitKind: 'daily' | 'monthly'; resetAt: string; counts: UsageCounters };

export async function reserveTurnAtomic(
  db: D1Database,
  uid: string,
  window: QuotaWindow,
  isMedia: boolean,
): Promise<ReservationResult> {
  const column = isMedia ? 'media_count' : 'text_count';
  const maxDaily = isMedia ? window.limits.dailyMedia : window.limits.dailyText;
  const maxMonthly = isMedia ? window.limits.monthlyMedia : window.limits.monthlyText;
  const token = crypto.randomUUID();

  // Compute the free calendar-month key to keep Free monthly reset state up to date on `users`
  // even while Plus is active on a separate `plus:<periodStart>` row.
  const freeMonthKey = window.monthKey.startsWith('free:') ? window.monthKey : null;
  const freeMonthReset = window.monthKey.startsWith('free:') ? window.monthResetAt : null;

  const statements: D1PreparedStatement[] = [
    db.prepare(`UPDATE users SET active_quota_tz=?2, active_day_date=?3, active_day_reset_at=?4,
      active_month_key=COALESCE(?5, active_month_key),
      active_month_reset_at=COALESCE(?6, active_month_reset_at)
      WHERE id=?1`)
      .bind(uid, window.dayTz, window.dayDate, window.dayResetAt, freeMonthKey, freeMonthReset),
    db.prepare('INSERT INTO daily_usage(user_id, usage_date, text_count, media_count) VALUES (?, ?, 0, 0) ON CONFLICT(user_id, usage_date) DO NOTHING')
      .bind(uid, window.dayUsageKey),
    db.prepare(`INSERT INTO monthly_usage(user_id, period_key, period_start, period_end, text_count, media_count)
      VALUES (?, ?, ?, ?, 0, 0) ON CONFLICT(user_id, period_key) DO NOTHING`)
      .bind(uid, window.monthKey, window.monthStart, window.monthResetAt),
    db.prepare(`UPDATE daily_usage SET ${column}=${column}+1, reservation_token=?3
      WHERE user_id=?1 AND usage_date=?2 AND ${column}<?4
        AND (SELECT ${column} FROM monthly_usage WHERE user_id=?1 AND period_key=?5)<?6
      RETURNING text_count, media_count`)
      .bind(uid, window.dayUsageKey, token, maxDaily, window.monthKey, maxMonthly),
    db.prepare(`UPDATE monthly_usage SET ${column}=${column}+1, updated_at=datetime('now')
      WHERE user_id=?1 AND period_key=?2
        AND EXISTS (SELECT 1 FROM daily_usage WHERE user_id=?1 AND usage_date=?3 AND reservation_token=?4)
      RETURNING text_count, media_count`)
      .bind(uid, window.monthKey, window.dayUsageKey, token),
    db.prepare('SELECT text_count, media_count FROM daily_usage WHERE user_id=? AND usage_date=?')
      .bind(uid, window.dayUsageKey),
    db.prepare('SELECT text_count, media_count FROM monthly_usage WHERE user_id=? AND period_key=?')
      .bind(uid, window.monthKey),
  ];

  const [, , , dailyUpdated, monthlyUpdated, dailyNow, monthlyNow] = await db.batch(statements);
  const dAfter = (dailyNow.results[0] as { text_count: number; media_count: number } | undefined) ?? { text_count: 0, media_count: 0 };
  const mAfter = (monthlyNow.results[0] as { text_count: number; media_count: number } | undefined) ?? { text_count: 0, media_count: 0 };
  const counts: UsageCounters = {
    dailyText: dAfter.text_count,
    dailyMedia: dAfter.media_count,
    monthlyText: mAfter.text_count,
    monthlyMedia: mAfter.media_count,
  };

  if (dailyUpdated.results.length > 0 && monthlyUpdated.results.length > 0) {
    return { allowed: true, counts };
  }

  const currentMonthly = isMedia ? counts.monthlyMedia : counts.monthlyText;
  const limitKind: 'daily' | 'monthly' = currentMonthly >= maxMonthly ? 'monthly' : 'daily';
  return {
    allowed: false,
    limitKind,
    resetAt: limitKind === 'monthly' ? window.monthResetAt : window.dayResetAt,
    counts,
  };
}

export async function refundTurnAtomic(
  db: D1Database,
  uid: string,
  window: QuotaWindow,
  isMedia: boolean,
): Promise<UsageCounters> {
  const column = isMedia ? 'media_count' : 'text_count';
  const [dRes, mRes] = await db.batch([
    db.prepare(`UPDATE daily_usage SET ${column}=CASE WHEN ${column}>0 THEN ${column}-1 ELSE 0 END
      WHERE user_id=? AND usage_date=? RETURNING text_count, media_count`)
      .bind(uid, window.dayUsageKey),
    db.prepare(`UPDATE monthly_usage SET ${column}=CASE WHEN ${column}>0 THEN ${column}-1 ELSE 0 END,
      updated_at=datetime('now') WHERE user_id=? AND period_key=? RETURNING text_count, media_count`)
      .bind(uid, window.monthKey),
  ]);
  const d = dRes.results[0] as { text_count: number; media_count: number } | undefined;
  const m = mRes.results[0] as { text_count: number; media_count: number } | undefined;
  return {
    dailyText: d?.text_count ?? 0,
    dailyMedia: d?.media_count ?? 0,
    monthlyText: m?.text_count ?? 0,
    monthlyMedia: m?.media_count ?? 0,
  };
}
