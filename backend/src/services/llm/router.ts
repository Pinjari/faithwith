import type { Env } from '../../index';
import type { ModelUsageSample } from '../telemetry';
import { anthropicProvider } from './anthropic';
import { ModelFailure, tagFailure } from './errors';
import { geminiProvider } from './gemini';
import { openaiProvider } from './openai';
import type { RoutingPolicy } from './policy';
import type { LlmProvider, LlmRequest, ProviderName, TokenUsage } from './types';

const failoverReasons = new Set([
  'timeout', 'network_error', 'empty_response', 'upstream_429',
  'upstream_500', 'upstream_502', 'upstream_503', 'upstream_504', 'upstream_529',
]);
const emptyUsage = { inputTokens: 0, outputTokens: 0, cachedTokens: 0, thoughtsTokens: 0 };
function timeoutMs(value: string | undefined, defaultMs: number) {
  const ms = Number(value);
  return Number.isInteger(ms) && ms > 0 && ms <= 120_000 ? ms : defaultMs;
}

async function isOpen(db: D1Database, provider: ProviderName) {
  const until = await db.prepare('SELECT open_until FROM llm_circuit WHERE provider=?')
    .bind(provider).first<number>('open_until');
  return (until ?? 0) > Date.now();
}

async function recordPrimaryFailure(db: D1Database, provider: ProviderName) {
  await db.prepare(`INSERT INTO llm_circuit(provider, latest) VALUES (?1, ?2)
    ON CONFLICT(provider) DO UPDATE SET
      open_until=CASE WHEN fourth >= ?2-60000 THEN ?2+120000 ELSE 0 END,
      latest=CASE WHEN fourth >= ?2-60000 THEN 0 ELSE ?2 END,
      second=CASE WHEN fourth >= ?2-60000 THEN 0 ELSE latest END,
      third=CASE WHEN fourth >= ?2-60000 THEN 0 ELSE second END,
      fourth=CASE WHEN fourth >= ?2-60000 THEN 0 ELSE third END
    WHERE open_until <= ?2`).bind(provider, Date.now()).run();
}

function logCircuitError() {
  console.warn(JSON.stringify({ event: 'llm_circuit_unavailable' }));
}

type RouteOptions = {
  routing: RoutingPolicy;
  model: string;
  stage: string;
  deep?: boolean;
  stream?: boolean;
  signal?: AbortSignal;
  onUsage?: (sample: ModelUsageSample) => void;
};

export async function runProvider<T>(
  env: Env, request: LlmRequest, options: RouteOptions, decode: (text: string) => T,
) {
  const { routing, model, stage, stream, deep = false, signal, onUsage } = options;
  const factories = {
    gemini: (override?: string) => geminiProvider(env, override ?? model, deep),
    anthropic: (override?: string) => anthropicProvider(env, deep, override),
    openai: (override?: string) => openaiProvider(env, override, deep),
  };
  const timeouts = {
    gemini: [env.AI_GEMINI_FIRST_TOKEN_TIMEOUT_MS, env.AI_GEMINI_TIMEOUT_MS],
    anthropic: [env.AI_ANTHROPIC_FIRST_TOKEN_TIMEOUT_MS, env.AI_ANTHROPIC_TIMEOUT_MS],
    openai: [env.AI_OPENAI_FIRST_TOKEN_TIMEOUT_MS, env.AI_OPENAI_TIMEOUT_MS],
  };
  let startedText = false;

  async function attempt(provider: LlmProvider, fallbackReason?: string) {
    signal?.throwIfAborted();
    const started = performance.now();
    const controller = new AbortController();
    const attemptSignal = signal ? AbortSignal.any([signal, controller.signal]) : controller.signal;
    const [firstToken, total] = timeouts[provider.name];
    const totalMs = timeoutMs(total, 25000);
    let deadline = setTimeout(() => controller.abort(), Math.min(timeoutMs(firstToken, 8000), totalMs));
    startedText = false;
    let usage: TokenUsage | undefined;
    let failure: string | undefined;
    try {
      const result = await provider[stream ? 'stream' : 'generate'](request, {
        signal: attemptSignal,
        onUsage: reported => { usage = reported; },
        onText: text => {
          if (startedText || !text.trim()) return;
          startedText = true;
          clearTimeout(deadline);
          deadline = setTimeout(() => controller.abort(), Math.max(0, totalMs - (performance.now() - started)));
        },
      });
      attemptSignal.throwIfAborted();
      usage = result.usage ?? usage;
      return { ...result, data: decode(result.text) };
    } catch (error) {
      const code = error instanceof ModelFailure ? error.code : 'internal_error';
      const reason = signal?.aborted ? 'client_disconnected' :
        controller.signal.aborted && code !== 'safety_block' ? 'timeout' : code;
      failure = reason;
      signal?.throwIfAborted();
      throw tagFailure(reason === 'timeout' && controller.signal.aborted
        ? new ModelFailure('timeout', 'Provider deadline exceeded') : error, { stage, model: provider.model });
    } finally {
      clearTimeout(deadline);
      onUsage?.({
        ...(usage ?? emptyUsage), provider: provider.name, model: provider.model, stage,
        latencyMs: Math.round(performance.now() - started), fallbackReason, failure,
        usageKnown: usage !== undefined,
      });
    }
  }

  const primary = routing[0].provider;
  const skipPrimary = routing.length > 1 && await isOpen(env.DB, primary).catch(logCircuitError);
  let reason = skipPrimary ? 'circuit_open' : undefined;
  const candidates = skipPrimary ? routing.slice(1) : routing;
  for (const [index, candidate] of candidates.entries()) {
    try {
      return await attempt(factories[candidate.provider](candidate.model), reason);
    } catch (error) {
      signal?.throwIfAborted();
      if (!(error instanceof ModelFailure) || !failoverReasons.has(error.code)) throw error;
      if (candidate.provider === primary && routing.length > 1)
        await recordPrimaryFailure(env.DB, primary).catch(logCircuitError);
      if ((startedText && error.code !== 'empty_response') || index === candidates.length - 1) throw error;
      reason = error.code;
    }
  }
  throw new ModelFailure('provider_unconfigured', 'No AI provider configured');
}
