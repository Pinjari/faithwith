import { ModelFailure } from './errors';

function networkError(signal: AbortSignal): never {
  signal.throwIfAborted();
  throw new ModelFailure('network_error', 'Provider response interrupted');
}

async function* bodyChunks(response: Response, signal: AbortSignal) {
  if (!response.body) return;
  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  const cancel = () => { void reader.cancel().catch(() => {}); };
  signal.addEventListener('abort', cancel, { once: true });
  try {
    let bytes = 0;
    while (true) {
      signal.throwIfAborted();
      const { done, value } = await reader.read().catch(() => networkError(signal));
      signal.throwIfAborted();
      if (done) {
        yield decoder.decode();
        break;
      }
      bytes += value.byteLength;
      if (bytes > 1024 * 1024) throw new ModelFailure('invalid_response', 'Provider response too large');
      yield decoder.decode(value, { stream: true });
    }
  } finally {
    signal.removeEventListener('abort', cancel);
    cancel();
    reader.releaseLock();
  }
}

export function parseProviderJson(text: string): unknown {
  try { return JSON.parse(text); }
  catch { throw new ModelFailure('invalid_json', 'Invalid provider JSON'); }
}

export async function readProviderJson(response: Response, signal: AbortSignal) {
  let text = '';
  for await (const chunk of bodyChunks(response, signal)) text += chunk;
  if (!text.trim()) throw new ModelFailure('empty_response', 'Empty provider response');
  return parseProviderJson(text);
}

export async function* providerEvents(response: Response, signal: AbortSignal) {
  let buffer = '';
  let data: string[] = [];
  for await (const chunk of bodyChunks(response, signal)) {
    buffer += chunk;
    let end: number;
    while ((end = buffer.indexOf('\n')) !== -1) {
      const line = buffer.slice(0, end).replace(/\r$/, '');
      buffer = buffer.slice(end + 1);
      if (line.startsWith('data:')) data.push(line.slice(5).replace(/^ /, ''));
      if (line === '' && data.length) {
        yield parseProviderJson(data.join('\n'));
        data = [];
      }
    }
  }
  if (buffer || data.length) throw new ModelFailure('network_error', 'Provider stream ended inside an event');
}
