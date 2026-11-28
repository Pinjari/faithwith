import type { Passage } from '../rag';

export type ProviderName = 'gemini' | 'anthropic' | 'openai';

export type LlmImage = { mimeType: 'image/jpeg' | 'image/webp'; data: string };

export type LlmRequest = {
  systemPrompt: string;
  input: string | Record<string, unknown>;
  history?: { role: 'user' | 'assistant'; content: string }[];
  scripture?: Passage[];
  image?: LlmImage;
  schema: object;
};

export type TokenUsage = {
  inputTokens: number;
  outputTokens: number;
  cachedTokens: number;
  thoughtsTokens: number;
  cacheWriteTokens?: number;
};

export type LlmResult = {
  text: string;
  provider: ProviderName;
  model: string;
  usage?: TokenUsage;
};

export type LlmOptions = {
  signal: AbortSignal;
  onText?: (text: string) => void;
  onUsage?: (usage: TokenUsage) => void;
};

export interface LlmProvider {
  name: ProviderName;
  model: string;
  generate(request: LlmRequest, options: LlmOptions): Promise<LlmResult>;
  stream(request: LlmRequest, options: LlmOptions): Promise<LlmResult>;
}

export function requestText(request: LlmRequest): string {
  return JSON.stringify(typeof request.input === 'string' ? request.input : {
    ...request.input,
    history: request.history,
    RETRIEVED_SCRIPTURE: request.scripture,
  });
}
