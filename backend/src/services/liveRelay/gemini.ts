import { Buffer } from 'node:buffer';
import { z } from 'zod';
import { geminiLiveSetup, type liveCallVoice } from '../liveCall';
import type { Turn, VoiceProvider } from './protocol';

const finalTranscriptGraceMs = 1500;
const transcript = z.object({ text: z.string().optional(), finished: z.boolean().optional() });
const content = z.object({
  modelTurn: z.object({
    parts: z.array(z.object({ inlineData: z.object({ data: z.string(), mimeType: z.string() }).optional() })),
  }).optional(),
  inputTranscription: transcript.optional(),
  outputTranscription: transcript.optional(),
  interrupted: z.boolean().optional(),
  turnComplete: z.boolean().optional(),
});

export function geminiVoice(apiKey: string, model: string, instructions: string,
  voice: z.output<typeof liveCallVoice>): VoiceProvider {
  const url = new URL('https://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent');
  url.searchParams.set('key', apiKey);
  return {
    url: url.href,
    headers: {},
    setup: { setup: geminiLiveSetup(model, instructions, true, voice) },
    ready: event => event.setupComplete != null,
    attach(send, relay) {
      let input: Turn | undefined;
      let output: Turn | undefined;
      let pending: Turn | undefined;
      let latestInput: Turn | undefined;
      let lastOutput: Turn | undefined;
      let activityOpen = false;
      let finalTranscriptTimer: ReturnType<typeof setTimeout> | undefined;

      function stopWaitingForTranscript() {
        clearTimeout(finalTranscriptTimer);
        finalTranscriptTimer = undefined;
      }

      function finishOutput(turn: Turn) {
        stopWaitingForTranscript();
        relay.complete(turn);
        output = undefined;
        if (pending) {
          submit(pending);
          pending = undefined;
        }
      }

      function submit(turn: Turn) {
        output = turn;
        lastOutput = turn;
        activityOpen = false;
        send({ realtimeInput: { activityEnd: {} } });
      }
      function openActivity() {
        if (activityOpen) return;
        activityOpen = true;
        send({ realtimeInput: { activityStart: {} } });
      }
      function start() {
        if (input || pending) return;
        if (output) relay.interrupt(output);
        if (latestInput && finalTranscriptTimer === undefined) relay.transcript(latestInput, 'user', '', true);
        input = relay.begin();
        latestInput = input;
        openActivity();
      }
      return {
        start,
        dispose: stopWaitingForTranscript,
        end() {
          if (!input) return;
          if (output) pending = input;
          else submit(input);
          input = undefined;
        },
        audio(bytes) {
          if (!input) return;
          input.audioBytes += bytes.byteLength;
          send({ realtimeInput: { audio: { mimeType: 'audio/pcm;rate=16000', data: Buffer.from(bytes).toString('base64') } } });
        },
        interrupt(turnId) {
          if (lastOutput?.id !== turnId || lastOutput.interrupted) return;
          relay.interrupt(lastOutput);
          if (output === lastOutput) openActivity();
        },
        receive(event) {
          if (event.error || event.goAway) throw new Error('Gemini session ended');
          if (!event.serverContent) return;
          const value = content.parse(event.serverContent);
          const user = value.inputTranscription;
          const userTurn = finalTranscriptTimer === undefined ? latestInput : output;
          if (userTurn && user) {
            relay.transcript(userTurn, 'user', user.text ?? '');
            if (user.finished) {
              relay.transcript(userTurn, 'user', '', true);
              if (userTurn === output && userTurn.userScreened && finalTranscriptTimer !== undefined) {
                finishOutput(userTurn);
                return;
              }
            }
          }
          if (!output) return;
          if (value.interrupted) relay.interrupt(output);
          if (!output.interrupted) {
            for (const part of value.modelTurn?.parts ?? []) {
              const audio = part.inlineData;
              if (!audio) continue;
              if (!/^audio\/(?:pcm|l16)(?:;\s*rate=24000)?$/i.test(audio.mimeType))
                throw new Error('Unexpected Gemini audio format');
              relay.audio(output, audio.data);
            }
            const assistant = value.outputTranscription;
            if (assistant) {
              relay.transcript(output, 'assistant', assistant.text ?? '');
              if (assistant.finished) relay.transcript(output, 'assistant', '', true);
            }
          }
          if (value.turnComplete && finalTranscriptTimer === undefined) {
            // Gemini delivers the input transcript independently of the audio turn.
            if (output.pendingAudio.length && !output.userScreened) {
              finalTranscriptTimer = setTimeout(() => relay.unavailable('input_transcript_timeout'), finalTranscriptGraceMs);
            } else {
              finishOutput(output);
            }
          }
        },
      };
    },
  };
}
