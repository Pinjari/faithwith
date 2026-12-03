import { Buffer } from 'node:buffer';
import { z } from 'zod';
import type { Env } from '../../index';
import { crisisReply, isUnsafeLiveSpeech, medicalEmergencyReply, transcribeVoice } from '../gemini';
import { liveCallInstruction, liveCallVoice } from '../liveCall';
import { geminiVoice } from './gemini';
import { openAiVoice } from './openai';
import { clientControl, readEvent, type Relay, type Turn, type VoiceProvider } from './protocol';

const sessionMs = 300_000;
const frameBytes = 32_000;
const replyBytesPerSecond = 48_000;
const maxReplyBytes = replyBytesPerSecond * 60;
// Keep paced audio within the installed client's two-second echo reference window.
const playbackLeadBytes = replyBytesPerSecond;
const playbackTickMs = 250;
const playbackTickBytes = replyBytesPerSecond / 4;
const policy = z.array(z.object({
  provider: z.enum(['gemini', 'openai']),
  model: z.string().regex(/^[\w.-]{1,128}$/).optional(),
}).strict()).min(1).max(2).refine(items => new Set(items.map(item => item.provider)).size === items.length);

async function selectProviders(env: Env, voice: z.output<typeof liveCallVoice>, language?: string) {
  const defaultPolicy = [{ provider: 'gemini' }] as const;
  let order: ReadonlyArray<z.infer<typeof policy>[number]> = defaultPolicy;
  try {
    const stored = await env.DB.prepare('SELECT targets_json FROM live_routing_policy WHERE id=1')
      .first<string>('targets_json');
    if (stored !== null) {
      const parsed = policy.safeParse(JSON.parse(stored));
      if (parsed.success) order = parsed.data;
      else console.warn(JSON.stringify({ event: 'live_relay_policy_invalid' }));
    }
  } catch {
    console.warn(JSON.stringify({ event: 'live_relay_policy_unavailable' }));
  }
  const instructions = liveCallInstruction(language, false);
  const providers: VoiceProvider[] = [];
  for (const target of order) {
    if (target.provider === 'gemini') {
      const model = target.model ?? env.LIVE_CALL_MODEL;
      if (model && /^gemini-[\w.-]+$/.test(model) && env.GEMINI_API_KEY?.trim())
        providers.push(geminiVoice(env.GEMINI_API_KEY.trim(), model, instructions, voice));
    } else if (env.OPENAI_API_KEY?.trim()) {
      const model = target.model ?? 'gpt-realtime-2.1-mini';
      providers.push(openAiVoice(env.OPENAI_API_KEY.trim(), model, instructions));
    }
  }
  return providers;
}

function close(socket: WebSocket, code: number, reason: string) {
  if (socket.readyState < WebSocket.CLOSING) socket.close(code, reason);
}

async function openProvider(provider: VoiceProvider, requestSignal: AbortSignal) {
  const deadline = new AbortController();
  const timer = setTimeout(() => deadline.abort(), 8000);
  const signal = AbortSignal.any([requestSignal, deadline.signal]);
  try {
    const response = await fetch(provider.url, {
      headers: { ...provider.headers, Upgrade: 'websocket' }, redirect: 'manual', signal,
    });
    const peer = response.webSocket;
    if (response.status !== 101 || !peer) {
      void response.body?.cancel().catch(() => {});
      throw new Error('Voice upgrade failed');
    }
    const socket = peer;
    try {
      await new Promise<void>((resolve, reject) => {
        function settle(ok: boolean) {
          signal.removeEventListener('abort', fail);
          socket.removeEventListener('message', receive);
          socket.removeEventListener('close', fail);
          socket.removeEventListener('error', fail);
          if (ok) resolve();
          else reject(new Error('Voice setup failed'));
        }
        function fail() { settle(false); }
        function receive(event: MessageEvent) {
          try {
            const message = readEvent(event.data);
            if (message.type === 'error' || message.error || message.goAway) fail();
            else if (provider.ready(message)) settle(true);
          } catch {
            fail();
          }
        }
        socket.addEventListener('message', receive);
        socket.addEventListener('close', fail);
        socket.addEventListener('error', fail);
        signal.addEventListener('abort', fail, { once: true });
        try {
          socket.binaryType = 'arraybuffer';
          socket.accept();
          if (signal.aborted) fail();
          else socket.send(JSON.stringify(provider.setup));
        } catch {
          fail();
        }
      });
      if (socket.readyState !== WebSocket.OPEN) throw new Error('Voice socket closed during setup');
      return socket;
    } catch (error) {
      close(socket, 1011, 'Voice setup failed');
      throw error;
    }
  } finally {
    clearTimeout(timer);
  }
}

