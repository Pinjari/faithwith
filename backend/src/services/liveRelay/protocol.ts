import { z } from 'zod';

export const clientControl = z.discriminatedUnion('type', [
  z.object({ type: z.literal('activity.start') }).strict(),
  z.object({ type: z.literal('activity.end') }).strict(),
  z.object({ type: z.literal('interrupt'), turnId: z.string().uuid(), playedMs: z.number().int().min(0).max(300_000) }).strict(),
]);

export type Turn = {
  id: string;
  audioBytes: number;
  playingBytes: number;
  pendingAudio: Uint8Array[];
  userScreened: boolean;
  interrupted: boolean;
  completed: boolean;
  captions: Partial<Record<'user' | 'assistant', string>>;
};
export type Relay = {
  begin(): Turn;
  transcript(turn: Turn, role: 'user' | 'assistant', text: string, final?: boolean): void;
  audio(turn: Turn, base64: string): void;
  complete(turn: Turn): void;
  interrupt(turn: Turn): void;
  transcribeInput(file: File, signal: AbortSignal): Promise<string>;
  unavailable(reason: 'input_transcript_timeout' | 'input_verification_failed'): void;
};

export type VoiceProvider = {
  url: string;
  headers: HeadersInit;
  setup: object;
  ready(message: Record<string, unknown>): boolean;
  attach(send: (event: object) => void, relay: Relay): {
    dispose?(): void;
    receive(message: Record<string, unknown>): void;
    start(): void;
    end(): void;
    audio(bytes: ArrayBuffer): void;
    interrupt(turnId: string, playedMs: number): void;
  };
};

export function readEvent(data: unknown): Record<string, unknown> {
  const text = data instanceof ArrayBuffer ? new TextDecoder().decode(data) : data;
  if (typeof text !== 'string') throw new Error('Invalid socket frame');
  const parsed: unknown = JSON.parse(text);
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) throw new Error('Invalid socket event');
  return parsed as Record<string, unknown>;
}
