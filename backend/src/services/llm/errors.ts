/**
 * Upstream failure detail that is safe to log. Every field is a closed value: an HTTP status, a
 * provider status token, a bounded integer delay, or a provider-defined reason/quota identifier.
 * Response message text, prompt text, media and gateway URLs are never captured.
 */
export type UpstreamDiagnostics = {
  status?: number; providerStatus?: string; providerCode?: number;
  retryAfterSeconds?: number; quotaReasons?: string[];
};

type FailureContext = { stage?: string; model?: string; upstream?: UpstreamDiagnostics };
const failureContexts = new WeakMap<object, FailureContext>();

/** Attaches content-free diagnostics to any thrown object; earlier fields are kept. */
export function tagFailure<T>(error: T, context: FailureContext): T {
  if (typeof error === 'object' && error !== null) {
    const merged: FailureContext = { ...failureContexts.get(error) };
    for (const [key, value] of Object.entries(context))
      if (value !== undefined) (merged as Record<string, unknown>)[key] = value;
    failureContexts.set(error, merged);
  }
  return error;
}

export function failureContext(error: unknown): FailureContext {
  return typeof error === 'object' && error !== null ? failureContexts.get(error) ?? {} : {};
}

/**
 * A provider or guardrail failure with a content-free reason code. The code is the only thing that
 * reaches the logs, so prompt text, audio, images, transcripts and gateway URLs never do.
 */
export class ModelFailure extends Error {
  readonly code: string;

  constructor(code: string, message: string) {
    super(message);
    this.name = 'ModelFailure';
    this.code = code;
  }
}
