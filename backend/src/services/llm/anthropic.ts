import { z } from 'zod';
import type { Env } from '../../index';
import { ModelFailure } from './errors';
import { providerEvents, readProviderJson } from './response';
import { requestText, type LlmOptions, type LlmProvider, type LlmRequest, type LlmResult } from './types';

export const haikuModel = 'claude-haiku-5-5';
const count = z.number().int().nonnegative().optional();
const usageSchema = z.object({
  input_tokens: count,
  output_tokens: count,
  cache_creation_input_tokens: count,
  cache_read_input_tokens: count,
});
const blockSchema = z.object({ type: z.string(), text: z.string().optional() });
const messageSchema = z.object({
  content: z.array(blockSchema),
  stop_reason: z.string().nullable(),
  usage: usageSchema.optional(),
});
const streamEvent = z.object({
  type: z.string(),
  message: messageSchema.optional(),
  content_block: blockSchema.optional(),
  delta: z.object({
    type: z.string().optional(),
    text: z.string().optional(),
    stop_reason: z.string().nullable().optional(),
  }).optional(),
  error: z.object({ type: z.string() }).optional(),
  usage: usageSchema.optional(),
});
const streamErrorStatuses: Record<string, number> = {
  rate_limit_error: 429,
  api_error: 500,
  overloaded_error: 529,
};

export function anthropicProvider(env: Env, deep: boolean, override?: string): LlmProvider {
  const model = override ?? (env.ANTHROPIC_MODEL?.trim() || haikuModel);
  const apiKey = env.ANTHROPIC_API_KEY?.trim();
  async function run(request: LlmRequest, options: LlmOptions, stream: boolean): Promise<LlmResult> {
    if (!apiKey) throw new ModelFailure('provider_unconfigured', 'Anthropic secret is missing');
    const { signal } = options;
    const response = await fetch('https://api.anthropic.com/v1/messages', {
      method: 'POST',
      redirect: 'manual',
      signal,
      headers: {
        'content-type': 'application/json',
        'x-api-key': apiKey,
        'anthropic-version': '2023-06-01',
      },
      body: JSON.stringify({
        model, stream, system: request.systemPrompt, max_tokens: deep ? 4096 : 1600,
        messages: [{
          role: 'user',
          content: [
            { type: 'text', text: requestText(request) },
            ...(request.image ? [{
              type: 'image',
              source: { type: 'base64', media_type: request.image.mimeType, data: request.image.data },
            }] : []),
          ],
        }],
        output_config: {
          ...(model === haikuModel ? { effort: deep ? 'medium' : 'low' } : {}),
          format: { type: 'json_schema', schema: request.schema },
        },
      }),
    }).catch(() => {
      signal.throwIfAborted();
      throw new ModelFailure('network_error', 'Anthropic request failed');
    });
    if (!response.ok) {
      void response.body?.cancel().catch(() => {});
      throw new ModelFailure('upstream_' + response.status, 'Anthropic request failed');
    }
    let text = '';
    let stopReason: string | null | undefined;
    let rawUsage: z.infer<typeof usageSchema> = {};
    let usage: LlmResult['usage'];
    function reportUsage(next: z.infer<typeof usageSchema> | undefined) {
      if (!next) return;
      rawUsage = { ...rawUsage, ...next };
      const cachedTokens = rawUsage.cache_read_input_tokens ?? 0;
      const cacheWriteTokens = rawUsage.cache_creation_input_tokens ?? 0;
      usage = {
        inputTokens: (rawUsage.input_tokens ?? 0) + cachedTokens + cacheWriteTokens,
        outputTokens: rawUsage.output_tokens ?? 0,
        cachedTokens, cacheWriteTokens, thoughtsTokens: 0,
      };
      options.onUsage?.(usage);
    }
    function append(delta: string | undefined) {
      if (!delta) return;
      text += delta;
      if (stream) options.onText?.(delta);
    }
    function checkRefusal() {
      if (stopReason === 'refusal') throw new ModelFailure('safety_block', 'Anthropic declined the request');
    }
    if (stream) {
      let stopped = false;
      for await (const event of providerEvents(response, signal)) {
        const parsed = streamEvent.safeParse(event);
        if (!parsed.success) throw new ModelFailure('invalid_response', 'Invalid Anthropic event');
        const { type, message, delta, error, usage: next, content_block: block } = parsed.data;
        reportUsage(message?.usage);
        reportUsage(next);
        stopReason = delta?.stop_reason ?? message?.stop_reason ?? stopReason;
        checkRefusal();
        if (type === 'error') {
          const status = error && streamErrorStatuses[error.type];
          throw new ModelFailure(status ? 'upstream_' + status : 'invalid_response', 'Anthropic stream failed');
        }
        for (const part of message?.content ?? []) if (part.type === 'text') append(part.text);
        if (type === 'content_block_start' && block?.type === 'text') append(block.text);
        if (type === 'content_block_delta' && delta?.type === 'text_delta') append(delta.text);
        if (type === 'message_stop') {
          stopped = true;
          break;
        }
      }
      if (!stopped) throw new ModelFailure('network_error', 'Anthropic stream ended before message_stop');
    } else {
      const parsed = messageSchema.safeParse(await readProviderJson(response, signal));
      if (!parsed.success) throw new ModelFailure('invalid_response', 'Invalid Anthropic response');
      reportUsage(parsed.data.usage);
      stopReason = parsed.data.stop_reason;
      checkRefusal();
      for (const part of parsed.data.content) if (part.type === 'text') append(part.text);
    }
    if (!text.trim()) throw new ModelFailure('empty_response', 'Empty Anthropic response');
    if (stopReason !== 'end_turn') throw new ModelFailure('incomplete_response', 'Incomplete Anthropic response');
    return { text, usage, provider: 'anthropic', model };
  }
  return {
    name: 'anthropic', model,
    generate: (request, options) => run(request, options, false),
    stream: (request, options) => run(request, options, true),
  };
}
