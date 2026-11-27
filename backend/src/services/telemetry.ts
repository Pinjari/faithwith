import type { Env } from '../index';
import type { PlanTier, PricePhase } from './quota';

export interface ModelUsageSample {
  model: string;
  stage: string;
  inputTokens: number;
  outputTokens: number;
  cachedTokens: number;
  thoughtsTokens: number;
}

// Published USD rates per 1M tokens (used for content-free cost estimates only;
// production billing still comes from Google Cloud / AI Studio invoices).
const MODEL_RATES_PER_M: Record<string, { input: number; cachedInput: number; output: number }> = {
  'gemini-4-hydrogen': { input: 1.25, cachedInput: 0.3125, output: 10.0 },
  'gemini-3.8-flash': { input: 0.30, cachedInput: 0.075, output: 2.50 },
  'gemini-3.5-flash-lite': { input: 0.10, cachedInput: 0.025, output: 0.40 },
  'gemini-embedding-001': { input: 0.15, cachedInput: 0.15, output: 0.0 },
};

export function estimateCostMicros(sample: ModelUsageSample): number {
  const rate = MODEL_RATES_PER_M[sample.model] ?? MODEL_RATES_PER_M['gemini-4-hydrogen'];
  const uncachedInput = Math.max(0, sample.inputTokens - sample.cachedTokens);
  const billableOutput = sample.outputTokens + sample.thoughtsTokens;
  const usd =
    (uncachedInput * rate.input +
      sample.cachedTokens * rate.cachedInput +
      billableOutput * rate.output) /
    1_000_000;
  return Math.max(0, Math.round(usd * 1_000_000));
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
    model?: string;
    stage?: string;
    inputTokens?: number;
    outputTokens?: number;
    cachedTokens?: number;
    thoughtsTokens?: number;
    estimatedCostMicros?: number;
    proceedsUsdMicros?: number;
    currency?: string | null;
    amountMicros?: number;
    limitKind?: 'daily' | 'monthly' | 'prayer';
  },
): Promise<void> {
  const day = new Date().toISOString().slice(0, 10);
  await db
    .prepare(
      `INSERT INTO telemetry_events (
        id, day, event_type, tier, storefront, platform, price_phase, model, stage,
        input_tokens, output_tokens, cached_tokens, thoughts_tokens, estimated_cost_micros,
        proceeds_usd_micros, currency, amount_micros, limit_kind
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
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
    )
    .run();
}

export function pricePhaseFromEnv(env: Pick<Env, 'PRICE_PHASE'>): PricePhase {
  return env.PRICE_PHASE?.trim() === 'reduced' ? 'reduced' : 'launch';
}
