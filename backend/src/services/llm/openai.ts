import { z } from 'zod';
import type { Env } from '../../index';
import { ModelFailure } from './errors';
import { providerEvents, readProviderJson } from './response';
import { requestText, type LlmOptions, type LlmProvider, type LlmRequest, type LlmResult } from './types';

const count = z.number().int().nonnegative();
const outputPart = z.object({ type: z.string(), text: z.string().optional() });
const responseSchema = z.object({
  status: z.string(),
  output: z.array(z.object({ content: z.array(outputPart).optional() })),
  incomplete_details: z.object({ reason: z.string() }).nullish(),
  error: z.object({ code: z.string().nullish() }).nullish(),
  usage: z.object({
    input_tokens: count, output_tokens: count,
    input_tokens_details: z.object({ cached_tokens: count }).optional(),
  }).nullish(),
});
const errorEnvelope = z.object({ error: z.object({ code: z.string().nullish() }) });
const eventSchema = z.object({
  type: z.string(), delta: z.string().optional(), code: z.string().nullish(), response: z.unknown(),
});
const transientStatuses = new Map<string, number>([
  ['rate_limit_exceeded', 429], ['server_error', 500], ['vector_store_timeout', 504],
]);

function providerFailure(code: string | null | undefined) {
  if (code === 'content_policy_violation' || code === 'content_filter')
    return new ModelFailure('safety_block', 'OpenAI declined the request');
  const status = code ? transientStatuses.get(code) : undefined;
  return new ModelFailure(status ? 'upstream_' + status : 'incomplete_response', 'OpenAI response failed');
}

export function openaiProvider(env: Env, override: string | undefined, deep: boolean): LlmProvider {
  const model = override ?? (env.OPENAI_MODEL?.trim() || 'gpt-5.4-mini');
  const apiKey = env.OPENAI_API_KEY?.trim();

  async function run(request: LlmRequest, options: LlmOptions, stream: boolean): Promise<LlmResult> {
    if (!apiKey) throw new ModelFailure('provider_unconfigured', 'OpenAI secret is missing');
    const { signal } = options;
    const response = await fetch('https://api.openai.com/v1/responses', {
      method: 'POST', redirect: 'manual', signal,
      headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + apiKey },
      body: JSON.stringify({
        model, stream, store: false, instructions: request.systemPrompt,
        max_output_tokens: deep ? 4096 : 1600,
        input: [{
          role: 'user',
          content: [
            { type: 'input_text', text: requestText(request) },
            ...(request.image ? [{
              type: 'input_image', detail: 'auto',
              image_url: 'data:' + request.image.mimeType + ';base64,' + request.image.data,
            }] : []),
          ],
        }],
        text: { format: { type: 'json_schema', name: 'companion_reply', strict: true, schema: request.schema } },
      }),
    }).catch(() => {
      signal.throwIfAborted();
      throw new ModelFailure('network_error', 'OpenAI request failed');
    });
    if (!response.ok) {
      if (response.status === 400 || response.status === 403) {
        const error = errorEnvelope.safeParse(await readProviderJson(response, signal).catch(() => null));
        if (error.success) {
          const failure = providerFailure(error.data.error.code);
          if (failure.code === 'safety_block') throw failure;
        }
      } else {
        void response.body?.cancel().catch(() => {});
      }
      throw new ModelFailure('upstream_' + response.status, 'OpenAI request failed');
    }
    function complete(value: unknown): LlmResult {
      const parsed = responseSchema.safeParse(value);
      if (!parsed.success) throw new ModelFailure('invalid_response', 'Invalid OpenAI response');
      const result = parsed.data;
      const usage = result.usage ? {
        inputTokens: result.usage.input_tokens, outputTokens: result.usage.output_tokens,
        cachedTokens: result.usage.input_tokens_details?.cached_tokens ?? 0, thoughtsTokens: 0,
      } : undefined;
      if (usage) options.onUsage?.(usage);
      const content = result.output.flatMap(item => item.content ?? []);
      if (content.some(part => part.type === 'refusal') || result.incomplete_details?.reason === 'content_filter')
        throw new ModelFailure('safety_block', 'OpenAI declined the request');
      if (result.status === 'failed') throw providerFailure(result.error?.code);
      const text = content.filter(part => part.type === 'output_text').map(part => part.text ?? '').join('');
      if (!text.trim()) throw new ModelFailure('empty_response', 'Empty OpenAI response');
      if (result.status !== 'completed') throw new ModelFailure('incomplete_response', 'Incomplete OpenAI response');
      return { text, usage, provider: 'openai', model };
    }
    if (!stream) return complete(await readProviderJson(response, signal));

    for await (const event of providerEvents(response, signal)) {
      const parsed = eventSchema.safeParse(event);
      if (!parsed.success) throw new ModelFailure('invalid_response', 'Invalid OpenAI event');
      const data = parsed.data;
      if (data.type === 'response.output_text.delta' && data.delta) options.onText?.(data.delta);
      if (data.type === 'response.refusal.delta' || data.type === 'response.refusal.done')
        throw new ModelFailure('safety_block', 'OpenAI declined the request');
      if (data.type === 'error') throw providerFailure(data.code);
      if (data.type === 'response.completed' || data.type === 'response.incomplete' || data.type === 'response.failed')
        return complete(data.response);
    }
    throw new ModelFailure('network_error', 'OpenAI stream ended before completion');
  }

  return {
    name: 'openai', model,
    generate: (request, options) => run(request, options, false),
    stream: (request, options) => run(request, options, true),
  };
}
