import { Buffer } from 'node:buffer';
import { z } from 'zod';
import { geminiLiveSetup, type liveCallVoice } from '../liveCall';
import type { Turn, VoiceProvider } from './protocol';

const finalTranscriptGraceMs = 1500;
const pcmBytesPerSecond = 32_000;
const minVerificationBytes = pcmBytesPerSecond / 10;
const maxVerificationBytes = pcmBytesPerSecond * 30;

function inputWav(frames: ArrayBuffer[], length: number) {
  const header = Buffer.alloc(44);
  header.write('RIFF', 0);
  header.writeUInt32LE(36 + length, 4);
  header.write('WAVEfmt ', 8);
  header.writeUInt32LE(16, 16);
  header.writeUInt16LE(1, 20);
  header.writeUInt16LE(1, 22);
  header.writeUInt32LE(16_000, 24);
  header.writeUInt32LE(pcmBytesPerSecond, 28);
  header.writeUInt16LE(2, 32);
  header.writeUInt16LE(16, 34);
  header.write('data', 36);
  header.writeUInt32LE(length, 40);
  return new File([new Uint8Array(header), ...frames], 'live-input.wav', { type: 'audio/wav' });
}
const transcript = z.object({ text: z.string().optional(), finished: z.boolean().optional() });
const content = z.object({
  modelTurn: z.object({
    parts: z.array(z.object({ inlineData: z.object({ data: z.string(), mimeType: z.string() }).optional() })),
  }).optional(),
  inputTranscription: transcript.optional(),
  outputTranscription: transcript.optional(),
  interrupted: z.boolean().optional(),
  generationComplete: z.boolean().optional(),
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
      let providerTurnEnded = false;
      const verificationAudio = new WeakMap<Turn, ArrayBuffer[]>();
      const needsIndependentTranscript = new WeakSet<Turn>();
      let finalTranscriptTimer: ReturnType<typeof setTimeout> | undefined;
      let verification: AbortController | undefined;

      function stopWaitingForTranscript() {
        clearTimeout(finalTranscriptTimer);
        finalTranscriptTimer = undefined;
        verification?.abort();
        verification = undefined;
      }

      async function verifyInput(turn: Turn) {
        const frames = verificationAudio.get(turn);
        verificationAudio.delete(turn);
        if (!frames || turn.audioBytes < minVerificationBytes) {
          relay.unavailable('input_transcript_timeout');
          return;
        }

        const controller = verification = new AbortController();
        try {
          const transcript = await relay.transcribeInput(inputWav(frames, turn.audioBytes), controller.signal);
          if (controller.signal.aborted) return;
          if (!transcript) {
            relay.unavailable('input_verification_failed');
            return;
          }
          relay.transcript(turn, 'user', transcript, true);
          if (!controller.signal.aborted) finishOutput(turn);
        } catch {
          if (!controller.signal.aborted) relay.unavailable('input_verification_failed');
        }
      }

      function finishOutput(turn: Turn) {
        stopWaitingForTranscript();
        verificationAudio.delete(turn);
        relay.complete(turn);
        advanceOutput();
      }

      function advanceOutput() {
        if (!providerTurnEnded || (!output?.completed && !output?.interrupted)) return;
        stopWaitingForTranscript();
        output = undefined;
        if (pending) {
          submit(pending);
          pending = undefined;
        }
      }

      function submit(turn: Turn) {
        output = turn;
        providerTurnEnded = false;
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
        if (output) {
          stopWaitingForTranscript();
          relay.interrupt(output);
        }
        input = relay.begin();
        // Gemini input events have no turn ID, so a late marker may belong to a previous utterance.
        if (latestInput && !latestInput.userScreened) needsIndependentTranscript.add(input);
        verificationAudio.set(input, []);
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
          if (input.audioBytes <= maxVerificationBytes) verificationAudio.get(input)?.push(bytes);
          else verificationAudio.delete(input);
          send({ realtimeInput: { audio: { mimeType: 'audio/pcm;rate=16000', data: Buffer.from(bytes).toString('base64') } } });
        },
        interrupt(turnId) {
          if (lastOutput?.id !== turnId || lastOutput.interrupted) return;
          relay.interrupt(lastOutput);
          if (output === lastOutput) {
            stopWaitingForTranscript();
            openActivity();
          }
        },
        receive(event) {
          if (event.error || event.goAway) throw new Error('Gemini session ended');
          if (!event.serverContent) return;
          const value = content.parse(event.serverContent);
          if (output && value.turnComplete) providerTurnEnded = true;
          if (output && value.interrupted) {
            stopWaitingForTranscript();
            relay.interrupt(output);
          }
          const user = value.inputTranscription;
          const userTurn = finalTranscriptTimer === undefined ? latestInput : output;
          if (userTurn && user) {
            relay.transcript(userTurn, 'user', user.text ?? '');
            if (user.finished && !needsIndependentTranscript.has(userTurn)) {
              relay.transcript(userTurn, 'user', '', true);
              if (userTurn === output && userTurn.userScreened && finalTranscriptTimer !== undefined) {
                finishOutput(userTurn);
                return;
              }
            }
          }
          if (!output) return;
          if (output.completed || output.interrupted) {
            advanceOutput();
            return;
          }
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
          if ((value.generationComplete || value.turnComplete) && finalTranscriptTimer === undefined) {
            // Output transcription is complete at generationComplete; input can still arrive later.
            if (output.pendingAudio.length && !output.userScreened) {
              const turn = output;
              finalTranscriptTimer = setTimeout(() => void verifyInput(turn), finalTranscriptGraceMs);
            } else {
              finishOutput(output);
            }
          }
        },
      };
    },
  };
}
