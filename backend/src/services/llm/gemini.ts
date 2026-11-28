import { z } from 'zod';
import type { Env } from '../../index';
import type { ModelUsageSample } from '../telemetry';
import { ModelFailure, tagFailure, type UpstreamDiagnostics } from './errors';
import { providerEvents, readProviderJson } from './response';
import { requestText, type LlmOptions, type LlmProvider, type LlmRequest, type LlmResult } from './types';

export const fastModel = (env: Env) => env.MODEL_FAST?.trim() || 'gemini-4-hydrogen';
export const fallbackModel = 'gemini-3.5-flash-lite';
class GatewayError extends ModelFailure {
  readonly status: number;

  constructor(status: number) {
    super('upstream_' + status, 'Gemini gateway HTTP ' + status);
    this.status = status;
  }
}

export const deepModel = (env: Env) => env.MODEL_DEEP?.trim() || 'gemini-3.8-flash';

export async function gatewayPost(
  env: Env, model: string, action: 'generateContent' | 'embedContent', body: unknown,
  signal?: AbortSignal,
): Promise<unknown> {
  const timeout = AbortSignal.timeout(action === 'embedContent' ? 8000 : 25000);
  const response = await gatewayFetch(env, model, action, body,
    signal ? AbortSignal.any([signal, timeout]) : timeout, false).catch(error => {
    signal?.throwIfAborted();
    if (timeout.aborted) throw new ModelFailure('timeout', 'Gemini request timed out');
    throw error;
  });
  try { return await response.json(); }
  catch {
    signal?.throwIfAborted();
    if (timeout.aborted) throw new ModelFailure('timeout', 'Gemini request timed out');
    throw new ModelFailure('invalid_json', 'Invalid Gemini envelope');
  }
}

async function gatewayFetch(
  env: Env, model: string, action: 'generateContent' | 'streamGenerateContent' | 'embedContent',
  body: unknown, signal: AbortSignal, singleAttempt: boolean,
) {
  signal?.throwIfAborted();
  const base = env.AI_GATEWAY_BASE_URL.replace(/\/$/, '');
  if (!/^https:\/\/gateway\.ai\.cloudflare\.com\/v1\/[a-zA-Z0-9_-]+\/[a-zA-Z0-9_-]+\/google-ai-studio$/.test(base)
      || !/^[\w.-]+$/.test(model) || !env.GEMINI_API_KEY) {
    throw new Error('Invalid Gemini gateway configuration');
  }
  const headers = new Headers({
    'Content-Type': 'application/json',
    'cf-aig-collect-log': 'false', 'cf-aig-skip-cache': 'true',
  });
  if (env.CF_AIG_TOKEN) headers.set('cf-aig-authorization', 'Bearer ' + env.CF_AIG_TOKEN);
  if (singleAttempt) headers.set('cf-aig-max-attempts', '1');
  // AI Gateway recognizes the query key for native Gemini methods in BYOK mode.
  const url = new URL(base + '/v1beta/models/' + model + ':' + action);
  url.searchParams.set('key', env.GEMINI_API_KEY);
  if (action === 'streamGenerateContent') url.searchParams.set('alt', 'sse');
  let response: Response;
  try {
    response = await fetch(url, {
      method: 'POST', headers, body: JSON.stringify(body), redirect: 'manual',
      signal,
    });
  } catch (error) {
    signal?.throwIfAborted();
    const name = (error as { name?: unknown } | null)?.name;
    if (name === 'TimeoutError' || name === 'AbortError') throw new ModelFailure('timeout', 'Gemini request timed out');
    throw new ModelFailure('network_error', 'Gemini request failed');
  }
  if (!response.ok)
    throw tagFailure(new GatewayError(response.status), { upstream: await upstreamDiagnostics(response, signal) });
  return response;
}

/**
 * Reads a bounded, non-2xx provider/gateway response body into content-free evidence. Only closed
 * value shapes survive: a provider status token (`RESOURCE_EXHAUSTED`), an HTTP code, a retry delay
 * and provider reason/quota identifiers. Message prose is dropped, and a non-JSON body contributes
 * nothing beyond the HTTP status.
 */
