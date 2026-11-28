import { z } from 'zod';
import type { Env } from '../../index';
import { ModelFailure } from './errors';
import type { ProviderName } from './types';

const provider = z.enum(['gemini', 'anthropic', 'openai']);
const target = z.object({
  provider,
  model: z.string().regex(/^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$/).optional(),
}).strict();
const order = z.array(target).min(1).max(3).refine(items =>
  new Set(items.map(item => item.provider)).size === items.length);

export type RoutingPolicy = ReadonlyArray<z.infer<typeof target>>;

function hasCredential(env: Env, name: ProviderName) {
  switch (name) {
    case 'gemini': return !!env.GEMINI_API_KEY?.trim();
    case 'anthropic': return !!env.ANTHROPIC_API_KEY?.trim();
    case 'openai': return !!env.OPENAI_API_KEY?.trim();
  }
}

function environmentPolicy(env: Env): RoutingPolicy | null {
  const primary = provider.safeParse(env.AI_PRIMARY?.trim() || 'gemini');
  const backup = provider.safeParse(env.AI_FALLBACK?.trim() || 'anthropic');
  if (!primary.success || !backup.success)
    throw new ModelFailure('provider_unconfigured', 'Unknown AI provider');
  const names = [...new Set([primary.data, backup.data])];
  if (names.some(name => name !== 'gemini' && !hasCredential(env, name))) return null;
  return names.map(name => ({ provider: name }));
}

export async function loadRoutingPolicy(env: Env): Promise<RoutingPolicy | null> {
  if (env.AI_FALLBACK_ENABLED?.trim() !== 'true') return null;
  try {
    const stored = await env.DB?.prepare('SELECT targets_json FROM llm_routing_policy WHERE id=1')
      .first<string>('targets_json');
    if (stored != null) {
      const parsed = order.safeParse(JSON.parse(stored));
      if (parsed.success && parsed.data.every(item => hasCredential(env, item.provider))) return parsed.data;
      console.warn(JSON.stringify({ event: 'llm_policy_invalid' }));
    }
  } catch {
    console.warn(JSON.stringify({ event: 'llm_policy_unavailable' }));
  }
  return environmentPolicy(env);
}
