import assert from 'node:assert/strict';
import test from 'node:test';
import { localScripturePassages, retrievePassages } from '../src/services/rag.ts';

const env = {
  AI_GATEWAY_BASE_URL: 'https://gateway.ai.cloudflare.com/v1/0123456789abcdef0123456789abcdef/test/google-ai-studio',
  CF_AIG_TOKEN: 'fixture', GEMINI_API_KEY: 'fixture', EMBEDDING_MODEL: 'gemini-embedding-001',
  USE_RAG: 'true',
};

test('disabled RAG and complete greetings make no network requests', async t => {
  const calls = t.mock.method(globalThis, 'fetch', () => { throw Error('unexpected network'); });
  assert.deepEqual(await retrievePassages({ ...env, USE_RAG: 'false' }, 'Who is Paul?'), []);
  for (const greeting of ['  ¡Hola!  ', 'धन्यवाद 🙏', 'AMEN.']) {
    assert.deepEqual(await retrievePassages(env, greeting), []);
  }
  assert.equal(calls.mock.callCount(), 0);
});

test('local chat passages resolve supported references and a small set of topics', () => {
  const [worry] = localScripturePassages('What does the Bible say about my worries?');
  assert.equal(worry.reference, 'Philippians 4:6-7');
  assert.equal(worry.translation, 'BSB');
  assert.match(worry.text, /peace of God/);
  assert.deepEqual(localScripturePassages('Can you explain Philippians 4:6–7?'), [worry]);
  assert.deepEqual(localScripturePassages('Quote Micah 6:8 about my worries'), []);
  assert.deepEqual(localScripturePassages('Who is Paul?'), []);
});

test('mixed greetings and emotional check-ins retrieve full BSB metadata', async t => {
  const values = Array(384).fill(0.01);
  const calls = t.mock.method(globalThis, 'fetch', async (_url, init) => {
    const body = JSON.parse(init.body);
    assert.equal(body.outputDimensionality, 384);
    assert.equal(body.taskType, 'RETRIEVAL_QUERY');
    return Response.json({ embedding: { values } });
  });
  const good = { id: 'passage', translation: 'BSB', reference: 'John 1:1-4', text: 'Fixture passage.' };
  const rag = { ...env, VECTORIZE: { async query(vector, opts) {
    assert.deepEqual(vector, values);
    assert.deepEqual(opts, { topK: 4, returnMetadata: 'all' });
    return { matches: [ { id: 'passage', metadata: good },
      { id: 'different', metadata: { ...good, translation: 'KJV' } },
      { id: 'missing-text', metadata: { ...good, text: '   ' } } ] };
  } } };
  assert.deepEqual(await retrievePassages(rag, 'Hola, necesito ánimo.'), [good]);
  assert.deepEqual(await retrievePassages(rag, 'Hola', 'anxious'), [good]);
  assert.equal(calls.mock.callCount(), 2);
});

test('wrong-sized model output never reaches Vectorize', async t => {
  t.mock.method(globalThis, 'fetch', async () => Response.json({ embedding: { values: [0.123] } }));
  const query = t.mock.fn();
  assert.deepEqual(await retrievePassages({ ...env, VECTORIZE: { query } }, 'Who is Paul?'), []);
  assert.equal(query.mock.callCount(), 0);
});