async function upstreamDiagnostics(response: Response, signal: AbortSignal): Promise<UpstreamDiagnostics> {
  const detail: UpstreamDiagnostics = { status: response.status };
  const header = response.headers.get('retry-after')?.trim();
  if (header && /^\d{1,5}$/.test(header)) detail.retryAfterSeconds = Number(header);
  const reader = response.body?.getReader();
  if (!reader) return detail;
  const cancel = () => { void reader.cancel().catch(() => {}); };
  signal.addEventListener('abort', cancel, { once: true });
  let body: unknown;
  try {
    const buffer = new Uint8Array(4096);
    let length = 0;
    for (;;) {
      signal.throwIfAborted();
      const { value, done } = await reader.read();
      if (done) break;
      if (value.length > buffer.length - length) {
        cancel();
        return detail;
      }
      buffer.set(value, length);
      length += value.length;
    }
    body = JSON.parse(new TextDecoder().decode(buffer.subarray(0, length)));
  } catch { return detail; }
  finally {
    signal.removeEventListener('abort', cancel);
    reader.releaseLock();
  }
  const error = (body as { error?: unknown } | null)?.error as
    { status?: unknown; code?: unknown; details?: unknown; errors?: unknown } | unknown[] | undefined;
  // Gemini's legacy envelope wraps the first failure in an array; the current one is an object.
  const failure = (Array.isArray(error) ? error[0] : error) as
    { status?: unknown; code?: unknown; details?: unknown; errors?: unknown } | undefined;
  if (typeof failure?.status === 'string' && /^[A-Z][A-Z_]{1,39}$/.test(failure.status))
    detail.providerStatus = failure.status;
  const code = Number(failure?.code);
  if (Number.isInteger(code) && code >= 100 && code <= 599) detail.providerCode = code;
  const candidates: unknown[] = [];
  for (const group of [failure?.details, failure?.errors, Array.isArray(error) ? error : []]) {
    if (!Array.isArray(group)) continue;
    for (const entry of group) {
      if (typeof entry !== 'object' || entry === null) continue;
      const { reason, quotaId, retryDelay } = entry as Record<string, unknown>;
      candidates.push(reason, quotaId);
      const delay = typeof retryDelay === 'string' ? /^(\d{1,5})s$/.exec(retryDelay) : null;
      if (delay) detail.retryAfterSeconds = Number(delay[1]);
    }
  }
  const reasons = [...new Set(candidates.filter(value =>
    typeof value === 'string' && /^[A-Za-z][A-Za-z0-9_.-]{2,79}$/.test(value)))].slice(0, 4) as string[];
  if (reasons.length) detail.quotaReasons = reasons;
  return detail;
}

const candidateSchema = z.object({
  finishReason: z.string(),
  content: z.object({parts: z.array(z.object({text: z.string().optional(), thought: z.boolean().optional()}))}).optional(),
  safetyRatings: z.array(z.object({ blocked: z.boolean().optional() })).optional(),
});
const usageSchema = z.object({
  promptTokenCount: z.number().int().nonnegative().optional(),
  candidatesTokenCount: z.number().int().nonnegative().optional(),
  cachedContentTokenCount: z.number().int().nonnegative().optional(),
  thoughtsTokenCount: z.number().int().nonnegative().optional(),
});
const envelopes = z.object({
  candidates: z.array(candidateSchema).min(1),
  usageMetadata: usageSchema.optional(),
});

function generationBody(model: string, instruction: string, text: string, schema: object, deep: boolean,
  media?: { mimeType: string; data: string }) {
  return {
    systemInstruction: { parts: [{ text: instruction }] },
    contents: [{role: 'user', parts: [{text}, ...(media ? [{ inlineData: media }] : [])]}],
    generationConfig: {
      responseMimeType: 'application/json', responseJsonSchema: schema,
      maxOutputTokens: deep ? 4096 : 1600,
      ...(model.startsWith('gemini-4-') ? { thinkingConfig: { thinkingLevel: deep ? 'HIGH' : 'LOW' } }
        : deep && model.startsWith('gemini-3.') ? { thinkingConfig: { thinkingLevel: 'HIGH' } } : {}),
    },
  };
}

