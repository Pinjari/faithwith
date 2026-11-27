import { z } from 'zod';
import type { Env } from '../index';
import { passageCandidates, resolvePassage } from './bsb';
import { gatewayPost } from './gemini';

export interface Passage {
  id: string;
  translation: 'BSB';
  reference: string;
  text: string;
}

const greetings = new Set([
  'hi', 'hey', 'hello', 'good morning', 'good evening', 'amen', 'thanks', 'thank you',
  'hola', 'buenos días', 'gracias', 'amén', 'olá', 'oi', 'obrigado', 'obrigada', 'amém',
  'bonjour', 'salut', 'merci', 'kumusta', 'kamusta', 'salamat', 'नमस्ते', 'धन्यवाद',
  'namaste', 'asante', 'habari', 'amina',
]);
const embedding = z.object({ embedding: z.object({ values: z.array(z.number().finite()).length(384) }) });
const passage = z.object({
  translation: z.literal('BSB'),
  reference: z.string().max(100).regex(/^(?:[1-3] )?[A-Za-z]+(?: [A-Za-z]+)* [1-9]\d{0,2}:[1-9]\d{0,2}(?:[-–](?:[1-9]\d{0,2}:)?[1-9]\d{0,2})?$/),
  text: z.string().trim().min(1).max(10_240),
});

export function localScripturePassages(message: string): Passage[] {
  const text = message.normalize('NFKC');
  const references = passageCandidates(text);
  if (!references.length && !/\d+\s*:\s*\d+/.test(text)) {
    if (/\b(?:anxious|anxiety|worry|worried|worries)\b/i.test(text)) references.push('Philippians 4:6-7');
    else if (/\b(?:grief|grieving|bereavement)\b/i.test(text)) references.push('Psalm 23:1-4');
    else if (/\b(?:weary|burdened|exhausted)\b/i.test(text)) references.push('Matthew 11:28-30');
  }
  return references.flatMap(reference => {
    const result = resolvePassage(reference);
    if (!result.verified) return [];
    return [{ id: `local:${result.reference}`, translation: result.translation, reference: result.reference, text: result.text }];
  });
}

export async function retrievePassages(env: Env, message: string, mood?: string, signal?: AbortSignal): Promise<Passage[]> {
  if (env.USE_RAG !== 'true') return [];
  const words = message.normalize('NFKC').toLowerCase().replace(/[\p{P}\p{S}]/gu, ' ').trim().replace(/\s+/g, ' ');
  if ((!mood || mood === 'calm') && (!words || greetings.has(words))) return [];

  try {
    const response = await gatewayPost(env, env.EMBEDDING_MODEL, 'embedContent', {
      model: `models/${env.EMBEDDING_MODEL}`,
      content: { parts: [{ text: mood ? `Mood: ${mood}\n${message}` : message }] },
      taskType: 'RETRIEVAL_QUERY',
      outputDimensionality: 384,
    }, signal);
    const { values } = embedding.parse(response).embedding;
    // The cosine index normalizes for vector magnitude.
    if (!values.some(value => value !== 0)) throw new Error('Empty query vector');
    const { matches } = await env.VECTORIZE.query(values, { topK: 4, returnMetadata: 'all' });
    return matches.flatMap(({ id, metadata }) => {
      const parsed = passage.safeParse(metadata);
      return parsed.success ? [{ id, ...parsed.data }] : [];
    });
  } catch {
    signal?.throwIfAborted();
    console.warn('Scripture retrieval unavailable');
    return [];
  }
}
