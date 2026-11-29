import type { Env } from '../index';
import type { PlanTier, PricePhase } from './quota';
import type { ProviderName, TokenUsage } from './llm/types';

export interface ModelUsageSample extends TokenUsage {
  model: string;
  stage: string;
  provider?: ProviderName;
  latencyMs?: number;
  fallbackReason?: string;
  failure?: string;
  usageKnown?: boolean;
}

// Standard USD rates per 1M tokens. Provider invoices remain authoritative.
type Rate = { input: number; cachedInput: number; output: number; cacheWrite?: number };
const MODEL_RATES_PER_M: Record<string, Rate> = {
  'gemini-4-hydrogen': { input: 1.50, cachedInput: 0.075, output: 7.50 },
  'gemini-3.5-flash-lite': { input: 0.30, cachedInput: 0.03, output: 2.50 },
  'gemini-embedding-001': { input: 0.15, cachedInput: 0.15, output: 0.0 },
  'gpt-5.4-mini': { input: 0.75, cachedInput: 0.075, output: 4.50 },
};

export function estimateCostMicros(sample: ModelUsageSample, now = new Date()): number | undefined {
  let rate: Rate | undefined;
  if (sample.model === 'claude-haiku-5-5') {
    rate = sample.inputTokens <= 100_000
      ? { input: 0.10, cachedInput: 0.01, output: 0.50, cacheWrite: 0.125 }
      : { input: 0.50, cachedInput: 0.05, output: 2.50, cacheWrite: 0.625 };
  } else if (sample.model === 'gemini-3.8-flash') {
    rate = now.getTime() < Date.UTC(2027, 0, 1)
      ? { input: 0.75, cachedInput: 0.075, output: 3.75 }
      : { input: 1.50, cachedInput: 0.15, output: 7.50 };
  } else if (Object.hasOwn(MODEL_RATES_PER_M, sample.model)) {
    rate = MODEL_RATES_PER_M[sample.model];
  }
  if (!rate || sample.usageKnown === false) return undefined;
  const cacheWrite = sample.cacheWriteTokens ?? 0;
  const uncachedInput = Math.max(0, sample.inputTokens - sample.cachedTokens - cacheWrite);
  const billableOutput = sample.outputTokens + sample.thoughtsTokens;
  return Math.round(uncachedInput * rate.input + sample.cachedTokens * rate.cachedInput +
    cacheWrite * (rate.cacheWrite ?? rate.input) + billableOutput * rate.output);
}

export function normalizeStorefront(raw: string | null | undefined): 'IN' | 'US' | 'unknown' {
  const code = raw?.trim().toUpperCase();
  if (code === 'IN' || code === 'IND') return 'IN';
  if (code === 'US' || code === 'USA') return 'US';
  return 'unknown';
}

export function normalizePlatform(raw: string | null | undefined): 'ios' | 'android' | 'unknown' {
  const val = raw?.trim().toLowerCase();
  if (val === 'ios' || val === 'app_store') return 'ios';
  if (val === 'android' || val === 'play_store') return 'android';
  return 'unknown';
}

export async function recordTelemetry(
  db: D1Database,
  entry: {
    eventType:
      | 'ai_turn'
      | 'limit_hit'
      | 'paywall_impression'
      | 'subscription_proceeds'
      | 'subscription_refund'
      | 'paid_conversion';
    tier: PlanTier;
    storefront?: string | null;
    platform?: string | null;
    pricePhase: PricePhase;
    aiTurnId?: string;
    estimatedCostMicros?: number;
    proceedsUsdMicros?: number;
    currency?: string | null;
    amountMicros?: number;
    limitKind?: 'daily' | 'monthly' | 'prayer' | 'weekly' | 'daily_cap';
  } & Partial<ModelUsageSample>,
): Promise<void> {
  const day = new Date().toISOString().slice(0, 10);
  const attempt = entry.provider ? [
    entry.provider, entry.aiTurnId ?? null, entry.latencyMs ?? null, entry.fallbackReason ?? null, entry.failure ?? null,
    entry.usageKnown === undefined ? null : Number(entry.usageKnown), entry.cacheWriteTokens ?? 0,
  ] : [];
  await db
    .prepare(
      `INSERT INTO telemetry_events (
        id, day, event_type, tier, storefront, platform, price_phase, model, stage,
        input_tokens, output_tokens, cached_tokens, thoughts_tokens, estimated_cost_micros,
        proceeds_usd_micros, currency, amount_micros, limit_kind
        ${attempt.length ? ', provider, ai_turn_id, latency_ms, fallback_reason, failure_reason, usage_known, cache_write_tokens' : ''}
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?${attempt.length ? ', ?, ?, ?, ?, ?, ?, ?' : ''})`,
    )
    .bind(
      crypto.randomUUID(),
      day,
      entry.eventType,
      entry.tier,
      normalizeStorefront(entry.storefront),
      normalizePlatform(entry.platform),
      entry.pricePhase,
      entry.model ?? null,
      entry.stage ?? null,
      entry.inputTokens ?? 0,
      entry.outputTokens ?? 0,
      entry.cachedTokens ?? 0,
      entry.thoughtsTokens ?? 0,
      entry.estimatedCostMicros ?? 0,
      entry.proceedsUsdMicros ?? 0,
      entry.currency?.toUpperCase().slice(0, 8) ?? null,
      entry.amountMicros ?? 0,
      entry.limitKind ?? null,
      ...attempt,
    )
    .run();
}

export function pricePhaseFromEnv(env: Pick<Env, 'PRICE_PHASE'>): PricePhase {
  return env.PRICE_PHASE?.trim() === 'reduced' ? 'reduced' : 'launch';
}
