/**
 * Public-Domain Berean Standard Bible (BSB - CC0) Pericope Ingestion Script
 * for Cloudflare Vectorize (384 dimensions).
 *
 * WHY PERICOPE CHUNKING (3-6 verses per vector)?
 * - Keeps the entire 66-book Bible (~31,102 verses) to ~6,000 passage chunks (~2.3M dims),
 *   comfortably under Cloudflare Vectorize's 5M free stored-dimension limit.
 * - Preserves full paragraph context so the AI never quotes isolated verses out of context.
 *
 * Usage:
 *   1. Prepare `data/bsb_pericopes.json` (sourced from CC0 BSB data or bible.helloao.org)
 *      Format:
 *      [
 *        {
 *          "id": "bsb_php_4_4_9",
 *          "translation": "BSB",
 *          "book": "Philippians",
 *          "reference": "Philippians 4:4-9",
 *          "heading": "Rejoice in the Lord",
 *          "topics": "anxiety,peace,prayer,gratitude",
 *          "text": "Rejoice in the Lord always. I will say it again: Rejoice! ..."
 *        }
 *      ]
 *   2. Run:
 *      Export AI_GATEWAY_BASE_URL (same as the Worker), GEMINI_API_KEY, CF_ACCOUNT_ID,
 *      CF_API_TOKEN (Vectorize Write), and CF_AIG_TOKEN for authenticated gateways.
 *      From backend/: node --env-file=.dev.vars scripts/ingest_bible_pericopes.mjs
 */

import fs from 'node:fs';

const GEMINI_API_KEY = process.env.GEMINI_API_KEY;
const CF_ACCOUNT_ID = process.env.CF_ACCOUNT_ID;
const CF_API_TOKEN = process.env.CF_API_TOKEN;
const INDEX_NAME = process.env.VECTORIZE_INDEX || 'bible-rag';
const DIMENSIONS = 384;
const MODEL = process.env.EMBEDDING_MODEL || 'gemini-embedding-001';
const gateway = process.env.AI_GATEWAY_BASE_URL?.replace(/\/$/, '');

if (!GEMINI_API_KEY || !CF_ACCOUNT_ID || !CF_API_TOKEN ||
    !/^https:\/\/gateway\.ai\.cloudflare\.com\/v1\/[a-f\d]{32}\/[a-z0-9-]+\/google-ai-studio$/.test(gateway ?? '')) {
  console.error('Configure AI_GATEWAY_BASE_URL, GEMINI_API_KEY, CF_ACCOUNT_ID and CF_API_TOKEN');
  process.exit(1);
}

async function embedPassage(passage) {
  const input = `${passage.reference} (${passage.heading || ''}) [${passage.topics || ''}]: ${passage.text}`;
  const url = new URL(`${gateway}/v1beta/models/${encodeURIComponent(MODEL)}:embedContent`);
  url.searchParams.set('key', GEMINI_API_KEY);
  const res = await fetch(
    url,
    {
      method: 'POST',
      redirect: 'error',
      headers: {
        'Content-Type': 'application/json',
        'cf-aig-collect-log': 'false',
        'cf-aig-skip-cache': 'true',
        ...(process.env.CF_AIG_TOKEN && { 'cf-aig-authorization': `Bearer ${process.env.CF_AIG_TOKEN}` }),
      },
      body: JSON.stringify({
        model: `models/${MODEL}`,
        content: { parts: [{ text: input }] },
        taskType: 'RETRIEVAL_DOCUMENT',
        outputDimensionality: DIMENSIONS,
      }),
    }
  );
  if (!res.ok) throw new Error(`Embedding failed: HTTP ${res.status}`);
  const data = await res.json();
  const values = data.embedding?.values;
  if (!Array.isArray(values) || values.length !== DIMENSIONS || !values.every(Number.isFinite) ||
      !values.some(value => value !== 0)) throw new Error('Invalid passage embedding');
  return values;
}

async function upsertBatch(ndjsonLines) {
  const form = new FormData();
  form.append('vectors', new Blob([ndjsonLines.join('\n')], { type: 'application/x-ndjson' }), 'vectors.ndjson');
  const res = await fetch(
    `https://api.cloudflare.com/client/v4/accounts/${CF_ACCOUNT_ID}/vectorize/v2/indexes/${INDEX_NAME}/upsert`,
    {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${CF_API_TOKEN}`,
      },
      body: form,
    }
  );
  if (!res.ok) throw new Error(`Vectorize upsert failed: HTTP ${res.status}`);
  const mutation = await res.json();
  if (!mutation.success || !mutation.result?.mutationId) throw new Error('Vectorize did not enqueue this batch');
}

async function main() {
  const passages = JSON.parse(fs.readFileSync('data/bsb_pericopes.json', 'utf8'));
  if (!Array.isArray(passages) || !passages.length || passages.length * DIMENSIONS > 5_000_000) {
    throw new Error('Provide a nonempty pericope dataset within the 5M stored dimension budget');
  }
  const ids = new Set();
  for (const p of passages) {
    if (typeof p.id !== 'string' || !p.id || Buffer.byteLength(p.id) > 64 || ids.has(p.id) ||
        p.translation !== 'BSB' || typeof p.reference !== 'string' || !p.reference.trim() ||
        typeof p.text !== 'string' || !p.text.trim()) throw new Error('Invalid or duplicate BSB pericope');
    ids.add(p.id);
  }
  const batch = [];

  for (const p of passages) {
    const values = await embedPassage(p);
    batch.push(
      JSON.stringify({
        id: p.id,
        values,
        metadata: {
          translation: p.translation,
          book: p.book,
          reference: p.reference,
          heading: p.heading || '',
          topics: p.topics || '',
          text: p.text,
        },
      })
    );

    if (batch.length >= 50) {
      await upsertBatch(batch);
      console.log(`Enqueued ${batch.length} Bible pericopes`);
      batch.length = 0;
    }
  }

  if (batch.length > 0) {
    await upsertBatch(batch);
    console.log(`Enqueued final ${batch.length} Bible pericopes`);
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