export async function structured(env: Env, model: string, instruction: string, payload: unknown, schema: object, deep = false,
  media?: { mimeType: string; data: string }, signal?: AbortSignal,
  usageMeta?: { stage: string; onUsage?: (sample: ModelUsageSample) => void }) {
  const result = await gatewayPost(env, model, 'generateContent',
    generationBody(model, instruction, JSON.stringify(payload), schema, deep, media), signal);
  const parsed = envelopes.safeParse(result);
  if (!parsed.success) throw new ModelFailure('invalid_response', 'Missing Gemini candidate');
  const meta = parsed.data.usageMetadata;
  if (meta && usageMeta?.onUsage) {
    usageMeta.onUsage({
      model,
      stage: usageMeta.stage,
      inputTokens: meta.promptTokenCount ?? 0,
      outputTokens: meta.candidatesTokenCount ?? 0,
      cachedTokens: meta.cachedContentTokenCount ?? 0,
      thoughtsTokens: meta.thoughtsTokenCount ?? 0,
    });
  }
  const candidate = parsed.data.candidates[0];
  if (candidate.finishReason !== 'STOP' || !candidate.content)
    throw new ModelFailure('incomplete_response', 'Incomplete Gemini response');
  const output = candidate.content.parts.filter(p => !p.thought).map(p => p.text ?? '').join('');
  try { return JSON.parse(output) as unknown; }
  catch { throw new ModelFailure('invalid_json', 'Invalid Gemini JSON'); }
}

const providerEnvelope = z.object({
  candidates: z.array(candidateSchema.partial({ finishReason: true })).optional(),
  promptFeedback: z.object({ blockReason: z.string().optional() }).optional(),
  usageMetadata: usageSchema.optional(),
  error: z.object({ code: z.number().int() }).optional(),
});
const safetyReasons = new Set([
  'SAFETY', 'RECITATION', 'BLOCKLIST', 'PROHIBITED_CONTENT', 'SPII', 'IMAGE_SAFETY',
  'IMAGE_PROHIBITED_CONTENT', 'IMAGE_RECITATION', 'MODEL_ARMOR',
]);

export function geminiProvider(env: Env, model: string, deep: boolean): LlmProvider {
  async function run(request: LlmRequest, options: LlmOptions, stream: boolean): Promise<LlmResult> {
    const response = await gatewayFetch(env, model, stream ? 'streamGenerateContent' : 'generateContent',
      generationBody(model, request.systemPrompt, requestText(request), request.schema, deep, request.image),
      options.signal, true);
    let text = '';
    let finishReason: string | undefined;
    let usage: LlmResult['usage'];
    function consume(value: unknown) {
      const parsed = providerEnvelope.safeParse(value);
      if (!parsed.success) throw new ModelFailure('invalid_response', 'Invalid Gemini envelope');
      const { candidates, error, promptFeedback, usageMetadata: meta } = parsed.data;
      if (meta) {
        usage = {
          inputTokens: meta.promptTokenCount ?? usage?.inputTokens ?? 0,
          outputTokens: meta.candidatesTokenCount ?? usage?.outputTokens ?? 0,
          cachedTokens: meta.cachedContentTokenCount ?? usage?.cachedTokens ?? 0,
          thoughtsTokens: meta.thoughtsTokenCount ?? usage?.thoughtsTokens ?? 0,
        };
        options.onUsage?.(usage);
      }
      const candidate = candidates?.[0];
      const block = promptFeedback?.blockReason;
      if ((block && block !== 'BLOCK_REASON_UNSPECIFIED') || safetyReasons.has(candidate?.finishReason ?? '') ||
          candidate?.safetyRatings?.some(rating => rating.blocked))
        throw new ModelFailure('safety_block', 'Gemini declined the request');
      if (error) throw new GatewayError(error.code);
      finishReason = candidate?.finishReason ?? finishReason;
      const delta = candidate?.content?.parts.filter(part => !part.thought).map(part => part.text ?? '').join('');
      if (delta) {
        text += delta;
        if (stream) options.onText?.(delta);
      }
    }
    if (stream) {
      for await (const event of providerEvents(response, options.signal)) consume(event);
    } else {
      consume(await readProviderJson(response, options.signal));
    }
    if (!text.trim()) throw new ModelFailure('empty_response', 'Empty Gemini response');
    if (finishReason !== 'STOP')
      throw new ModelFailure(!finishReason && stream ? 'network_error' : 'incomplete_response', 'Incomplete Gemini response');
    return { text, usage, provider: 'gemini', model };
  }
  return {
    name: 'gemini', model,
    generate: (request, options) => run(request, options, false),
    stream: (request, options) => run(request, options, true),
  };
}
