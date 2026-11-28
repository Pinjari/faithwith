import { Buffer } from 'node:buffer';
import type { Turn, VoiceProvider } from './protocol';

const pcm = { type: 'audio/pcm', rate: 24000 };

export function openAiVoice(key: string, model: string, instructions: string): VoiceProvider {
  const url = new URL('https://api.openai.com/v1/realtime');
  url.searchParams.set('model', model);
  return {
    url: url.href,
    headers: { Authorization: 'Bearer ' + key },
    setup: {
      type: 'session.update',
      session: {
        type: 'realtime', instructions, output_modalities: ['audio'],
        audio: {
          input: { format: pcm, turn_detection: null, transcription: { model: 'gpt-realtime-whisper' } },
          output: { format: pcm, voice: 'marin' },
        },
      },
    },
    ready: event => event.type === 'session.updated',
    attach(send, relay) {
      let input: Turn | undefined;
      let output: Turn | undefined;
      let pending: Turn | undefined;
      let responseId: string | undefined;
      let committed: Turn | undefined;
      let previousSample: number | undefined;
      let oddSample = false;
      let cancelSent = false;
      const transcripts = new Map<string, Turn>();
      let lastAudio: { turn: Turn; item: string; contentIndex: number } | undefined;

      function submit(turn: Turn) {
        if (turn.audioBytes <= 3200) {
          send({ type: 'input_audio_buffer.clear' });
          relay.interrupt(turn);
          return;
        }
        committed = output = turn;
        send({ type: 'input_audio_buffer.commit' });
        send({ type: 'response.create' });
      }
      function stopOutput() {
        if (!output) return;
        relay.interrupt(output);
        if (responseId && !cancelSent) {
          send({ type: 'response.cancel', response_id: responseId });
          cancelSent = true;
        }
      }
      return {
        start() {
          if (input || pending) return;
          stopOutput();
          previousSample = undefined;
          oddSample = false;
          input = relay.begin();
        },
        end() {
          if (!input) return;
          if (output) pending = input;
          else submit(input);
          input = undefined;
        },
        audio(bytes) {
          if (!input) return;
          input.audioBytes += bytes.byteLength;
          const source = new DataView(bytes);
          const converted = Buffer.allocUnsafe(Math.ceil(bytes.byteLength * 1.5) + 2);
          let offset = 0;
          // Resample 16 kHz to 24 kHz with linear interpolation across frame boundaries.
          for (let i = 0; i < bytes.byteLength; i += 2) {
            const sample = source.getInt16(i, true);
            if (previousSample !== undefined) {
              const interpolated = oddSample ? (previousSample + 2 * sample) / 3 : (2 * previousSample + sample) / 3;
              converted.writeInt16LE(Math.round(interpolated), offset);
              offset += 2;
            }
            if (!oddSample) {
              converted.writeInt16LE(sample, offset);
              offset += 2;
            }
            previousSample = sample;
            oddSample = !oddSample;
          }
          if (offset) send({ type: 'input_audio_buffer.append', audio: converted.subarray(0, offset).toString('base64') });
        },
        interrupt(turnId, playedMs) {
          if (output?.id === turnId) stopOutput();
          if (lastAudio?.turn.id !== turnId) return;
          const { turn, item, contentIndex } = lastAudio;
          relay.interrupt(turn);
          send({ type: 'conversation.item.truncate', item_id: item, content_index: contentIndex,
            audio_end_ms: Math.min(playedMs, Math.floor(turn.playingBytes / 48)) });
          lastAudio = undefined;
        },
        receive(event) {
          const itemId = typeof event.item_id === 'string' ? event.item_id : undefined;
          if (event.type === 'error') {
            const code = (event.error as { code?: unknown } | undefined)?.code;
            if (code === 'response_cancel_not_active') return;
            throw new Error('OpenAI session failed');
          }
          if (event.type === 'input_audio_buffer.committed' && itemId && committed) {
            if (transcripts.size >= 16) transcripts.delete(transcripts.keys().next().value!);
            transcripts.set(itemId, committed);
            committed = undefined;
          }
          if (itemId && typeof event.type === 'string' &&
              event.type.startsWith('conversation.item.input_audio_transcription.')) {
            const turn = transcripts.get(itemId);
            if (turn && event.type.endsWith('.delta') && typeof event.delta === 'string')
              relay.transcript(turn, 'user', event.delta);
            if (turn && event.type.endsWith('.completed') && typeof event.transcript === 'string')
              relay.transcript(turn, 'user', event.transcript, true);
            if (!event.type.endsWith('.delta')) transcripts.delete(itemId);
          }
          if (!output) return;
          if (event.type === 'response.created') {
            const response = event.response as { id?: unknown } | undefined;
            if (typeof response?.id !== 'string') throw new Error('Missing OpenAI response ID');
            responseId = response.id;
            if (output.interrupted) stopOutput();
          } else if (event.type === 'response.done') {
            const response = event.response as { id?: unknown; status?: unknown } | undefined;
            if (!responseId || response?.id !== responseId) return;
            if (response.status !== 'completed' && !output.interrupted) throw new Error('OpenAI turn failed');
            relay.complete(output);
            output = undefined;
            responseId = undefined;
            cancelSent = false;
            if (pending) {
              submit(pending);
              pending = undefined;
            }
          } else if (responseId && event.response_id === responseId && !output.interrupted) {
            if (event.type === 'response.output_audio.delta' && typeof event.delta === 'string' && itemId &&
                typeof event.content_index === 'number') {
              lastAudio = { turn: output, item: itemId, contentIndex: event.content_index };
              relay.audio(output, event.delta);
            }
            if (event.type === 'response.output_audio_transcript.delta' && typeof event.delta === 'string')
              relay.transcript(output, 'assistant', event.delta);
            if (event.type === 'response.output_audio_transcript.done' && typeof event.transcript === 'string')
              relay.transcript(output, 'assistant', event.transcript, true);
          }
        },
      };
    },
  };
}