export async function liveRelay(env: Env, signal: AbortSignal, voice: z.output<typeof liveCallVoice>, language?: string) {
  for (const provider of await selectProviders(env, voice, language)) {
    signal.throwIfAborted();
    let upstream: WebSocket;
    try {
      upstream = await openProvider(provider, signal);
    } catch {
      signal.throwIfAborted();
      continue;
    }

    const { 0: client, 1: server } = new WebSocketPair();
    server.binaryType = 'arraybuffer';
    server.accept();
    let closed = false;
    let disposeProvider: (() => void) | undefined;
    let playback: Turn | undefined;
    let playbackTimer: ReturnType<typeof setTimeout> | undefined;
    let receivedBytes = 0;
    let controls = 0;
    const timer = setTimeout(() => finish(1000, 'session_expired', 'Start a new call to keep talking.'), sessionMs);
    const send = (event: object) => { if (!closed) server.send(JSON.stringify(event)); };
    function stopPlayback() {
      clearTimeout(playbackTimer);
      if (playback) playback.pendingAudio.length = 0;
      playback = undefined;
    }
    function play(turn: Turn, budget: number) {
      try {
        while (budget > 0 && turn.pendingAudio.length) {
          const bytes = turn.pendingAudio[0]!;
          const length = Math.min(budget, bytes.length);
          server.send(bytes.subarray(0, length));
          budget -= length;
          if (length === bytes.length) turn.pendingAudio.shift();
          else turn.pendingAudio[0] = bytes.subarray(length);
        }
        if (turn.pendingAudio.length) {
          playbackTimer = setTimeout(() => play(turn, playbackTickBytes), playbackTickMs);
        } else {
          stopPlayback();
          send({ type: 'turn.completed', turnId: turn.id });
        }
      } catch {
        finish(1011, 'relay_error', 'The call was interrupted. Please reconnect.');
      }
    }
    function finish(code: number, error?: string, message?: string) {
      if (closed) return;
      if (error && server.readyState === WebSocket.OPEN) {
        try { send({ type: 'error', code: error, message }); } catch { /* The peer disconnected. */ }
      }
      closed = true;
      clearTimeout(timer);
      stopPlayback();
      disposeProvider?.();
      close(server, code, 'Live Talk ended');
      close(upstream, 1000, 'Live Talk ended');
    }
    const finishCaption = (turn: Turn, role: 'user' | 'assistant') => {
      const caption = turn.captions[role];
      if (caption) send({ type: 'transcript', turnId: turn.id, role, text: caption, final: true });
      delete turn.captions[role];
    };
    const relay: Relay = {
      async transcribeInput(file, signal) {
        const result = await transcribeVoice(env, file, file.type, {
          signal: AbortSignal.any([signal, AbortSignal.timeout(4500)]),
        });
        return result.transcript;
      },
      unavailable(reason) {
        console.warn(JSON.stringify({ event: 'live_relay_turn_failed', reason }));
        finish(1011, 'provider_unavailable', 'The voice service disconnected. Please reconnect.');
      },
      begin() {
        if (playback) relay.interrupt(playback);
        const turn: Turn = {
          id: crypto.randomUUID(), audioBytes: 0, playingBytes: 0, pendingAudio: [],
          userScreened: false, completed: false, interrupted: false, captions: {},
        };
        send({ type: 'turn.started', turnId: turn.id });
        return turn;
      },
      transcript(turn, role, text, final = false) {
        if (closed || (role === 'assistant' && (turn.interrupted || turn.completed))) return;
        const caption = final && text ? text : (turn.captions[role] ?? '') + text;
        if (caption.length > 16_000) throw new Error('Provider transcript too large');
        turn.captions[role] = caption;
        if (role === 'assistant') return;
        const emergency = crisisReply(caption, language ?? 'en') ??
          medicalEmergencyReply(caption, language ?? 'en');
        if (emergency) {
          send({ type: 'safety.stop', guidance: emergency.reply });
          finish(1000);
        } else if (final) {
          turn.userScreened ||= Boolean(caption.trim());
          finishCaption(turn, role);
        } else if (text) {
          send({ type: 'transcript', turnId: turn.id, role, text, final: false });
        }
      },
      audio(turn, data) {
        if (closed || turn.interrupted || turn.completed) return;
        if (data.length > 1_024_000 || !/^[A-Za-z0-9+/]+={0,2}$/.test(data))
          throw new Error('Invalid provider audio');
        const bytes = Buffer.from(data, 'base64');
        if (!bytes.length || bytes.length % 2) throw new Error('Invalid provider audio');
        turn.playingBytes += bytes.length;
        if (turn.playingBytes > maxReplyBytes) {
          console.warn(JSON.stringify({ event: 'live_relay_turn_failed', reason: 'reply_audio_limit' }));
          send({ type: 'safety.stop' });
          finish(1000);
          return;
        }
        turn.pendingAudio.push(bytes);
      },
      complete(turn) {
        if (closed || turn.completed || turn.interrupted) return;
        turn.completed = true;
        const spoken = turn.captions.assistant?.trim();
        const stopReason = turn.pendingAudio.length && !turn.userScreened ? 'input_not_verified'
          : turn.pendingAudio.length && !spoken ? 'missing_output_transcript'
          : spoken && isUnsafeLiveSpeech(spoken) ? 'unsafe_output' : undefined;
        if (stopReason) {
          console.warn(JSON.stringify({ event: 'live_relay_turn_failed', reason: stopReason }));
          turn.pendingAudio.length = 0;
          send({ type: 'safety.stop' });
          finish(1000);
          return;
        }
        finishCaption(turn, 'assistant');
        playback = turn;
        play(turn, playbackLeadBytes);
      },
      interrupt(turn) {
        if (turn.interrupted) return;
        turn.interrupted = true;
        if (playback === turn) stopPlayback();
        turn.pendingAudio.length = 0;
        delete turn.captions.assistant;
        send({ type: 'turn.interrupted', turnId: turn.id });
      },
    };
    const adapter = provider.attach(event => upstream.send(JSON.stringify(event)), relay);
    disposeProvider = adapter.dispose;
    server.addEventListener('message', event => {
      if (closed) return;
      try {
        if (event.data instanceof ArrayBuffer) {
          receivedBytes += event.data.byteLength;
          if (!event.data.byteLength || event.data.byteLength % 2 ||
              event.data.byteLength > frameBytes || receivedBytes > 32_000 * sessionMs / 1000) {
            finish(1008, 'invalid_audio', 'The microphone audio could not be processed.');
            return;
          }
          adapter.audio(event.data);
          return;
        }
        const command = typeof event.data === 'string' && event.data.length <= 1024 && ++controls <= 2000
          ? clientControl.safeParse(readEvent(event.data)) : undefined;
        if (!command?.success) {
          finish(1008, 'invalid_event', 'The call received an unsupported message.');
          return;
        }
        const data = command.data;
        if (data.type === 'activity.start') adapter.start();
        else if (data.type === 'activity.end') adapter.end();
        else adapter.interrupt(data.turnId, data.playedMs);
      } catch {
        finish(1011, 'relay_error', 'The call was interrupted. Please reconnect.');
      }
    });
    upstream.addEventListener('message', event => {
      if (closed) return;
      try { adapter.receive(readEvent(event.data)); }
      catch { finish(1011, 'provider_unavailable', 'The voice service disconnected. Please reconnect.'); }
    });
    const providerClosed = () => finish(1011, 'provider_unavailable', 'The voice service disconnected. Please reconnect.');
    upstream.addEventListener('close', providerClosed);
    upstream.addEventListener('error', providerClosed);
    server.addEventListener('close', () => finish(1000));
    server.addEventListener('error', () => finish(1011));
    send({ type: 'ready', protocol: 1, activityDetection: 'manual' });
    return new Response(null, { status: 101, webSocket: client, headers: { 'Cache-Control': 'no-store' } });
  }
  return Response.json({ error: 'Live Talk unavailable' }, { status: 503, headers: { 'Cache-Control': 'no-store' } });
}
