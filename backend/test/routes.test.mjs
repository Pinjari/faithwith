import assert from 'node:assert/strict';
import { generateKeyPairSync, randomUUID, sign } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import app from '../src/index.ts';
import { reviewedSuggestion } from '../src/services/chatSuggestions.ts';
import { providerEvents } from '../src/services/llm/response.ts';

test('serves the public privacy policy and terms without authentication', async () => {
  for (const [path, title] of [
    ['/privacy', 'Faith With — Privacy Policy'],
    ['/terms', 'Faith With — Terms of Use'],
  ]) {
    const response = await app.fetch(new Request('https://api.test' + path));
    assert.equal(response.status, 200, path);
    assert.match(response.headers.get('content-type'), /^text\/html(?:;|$)/i);
    const html = await response.text();
    assert.ok(html.includes(`<title>${title}</title>`), path);
    assert.ok(html.includes('support@niyatway.com'), path);
    assert.ok(!html.includes('{{'), path);
  }
});

// Apply every migration in order so tests run against the real schema.
function migrate(sqlite) {
  const dir = new URL('../migrations/', import.meta.url);
  for (const file of readdirSync(dir).filter(name => name.endsWith('.sql')).sort())
    sqlite.exec(readFileSync(new URL(file, dir), 'utf8'));
}

// Run the Worker's D1 statements against the starter migration, including batch rollback.
function localD1(sqlite) {
  function prepare(sql, args = []) {
    const statement = sqlite.prepare(sql);
    const execute = () => ({
      results: statement.all(...args),
      success: true,
      meta: { changes: sqlite.prepare('SELECT changes() AS n').get().n },
    });
    return {
      bind: (...values) => prepare(sql, values),
      first: async (column) => {
        const row = statement.get(...args);
        return (column ? row?.[column] : row) ?? null;
      },
      all: async () => execute(),
      run: async () => execute(),
      execute,
    };
  }
  return {
    prepare,
    async batch(statements) {
      sqlite.exec('BEGIN');
      try {
        const results = statements.map(s => s.execute());
        sqlite.exec('COMMIT');
        return results;
      } catch (error) {
        sqlite.exec('ROLLBACK');
        throw error;
      }
    },
  };
}

// The auth middleware caches the JWKS by `kid` for the life of the process, so every test in this file
// signs with one shared key instead of minting a new pair per test.
const localKeys = generateKeyPairSync('rsa', { modulusLength: 2048 });
const localJwk = { ...localKeys.publicKey.export({ format: 'jwk' }), kid: 'local', use: 'sig', alg: 'RS256' };
function localCredentials(uid, project) {
  const b64 = value => Buffer.from(JSON.stringify(value)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  const payload = { sub: uid, iss: 'https://securetoken.google.com/' + project, aud: project, auth_time: now, iat: now, exp: now + 3600 };
  const data = b64({ alg: 'RS256', kid: 'local' }) + '.' + b64(payload);
  return 'Bearer ' + data + '.' + sign('RSA-SHA256', Buffer.from(data), localKeys.privateKey).toString('base64url');
}

test('Live Call only provisions signed-in pilot sessions with server-owned instructions', async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrate(sqlite);
  const env = {
    DB: localD1(sqlite),
    FIREBASE_PROJECT_ID: 'sample-project', GEMINI_API_KEY: 'test-key',
    LIVE_CALL_MODEL: 'gemini-live-test', LIVE_CALL_TEST_UID: 'pilot',
  };
  let providerCalls = 0;
  let upstreamFailure = false;
  let realtimeInputConfig;
  let appliedVoice;
  t.mock.method(globalThis, 'fetch', async (input, init) => {
    if (new URL(input).hostname === 'www.googleapis.com') {
      return Response.json({ keys: [localJwk] }, { headers: { 'cache-control': 'public, max-age=3600' } });
    }
    providerCalls++;
    assert.equal(input, 'https://generativelanguage.googleapis.com/v1beta/auth_tokens');
    assert.equal(init.headers['x-goog-api-key'], 'test-key');
    assert.equal(init.redirect, 'manual');
    const setup = JSON.parse(init.body);
    assert.equal(setup.uses, 1);
    assert.equal(Date.parse(setup.expireTime) - Date.parse(setup.newSessionExpireTime), 240_000);
    assert.equal(setup.fieldMask, undefined);
    assert.equal(setup.bidiGenerateContentSetup.model, 'models/gemini-live-test');
    const instruction = setup.bidiGenerateContentSetup.systemInstruction.parts[0].text;
    assert.match(instruction, /warm, humble AI Christian companion/);
    assert.match(instruction, /default to one relevant Bible reference, even when the user does not ask for a citation/);
    assert.match(instruction, /chapter and verse aloud near the start of the answer/);
    assert.match(instruction, /Never guess a reference or read the verse text aloud/);
    assert.deepEqual(setup.bidiGenerateContentSetup.inputAudioTranscription, {});
    assert.deepEqual(setup.bidiGenerateContentSetup.outputAudioTranscription, {});
    realtimeInputConfig = setup.bidiGenerateContentSetup.realtimeInputConfig;
    appliedVoice = setup.bidiGenerateContentSetup.generationConfig.speechConfig.voiceConfig.prebuiltVoiceConfig.voiceName;
    if (upstreamFailure) return new Response('private provider diagnostics', { status: 403 });
    return Response.json({ name: 'auth_tokens/pilot-token', debug: 'private provider diagnostics' });
  });
  const request = (uid, bindings = env, query = '') => app.fetch(new Request('https://api.test/v1/live-call/session' + query, {
    method: 'POST', headers: uid ? { Authorization: localCredentials(uid, env.FIREBASE_PROJECT_ID) } : {},
  }), bindings);
  assert.equal((await request()).status, 401);
  assert.equal((await request('other-user')).status, 404);
  assert.equal((await request('ios-tester', { ...env, LIVE_CALL_PILOT_UIDS: ', ios-tester-extra, ' })).status, 404);
  assert.equal((await request('pilot', { ...env, LIVE_CALL_MODEL: undefined })).status, 404);
  assert.equal(providerCalls, 0);

  const session = await request('pilot');
  assert.equal(session.status, 200);
  assert.equal(session.headers.get('Cache-Control'), 'no-store');
  const { token, model, newSessionExpireTime, expireTime, voice, ...rest } = await session.json();
  assert.equal(token, 'auth_tokens/pilot-token');
  assert.equal(model, 'gemini-live-test');
  assert.equal(Date.parse(expireTime) - Date.parse(newSessionExpireTime), 240_000);
  assert.deepEqual(rest, {});
  assert.equal(voice, 'Sulafat');
  assert.equal(appliedVoice, 'Sulafat');
  const expandedPilot = { ...env, LIVE_CALL_PILOT_UIDS: ', ios-tester , second-tester,',
    LIVE_CALL_ADDITIONAL_PILOT_UID: 'additional-tester' };
  assert.equal((await request('pilot', expandedPilot)).status, 200);
  assert.equal((await request('ios-tester', expandedPilot)).status, 200);
  const relay = uid => app.fetch(new Request('https://api.test/v1/live-call/relay', {
    headers: { Authorization: localCredentials(uid, env.FIREBASE_PROJECT_ID) },
  }), expandedPilot);
  assert.equal((await relay('ios-tester')).status, 426);
  assert.equal((await relay('additional-tester')).status, 426);
  assert.equal((await relay('other-user')).status, 404);
  const selected = await request('pilot', env, '?voice=Achernar');
  assert.equal((await selected.json()).voice, 'Achernar');
  assert.equal(appliedVoice, 'Achernar');
  const callsBeforeInvalidVoice = providerCalls;
  assert.equal((await request('pilot', env, '?voice=invalid')).status, 400);
  assert.equal((await request('pilot', env, '?voice=Sulafat&voice=Charon')).status, 400);
  assert.equal(providerCalls, callsBeforeInvalidVoice);
  assert.equal(realtimeInputConfig, undefined);

  const manual = '?activityDetection=manual';
  const enabled = { ...env, LIVE_CALL_MANUAL_ACTIVITY: 'true' };
  assert.equal((await (await request('pilot', env, manual)).json()).activityDetection, undefined);
  assert.equal((await (await request('pilot', enabled)).json()).activityDetection, undefined);
  assert.equal(realtimeInputConfig, undefined);
  const manualSession = await request('pilot', enabled, manual);
  assert.equal(manualSession.status, 200);
  assert.equal((await manualSession.json()).activityDetection, 'manual');
  assert.deepEqual(realtimeInputConfig, {
    automaticActivityDetection: { disabled: true },
    activityHandling: 'START_OF_ACTIVITY_INTERRUPTS',
  });
  upstreamFailure = true;
  const error = await request('pilot');
  assert.equal(error.status, 503);
  assert.deepEqual(await error.json(), { error: 'Service unavailable' });
  upstreamFailure = false;
  sqlite.prepare("UPDATE live_call_usage SET starts=9 WHERE user_id='pilot'").run();
  const callsBeforeLimit = providerCalls;
  const attempts = await Promise.all([request('pilot'), request('pilot')]);
  assert.deepEqual(attempts.map(attempt => attempt.status).sort(), [200, 429]);
  const limited = attempts.find(attempt => attempt.status === 429);
  assert.equal((await limited.json()).code, 'live_call_quota');
  assert.ok(Number(limited.headers.get('Retry-After')) > 0);
  assert.equal(providerCalls, callsBeforeLimit + 1);
  assert.equal((await request('ios-tester', expandedPilot)).status, 200);
  sqlite.prepare("DELETE FROM users WHERE id='pilot'").run();
  assert.equal(sqlite.prepare("SELECT count(*) AS remaining FROM live_call_usage WHERE user_id='pilot'").get().remaining, 0);
});

test('Live Call session defaults system instruction to user preferred_language when DB is present', async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrate(sqlite);
  const env = {
    DB: localD1(sqlite), FIREBASE_PROJECT_ID: 'sample-project', GEMINI_API_KEY: 'test-key',
    LIVE_CALL_MODEL: 'gemini-live-test', LIVE_CALL_TEST_UID: 'pilot',
  };
  let capturedInstruction = '';
  t.mock.method(globalThis, 'fetch', async (input, init) => {
    if (new URL(input).hostname === 'www.googleapis.com') return Response.json({ keys: [localJwk] });
    const setup = JSON.parse(init.body);
    capturedInstruction = setup.bidiGenerateContentSetup.systemInstruction.parts[0].text;
    return Response.json({ name: 'auth_tokens/pilot-lang-token' });
  });
  const headers = { Authorization: localCredentials('pilot', env.FIREBASE_PROJECT_ID), 'content-type': 'application/json' };
  const putProfile = await app.fetch(new Request('https://api.test/v1/profile', {
    method: 'PUT',
    headers,
    body: JSON.stringify({ displayName: 'Example', preferredLanguage: 'es', denomination: 'orthodox', preferredTranslation: 'BSB' }),
  }), env);
  assert.equal(putProfile.status, 200);

  const session = await app.fetch(new Request('https://api.test/v1/live-call/session', {
    method: 'POST', headers: { Authorization: headers.Authorization },
  }), env);
  assert.equal(session.status, 200);
  assert.match(capturedInstruction, /Default to the user's selected language \(Spanish\) unless they speak to you in another language\./);
  assert.match(capturedInstruction, /ask one direct, optional question about their day/);
});

test('the Live Call pilot resolves four saved replies with a verified citation', async t => {
  const env = { FIREBASE_PROJECT_ID: 'sample-project', LIVE_CALL_MODEL: 'gemini-live-test', LIVE_CALL_TEST_UID: 'pilot' };
  t.mock.method(globalThis, 'fetch', async input => {
    assert.equal(new URL(input).hostname, 'www.googleapis.com');
    return Response.json({ keys: [localJwk] });
  });
  const request = (uid, message) => app.fetch(new Request('https://api.test/v1/live-call/reviewed-starter', {
    method: 'POST', headers: { Authorization: localCredentials(uid, env.FIREBASE_PROJECT_ID), 'content-type': 'application/json' },
    body: JSON.stringify({ message }),
  }), env);
  assert.equal((await request('other', 'What does the Bible say about worry and anxiety?')).status, 404);
  assert.equal((await request('pilot', 'What does the Bible say about worry and anxiety? This is an emergency.')).status, 204);
  const response = await request('pilot', 'what does the Bible say about worry and anxiety');
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('Cache-Control'), 'no-store');
  const { variants, citation } = await response.json();
  assert.equal(variants.length, 4);
  assert.equal(new Set(variants).size, 4);
  assert.deepEqual(citation, { reference: 'Philippians 4:6-7', translation: 'BSB' });
});

test('reviewed Live Call starts without a Gemini session and sends the four verified replies to Gemini text', async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrate(sqlite);
  const env = {
    DB: localD1(sqlite),
    FIREBASE_PROJECT_ID: 'sample-project', LIVE_CALL_MODEL: 'gemini-live-test',
    LIVE_CALL_TEST_UID: 'pilot', LIVE_CALL_MANUAL_ACTIVITY: 'true',
  };
  const message = 'What does the Bible say about worry and anxiety?';
  const reply = 'Even a short prayer can give you a moment to breathe. What feels hardest to set down today?';
  const generation = [];
  t.mock.method(globalThis, 'fetch', async (input, init) => {
    const url = new URL(input);
    if (url.hostname === 'www.googleapis.com') return Response.json({ keys: [localJwk] });
    assert.equal(url.hostname, 'gateway.ai.cloudflare.com');
    assert.match(url.pathname, /gemini-3\.5-flash-lite:generateContent$/);
    generation.push(JSON.parse(init.body));
    return Response.json({ candidates: [{ finishReason: 'STOP', content: { parts: [{ text: JSON.stringify({
      reply, crisis: false, needsPastoralCare: true, suggestedPrayer: null,
      detectedEmotion: 'calm', avatarExpression: 'calm', usedCitationIds: [],
    }) }] } }] });
  });
  const send = (path, uid, payload, bindings = env) => app.fetch(new Request('https://api.test/v1/live-call/' + path, {
    method: payload === undefined ? 'GET' : 'POST',
    headers: { 'content-type': 'application/json', Authorization: localCredentials(uid, env.FIREBASE_PROJECT_ID) },
    body: payload === undefined ? undefined : JSON.stringify(payload),
  }), bindings);
  assert.equal((await send('reviewed-starter', 'other')).status, 404);
  assert.deepEqual(await (await send('reviewed-starter', 'pilot')).json(), { manualActivity: true });
  const disabled = await send('reviewed-starter', 'pilot', undefined, {
    ...env, LIVE_CALL_MANUAL_ACTIVITY: 'false',
  });
  assert.deepEqual(await disabled.json(), { manualActivity: false });
  const saved = await (await send('reviewed-starter', 'pilot', { message })).json();
  const earlierReplies = saved.variants.toReversed();
  const payload = { message, earlierReplies };
  const withKey = { ...env, GEMINI_API_KEY: 'test-key',
    AI_GATEWAY_BASE_URL: 'https://gateway.ai.cloudflare.com/v1/test/test/google-ai-studio' };
  assert.equal((await send('reviewed-follow-up', 'other', payload, withKey)).status, 404);
  assert.equal((await send('reviewed-follow-up', 'pilot', {
    ...payload, earlierReplies: [earlierReplies[0], earlierReplies[0], ...earlierReplies.slice(2)],
  }, withKey)).status, 400);
  assert.equal(generation.length, 0);
  const followUp = await send('reviewed-follow-up', 'pilot', payload, withKey);
  assert.equal(followUp.status, 200);
  assert.deepEqual(await followUp.json(), { reply });
  assert.equal(generation.length, 1);
  const [request] = generation;
  const input = JSON.parse(request.contents[0].parts[0].text);
  assert.deepEqual(input.previousReviewedReplies, earlierReplies);
  assert.equal(input.RETRIEVED_SCRIPTURE.length, 1);
  assert.equal(input.RETRIEVED_SCRIPTURE[0].reference, 'Philippians 4:6-7');
  assert.equal(input.RETRIEVED_SCRIPTURE[0].translation, 'BSB');
  assert.match(input.RETRIEVED_SCRIPTURE[0].text, /prayer.*thanksgiving/);
  assert.match(request.systemInstruction.parts[0].text, /Treat a simple greeting/);
  assert.match(request.systemInstruction.parts[0].text, /Write for aloud delivery/);
});

test('signed-in reply reports are validated, owned, rate-limited and expire', async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrate(sqlite);
  const env = { DB: localD1(sqlite), FIREBASE_PROJECT_ID: 'sample-project' };
  sqlite.exec(`INSERT INTO users(id) VALUES ('owner'), ('other');
    INSERT INTO conversations(id,user_id) VALUES ('owned','owner'), ('foreign','other')`);
  const report = { source: 'chat', reason: 'unhelpful', reply: 'Synthetic reply.', citations: [], conversationId: 'owned' };
  const request = (uid, data, path = '/v1/feedback/report', method = 'POST') => app.fetch(new Request('https://api.test' + path, {
    method, headers: { 'content-type': 'application/json', ...(uid ? { Authorization: localCredentials(uid, env.FIREBASE_PROJECT_ID) } : {}) },
    ...(method === 'POST' ? { body: JSON.stringify(data) } : {}),
  }), env);
  assert.equal((await request(null, report)).status, 401);
  assert.equal((await request('owner', { ...report, userId: 'other' })).status, 400);
  assert.equal((await request('owner', { ...report, source: 'live_call' })).status, 400);
  assert.equal((await request('owner', { ...report, conversationId: 'foreign' })).status, 404);
  const created = await request('owner', report);
  assert.equal(created.status, 201);
  const { reportId } = await created.json();
  const row = sqlite.prepare('SELECT user_id,reply,conversation_id FROM reply_reports WHERE id=?').get(reportId);
  assert.deepEqual({ ...row }, { user_id: 'owner', reply: report.reply, conversation_id: 'owned' });
  const live = { ...report, source: 'live_call', conversationId: undefined };
  assert.equal((await request('new-user', live)).status, 201);
  for (let index = 0; index < 9; index++) assert.equal((await request('owner', live)).status, 201);
  assert.equal((await request('owner', report)).status, 429);
  assert.equal((await request('owner', undefined, '/v1/chat/history', 'DELETE')).status, 204);
  assert.equal(sqlite.prepare('SELECT 1 FROM reply_reports WHERE id=?').get(reportId), undefined);
  assert.equal(sqlite.prepare("SELECT count(*) AS n FROM reply_reports WHERE user_id='owner'").get().n, 9);
  sqlite.exec("UPDATE reply_reports SET created_at=datetime('now','-31 days') WHERE user_id='owner'");
  await app.scheduled({}, env);
  assert.equal(sqlite.prepare('SELECT count(*) AS n FROM reply_reports').get().n, 1);
});

test('Routes isolate accounts and enforce text and shared media limits before provider calls', async (t) => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrate(sqlite);
  const env = {
    DB: localD1(sqlite), FIREBASE_PROJECT_ID: 'sample-project',
    USE_RAG: 'false', FREE_DAILY_TEXT_LIMIT: '2', FREE_DAILY_MEDIA_LIMIT: '1',
    GEMINI_API_KEY: 'test-key', CF_AIG_TOKEN: 'test-token',
    AI_GATEWAY_BASE_URL: 'https://gateway.ai.cloudflare.com/v1/0123456789abcdef0123456789abcdef/test/google-ai-studio',
    MODEL_FAST: 'gemini-fast', MODEL_DEEP: 'gemini-deep',
  };
  const jwk = localJwk;
  const credentials = uid => localCredentials(uid, env.FIREBASE_PROJECT_ID);
  const alice = credentials('alice'), bob = credentials('bob');
  let providerCalls = 0, providerOffline = false, spoken = 'Hello.';
  let photoText = 'Psalm 23. The LORD is my shepherd.', photoReference = 'Psalm 23:1', photoCitation = false;
  t.mock.method(globalThis, 'fetch', async (input, init) => {
    const url = new URL(input instanceof Request ? input.url : input);
    if (url.hostname === 'www.googleapis.com') {
      return Response.json({ keys: [jwk] }, { headers: { 'cache-control': 'public, max-age=3600' } });
    }
    assert.equal(url.origin + url.pathname.slice(0, url.pathname.indexOf('/v1beta/')), env.AI_GATEWAY_BASE_URL);
    assert.match(url.pathname, /:generateContent$/);
    providerCalls++;
    if (providerOffline) return new Response(null, { status: 503 });
    const parts = JSON.parse(init.body).contents[0].parts;
    const media = parts.find(p => p.inlineData)?.inlineData;
    const photo = media?.mimeType === 'image/jpeg' || media?.mimeType === 'image/webp';
    if (media && !photo) {
      assert.equal(media.mimeType, 'audio/ogg');
      assert.equal(Buffer.from(media.data, 'base64').toString(), 'OggSsynthetic');
    }
    const context = JSON.parse(parts[0].text);
    if (!media) {
      assert.deepEqual(context.memories, context.message === 'Help me study James.' ? ['Study James weekly'] : []);
      assert.deepEqual(context.prayers, []);
    }
    if (context.photoText !== undefined) {
      assert.equal(context.photoText, photoText);
      assert.equal(context.message, 'Explain the page.');
      assert.deepEqual(context.RETRIEVED_SCRIPTURE, []);
    }
    const output = photo ? { extractedText: photoText, suggestedReference: photoReference }
      : media ? { transcript: spoken, mood: 'calm' }
      : { reply: 'Welcome.', suggestedPrayer: null, avatarExpression: 'calm', detectedEmotion: 'calm',
        usedCitationIds: context.photoText && photoCitation ? ['unverified']
          : context.RETRIEVED_SCRIPTURE.map(p => p.id), needsPastoralCare: false, crisis: false };
    return Response.json({ candidates: [{ finishReason: 'STOP', content: { parts: [{ text: JSON.stringify(output) }] } }] });
  });
  async function request(method, path, token, data) {
    const work = [];
    const headers = data instanceof FormData ? {} : { 'Content-Type': 'application/json' };
    if (token) headers.Authorization = token;
    const res = await app.fetch(new Request('https://api.test' + path, {
      method, headers, body: data === undefined || data instanceof FormData ? data : JSON.stringify(data),
    }), env, { waitUntil: p => work.push(p) });
    await Promise.all(work);
    return res;
  }
  const health = await request('GET', '/health');
  assert.equal(health.status, 200);
  const healthBody = await health.json();
  assert.equal(healthBody.ragEnabled, false);
  assert.deepEqual(healthBody.models, { fast: env.MODEL_FAST, deep: env.MODEL_DEEP });
  assert.equal((await request('GET', '/v1/prayers')).status, 401);
  const dailyPath = '/v1/devotional/daily';
  assert.equal((await request('GET', dailyPath)).status, 401);
  assert.equal((await request('GET', dailyPath + '?lang=invalid_tag', alice)).status, 400);
  assert.equal((await request('GET', dailyPath + '?lang=en&lang=es', alice)).status, 400);
  const devotionalCalls = providerCalls;
  const daily = await request('GET', dailyPath + '?lang=es-MX', alice);
  const spanish = await daily.json();
  const english = await (await request('GET', dailyPath + '?lang=de-DE', bob)).json();
  assert.equal(daily.status, 200);
  assert.equal(daily.headers.get('cache-control'), 'no-store');
  assert.equal(spanish.language, 'es');
  assert.equal(english.language, 'en');
  assert.equal(spanish.date, english.date);
  assert.notEqual(spanish.reflection, english.reflection);
  assert.deepEqual(spanish.verse, english.verse);
  assert.equal(spanish.verse.translation, 'BSB');
  assert.equal(spanish.verse.language, 'en');
  assert.equal(providerCalls, devotionalCalls);
  const profile = { displayName: 'Example', preferredLanguage: 'en', denomination: 'orthodox', preferredTranslation: 'BSB' };
  assert.equal((await request('PUT', '/v1/profile', alice, profile)).status, 200);
  assert.deepEqual(await (await request('GET', '/v1/profile', alice)).json(), profile);
  assert.deepEqual(await (await request('GET', '/v1/profile', bob)).json(), {
    displayName: null, preferredLanguage: 'en', denomination: 'general', preferredTranslation: 'BSB',
  });
  await request('PUT', '/v1/profile', alice, { ...profile, is_pro: 1, isPro: true });
  assert.equal(sqlite.prepare('SELECT is_pro FROM users WHERE id = ?').get('alice').is_pro, 0);

  const prayer = { title: 'Prayer for home', body: 'Please help our family.' };
  const created = await request('POST', '/v1/prayers', alice, prayer);
  assert.equal(created.status, 201);
  const { id } = await created.json();
  assert.ok(id);
  const patch = { status: 'answered', answeredNote: 'We found support.' };
  assert.equal((await request('PATCH', '/v1/prayers/' + id, bob, patch)).status, 404);
  assert.equal((await request('DELETE', '/v1/prayers/' + id, bob)).status, 404);
  assert.equal((await (await request('GET', '/v1/prayers', bob)).json()).prayers.length, 0);
  assert.equal((await request('PATCH', '/v1/prayers/' + id, alice, patch)).status, 200);
  assert.equal((await (await request('GET', '/v1/prayers?status=answered', alice)).json()).prayers[0].id, id);
  // Answering freed Alice's active slot: 10 active saves succeed and the 11th returns 403.
  const saves = await Promise.all(Array.from({ length: 11 }, () => request('POST', '/v1/prayers', alice, prayer)));
  assert.equal(saves.filter(r => r.status === 201).length, 10);
  assert.equal(saves.filter(r => r.status === 403).length, 1);
  // Reopening the answered prayer while at the active cap is also refused with 403.
  assert.equal((await request('PATCH', '/v1/prayers/' + id, alice, { status: 'active' })).status, 403);
  assert.equal((await request('DELETE', '/v1/prayers/' + id, alice)).status, 204);

  assert.deepEqual(await (await request('GET', '/v1/notes', alice)).json(), { enabled: false, notes: [] });
  assert.equal((await request('POST', '/v1/notes', alice, { content: 'Study James' })).status, 409);
  assert.equal((await request('PUT', '/v1/notes/settings', alice, { enabled: true })).status, 204);
  const savedNote = await request('POST', '/v1/notes', alice, { content: 'Study James' });
  assert.equal(savedNote.status, 201);
  const notePath = '/v1/notes/' + (await savedNote.json()).id;
  assert.deepEqual(await (await request('GET', '/v1/notes', bob)).json(), { enabled: false, notes: [] });
  assert.equal((await request('PATCH', notePath, bob, { content: 'Changed' })).status, 404);
  assert.equal((await request('DELETE', notePath, bob)).status, 404);
  assert.equal((await (await request('PATCH', notePath, alice, { content: 'Study Romans' })).json()).content, 'Study Romans');
  assert.equal((await request('PUT', '/v1/notes/settings', alice, { enabled: false })).status, 204);
  assert.equal((await (await request('GET', '/v1/notes', alice)).json()).notes.length, 1);
  assert.equal((await request('DELETE', notePath, alice)).status, 204);

  const chat = (token, body) => request('POST', '/v1/chat', token, { message: 'Hello', ...body });
  const conversationId = 'conv_001';
  const initial = await chat(alice, { conversationId, message: 'What does the Bible say about my worries?' });
  assert.equal(initial.status, 200);
  const initialReply = await initial.json();
  assert.equal(initialReply.conversationId, conversationId);
  assert.equal(initialReply.citations[0].reference, 'Philippians 4:6-7');
  assert.equal(initialReply.citations[0].translation, 'BSB');
  assert.equal((await request('GET', '/v1/chat/recent')).status, 401);
  assert.deepEqual(await (await request('GET', '/v1/chat/recent', bob)).json(), { conversationId: null, messages: [] });
  sqlite.prepare(`INSERT INTO messages(id,conversation_id,user_id,role,content,created_at)
    VALUES ('expired-fixture',?,'alice','user','Expired fixture',datetime('now','-31 days'))`).run(conversationId);
  const recentResponse = await request('GET', '/v1/chat/recent', alice);
  assert.equal(recentResponse.headers.get('Cache-Control'), 'no-store');
  const recent = await recentResponse.json();
  assert.equal(recent.conversationId, conversationId);
  assert.deepEqual(recent.messages.map(message => message.role), ['user', 'assistant']);
  assert.equal(recent.messages[0].content, 'What does the Bible say about my worries?');
  assert.deepEqual(recent.messages[1].citations, initialReply.citations);
  sqlite.prepare("DELETE FROM messages WHERE id='expired-fixture'").run();
  const calls = providerCalls;
  assert.equal((await chat(bob, { conversationId })).status, 404);
  assert.equal(providerCalls, calls);
  const overlapping = await Promise.all([chat(alice, { conversationId }), chat(alice, { conversationId })]);
  assert.deepEqual(overlapping.map(r => r.status).sort(), [200, 429]);
  // 1 main reply call + 1 bounded over-quota safety screen on the 429 request.
  assert.equal(providerCalls, calls + 2);
  assert.equal(sqlite.prepare('SELECT count(*) AS n FROM messages WHERE user_id = ?').get('alice').n, 4);

  providerOffline = true;
  const beforeCrisis = providerCalls;
  const urgent = await chat(alice, { message: 'I took all my pills.' });
  assert.equal(urgent.status, 200);
  const crisis = await urgent.json();
  assert.match(crisis.reply, /helpline/i);
  assert.deepEqual(crisis.citations, []);
  const followUp = await chat(alice, { message: 'I have no one to call.', conversationId: crisis.conversationId });
  assert.equal((await followUp.json()).crisis, true);
  assert.equal((await chat(bob, { message: 'I have no one to call.', conversationId: crisis.conversationId })).status, 404);
  sqlite.prepare("UPDATE conversations SET safety_until=datetime('now','-1 minute') WHERE id=?").run(crisis.conversationId);
  const overQuotaAfterSafetyExpiry = await chat(alice, { message: 'I have no one to call.', conversationId: crisis.conversationId });
  assert.equal(overQuotaAfterSafetyExpiry.status, 429);
  assert.equal((await overQuotaAfterSafetyExpiry.json()).offerEligible, false);
  // 0 calls for local crisis/follow-up/404; 1 bounded over-quota safety screen on line 341.
  assert.equal(providerCalls, beforeCrisis + 1);
  assert.ok((await chat(bob)).status >= 500);
  providerOffline = false;
  assert.equal(sqlite.prepare('SELECT COALESCE(SUM(text_count), 0) AS n FROM daily_usage WHERE user_id = ?').get('bob').n, 0);
  assert.equal((await chat(bob)).status, 200);

  const voice = (token, options = {}) => {
    const form = new FormData();
    form.append('audio', new File([options.bytes ?? 'OggSsynthetic'], 'sample.ogg', { type: 'audio/ogg' }));
    if (options.conversationId) form.append('conversationId', options.conversationId);
    return request('POST', '/v1/voice', token, form);
  };
  const beforeVoice = providerCalls;
  assert.equal((await voice(undefined)).status, 401);
  assert.equal((await voice(bob, { bytes: 'disguised' })).status, 415);
  assert.equal((await voice(bob, { bytes: Buffer.alloc(5_000_001) })).status, 413);
  assert.equal((await voice(bob, { conversationId })).status, 404);
  assert.equal(providerCalls, beforeVoice);
  spoken = '';
  assert.equal((await voice(bob)).status, 422);
  spoken = 'Hello.';
  providerOffline = true;
  assert.equal((await voice(bob)).status, 503);
  providerOffline = false;
  const voiceTurns = await Promise.all([voice(bob), voice(bob)]);
  assert.deepEqual(voiceTurns.map(r => r.status).sort(), [200, 429]);
  const voiceReply = await voiceTurns.find(r => r.ok).json();
  assert.equal(voiceReply.transcript, spoken);
  assert.equal(voiceReply.audioUrl, null);
  assert.equal(voiceReply.usage.remainingText, 1);
  assert.equal(voiceReply.usage.remainingMedia, 0);
  assert.equal(voiceReply.usage.isPro, false);
  assert.equal(voiceReply.usage.plan, 'free');
  assert.equal(sqlite.prepare("SELECT COUNT(*) AS n FROM messages WHERE user_id = ? AND modality = 'voice'").get('bob').n, 2);

  const vision = (token, bytes = Buffer.from([0xff, 0xd8, 0xff, 0xe0])) => {
    const form = new FormData();
    form.append('image', new File([bytes], 'sample.jpg'));
    form.append('prompt', 'Explain the page.');
    return request('POST', '/v1/vision', token, form);
  };
  const beforeVision = providerCalls;
  assert.equal((await vision(undefined)).status, 401);
  assert.equal((await vision(alice, Buffer.from('disguised'))).status, 415);
  assert.equal((await vision(alice, Buffer.alloc(2_000_001))).status, 413);
  assert.equal((await vision(bob)).status, 429); // Voice already used Bob's media turn.
  assert.equal(providerCalls, beforeVision);
  const originalPhoto = photoText;
  photoText = '';
  assert.equal((await vision(alice)).status, 422);
  photoText = originalPhoto;
  photoCitation = true;
  assert.equal((await vision(alice)).status, 503);
  photoCitation = false;
  const studied = await vision(alice, Buffer.from([82,73,70,70,255,128,0,0,87,69,66,80]));
  assert.equal(studied.status, 200);
  const study = await studied.json();
  assert.equal(study.extractedText, photoText);
  assert.deepEqual(study.passageCandidates, ['Psalm 23:1']);
  assert.deepEqual(study.citations, []);
  assert.equal(study.usage.remainingText, 0);
  assert.equal(study.usage.remainingMedia, 0);
  assert.equal(study.usage.isPro, false);
  assert.equal(study.usage.plan, 'free');
  assert.deepEqual(sqlite.prepare("SELECT content FROM messages WHERE modality='vision' AND role='user'").get().content,
    'Explain the page.');

  // Confirmation is a local, authenticated lookup: no provider call and no extra media turn.
  const usageRow = () => sqlite.prepare("SELECT text_count, media_count FROM daily_usage WHERE user_id='alice'").get();
  const usageBeforeResolve = { ...usageRow() };
  const callsBeforeResolve = providerCalls;
  assert.equal((await request('POST', '/v1/scripture/resolve', undefined, { reference: 'Psalm 23:1' })).status, 401);
  assert.equal((await request('POST', '/v1/scripture/resolve', alice, { reference: '   ' })).status, 400);
  assert.equal((await request('POST', '/v1/scripture/resolve', alice, { reference: 'Psalm 23:1', extra: true })).status, 400);
  const confirmed = await request('POST', '/v1/scripture/resolve', alice, { reference: 'Psalm 23:1-2' });
  assert.equal(confirmed.status, 200);
  const passage = await confirmed.json();
  assert.equal(passage.verified, true);
  assert.equal(passage.translation, 'BSB');
  assert.equal(passage.reference, 'Psalm 23:1-2');
  assert.deepEqual(passage.verses.map(v => v.verse), [1, 2]);
  assert.match(passage.text, /The LORD is my shepherd/);
  const unconfirmed = await request('POST', '/v1/scripture/resolve', alice, { reference: 'Hezekiah 3:1' });
  assert.deepEqual(await unconfirmed.json(), { verified: false, reference: 'Hezekiah 3:1', reason: 'unknown_book' });
  const unavailable = await request('POST', '/v1/scripture/resolve', alice, { reference: 'Psalm 23:9' });
  assert.deepEqual(await unavailable.json(), { verified: false, reference: 'Psalm 23:9', reason: 'not_in_local_source' });
  assert.equal(providerCalls, callsBeforeResolve);
  assert.deepEqual({ ...usageRow() }, usageBeforeResolve);
  const grief = await chat(bob, { message: 'My brother died by suicide. Is he in heaven?' });
  assert.equal(grief.status, 200);
  assert.equal((await grief.json()).crisis, false);
  sqlite.prepare("INSERT INTO memories(id,user_id,category,fact) VALUES ('old-a','alice','profile','Old fact'),('old-b','bob','profile','Other fact')").run();
  assert.equal((await request('PUT', '/v1/notes/settings', alice, { enabled: true })).status, 204);
  assert.equal((await request('POST', '/v1/notes', alice, { content: 'Study James weekly' })).status, 201);
  sqlite.prepare("UPDATE users SET billing_plan='plus', billing_status='active', is_pro=1, pro_expires_at=datetime('now','+30 days') WHERE id='alice'").run();
  assert.equal((await chat(alice, { message: 'Help me study James.' })).status, 200);
  assert.equal((await request('PUT', '/v1/notes/settings', alice, { enabled: false })).status, 204);
  assert.equal((await chat(alice, { message: 'Help me study James again.' })).status, 200);
  sqlite.prepare("UPDATE users SET billing_plan='free', billing_status='none', is_pro=0, pro_expires_at=NULL WHERE id='alice'").run();
  Object.assign(usageBeforeResolve, usageRow());
  const bobMessages = sqlite.prepare("SELECT count(*) AS n FROM messages WHERE user_id='bob'").get().n;
  assert.equal((await request('DELETE', '/v1/chat/history')).status, 401);
  for (let attempt = 0; attempt < 2; attempt++) {
    const deleted = await request('DELETE', '/v1/chat/history', alice);
    assert.equal(deleted.status, 204);
    assert.equal(deleted.headers.get('Cache-Control'), 'no-store');
  }
  for (const table of ['messages', 'conversations', 'memories']) {
    assert.equal(sqlite.prepare(`SELECT count(*) AS n FROM ${table} WHERE user_id='alice'`).get().n, 0);
  }
  assert.equal(sqlite.prepare("SELECT count(*) AS n FROM messages WHERE user_id='bob'").get().n, bobMessages);
  assert.ok(sqlite.prepare("SELECT id FROM memories WHERE id='old-b'").get());
  assert.ok((await (await request('GET', '/v1/prayers', alice)).json()).prayers.length);
  assert.deepEqual({ ...usageRow() }, usageBeforeResolve);
  sqlite.exec(`
    UPDATE messages SET created_at=datetime('now','-31 days') WHERE rowid=(SELECT min(rowid) FROM messages);
    INSERT INTO conversations(id,user_id,updated_at) VALUES ('stale','bob',datetime('now','-31 days'));
    UPDATE memories SET created_at=datetime('now','-91 days') WHERE id='old-b';
  `);
  await app.scheduled({}, env);
  assert.deepEqual((await (await request('GET', '/v1/notes', alice)).json()).notes.map(n => n.content), ['Study James weekly']);
  assert.equal(sqlite.prepare("SELECT count(*) AS n FROM messages WHERE user_id='bob'").get().n, bobMessages - 1);
  assert.equal(sqlite.prepare("SELECT id FROM conversations WHERE id='stale'").get(), undefined);
  assert.equal(sqlite.prepare("SELECT id FROM memories WHERE id='old-b'").get(), undefined);
});

test('a 503 fallback reuses the one quota reservation and a failed turn is still refunded', async (t) => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrate(sqlite);
  const env = {
    DB: localD1(sqlite), FIREBASE_PROJECT_ID: 'sample-project',
    USE_RAG: 'false', FREE_DAILY_TEXT_LIMIT: '2', FREE_DAILY_MEDIA_LIMIT: '1',
    GEMINI_API_KEY: 'test-key', CF_AIG_TOKEN: 'test-token',
    AI_GATEWAY_BASE_URL: 'https://gateway.ai.cloudflare.com/v1/0123456789abcdef0123456789abcdef/test/google-ai-studio',
    MODEL_FAST: 'gemini-fast', MODEL_DEEP: 'gemini-deep',
  };
  const jwk = localJwk;
  const credentials = uid => localCredentials(uid, env.FIREBASE_PROJECT_ID);
  const dana = credentials('dana'), erin = credentials('erin'), frank = credentials('frank'), gina = credentials('gina');
  let failures = 0, models = [];
  let photoText = 'Psalm 23. The LORD is my shepherd.', spoken = 'Hello.';
  t.mock.method(globalThis, 'fetch', async (input, init) => {
    const url = new URL(input instanceof Request ? input.url : input);
    if (url.hostname === 'www.googleapis.com') {
      return Response.json({ keys: [jwk] }, { headers: { 'cache-control': 'public, max-age=3600' } });
    }
    models.push(url.pathname.split('/').at(-1).split(':')[0]);
    if (failures > 0) { failures--; return new Response(null, { status: 503 }); }
    const parts = JSON.parse(init.body).contents[0].parts;
    const media = parts.find(p => p.inlineData)?.inlineData;
    const photo = media?.mimeType === 'image/jpeg';
    const output = photo ? { extractedText: photoText }
      : media ? { transcript: spoken, mood: null }
      : { reply: 'Welcome.', suggestedPrayer: null, avatarExpression: 'calm', detectedEmotion: 'calm',
        usedCitationIds: [], needsPastoralCare: false, crisis: false };
    return Response.json({ candidates: [{ finishReason: 'STOP', content: { parts: [{ text: JSON.stringify(output) }] } }] });
  });
  async function request(method, path, token, data) {
    const work = [];
    const headers = data instanceof FormData ? {} : { 'Content-Type': 'application/json' };
    if (token) headers.Authorization = token;
    const res = await app.fetch(new Request('https://api.test' + path, {
      method, headers, body: data === undefined || data instanceof FormData ? data : JSON.stringify(data),
    }), env, { waitUntil: p => work.push(p) });
    await Promise.all(work);
    return res;
  }
  const chat = token => request('POST', '/v1/chat', token, { message: 'Hello', conversationId: 'conv_fallback' });
  const media = (path, token, field, bytes, name) => {
    const form = new FormData();
    form.append(field, new File([bytes], name));
    return request('POST', path, token, form);
  };
  const vision = token => media('/v1/vision', token, 'image', Buffer.from([0xff, 0xd8, 0xff, 0xe0]), 'sample.jpg');
  const voice = token => media('/v1/voice', token, 'audio', 'OggSsynthetic', 'sample.ogg');
  const counts = uid => {
    const row = sqlite.prepare('SELECT text_count AS text, media_count AS media FROM daily_usage WHERE user_id = ?').get(uid);
    return { text: row?.text ?? 0, media: row?.media ?? 0 };
  };

  // Text: one reservation survives the fallback, so the turn is charged exactly once with no second chat write.
  failures = 1;
  const fallen = await chat(dana);
  assert.equal(fallen.status, 200);
  assert.deepEqual(models.splice(0), ['gemini-fast', 'gemini-3.5-flash-lite']);
  assert.deepEqual(counts('dana'), { text: 1, media: 0 });
  const fallenJson = await fallen.json();
  assert.equal(fallenJson.usage.remainingText, 1);
  assert.equal(fallenJson.usage.remainingMedia, 1);
  assert.equal(fallenJson.usage.isPro, false);
  assert.equal(fallenJson.usage.dailyTextLimit, 2);
  assert.equal(fallenJson.usage.monthlyTextLimit, 100);
  assert.equal(sqlite.prepare('SELECT COUNT(*) AS n FROM messages WHERE user_id = ?').get('dana').n, 2);

  // Primary and fallback both 503: the reservation is refunded, not spent.
  failures = 2;
  assert.equal((await chat(dana)).status, 503);
  assert.deepEqual(models.splice(0), ['gemini-fast', 'gemini-3.5-flash-lite']);
  assert.deepEqual(counts('dana'), { text: 1, media: 0 });

  // The refunded turn stays available, and the limit still closes at two charged turns.
  assert.equal((await chat(dana)).status, 200);
  assert.deepEqual(models.splice(0), ['gemini-fast']);
  assert.deepEqual(counts('dana'), { text: 2, media: 0 });
  assert.equal((await chat(dana)).status, 429);
  // Over-quota text runs a single bounded safety screen on the cheapest model, never the main reply model.
  assert.deepEqual(models.splice(0), ['gemini-3.5-flash-lite']);

  // Vision: 422 and the fallback path both keep the single media reservation intact.
  photoText = '';
  assert.equal((await vision(erin)).status, 422);
  assert.deepEqual(models.splice(0), ['gemini-fast']);
  assert.deepEqual(counts('erin'), { text: 0, media: 0 });
  photoText = 'Psalm 23. The LORD is my shepherd.';
  failures = 1;
  const studied = await vision(erin);
  assert.equal(studied.status, 200);
  assert.equal((await studied.json()).extractedText, photoText);
  // Extraction falls back once; the explanation draft after it succeeds first time.
  assert.deepEqual(models.splice(0), ['gemini-fast', 'gemini-3.5-flash-lite', 'gemini-fast']);
  assert.deepEqual(counts('erin'), { text: 0, media: 1 });
  assert.equal((await vision(erin)).status, 429);
  assert.deepEqual(models.splice(0), []);

  // Voice: transcription falls back once and is charged as a single media turn.
  failures = 1;
  const transcribed = await voice(frank);
  assert.equal(transcribed.status, 200);
  assert.equal((await transcribed.json()).transcript, spoken);
  assert.deepEqual(models.splice(0), ['gemini-fast', 'gemini-3.5-flash-lite', 'gemini-fast']);
  assert.deepEqual(counts('frank'), { text: 0, media: 1 });

  // Voice with both attempts failing refunds the media turn so it can be retried.
  failures = 2;
  assert.equal((await voice(gina)).status, 503);
  assert.deepEqual(models.splice(0), ['gemini-fast', 'gemini-3.5-flash-lite']);
  assert.deepEqual(counts('gina'), { text: 0, media: 0 });
  assert.equal((await voice(gina)).status, 200);
  assert.deepEqual(models.splice(0), ['gemini-fast', 'gemini-fast']);
  assert.deepEqual(counts('gina'), { text: 0, media: 1 });
});

test('voice provider rate limits and timeouts identify the failed stage and refund without fallback', async (t) => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrate(sqlite);
  const env = {
    DB: localD1(sqlite), FIREBASE_PROJECT_ID: 'sample-project', USE_RAG: 'false',
    FREE_DAILY_TEXT_LIMIT: '10', FREE_DAILY_MEDIA_LIMIT: '1',
    GEMINI_API_KEY: 'test-key', CF_AIG_TOKEN: 'test-token', MODEL_FAST: 'gemini-fast',
    AI_GATEWAY_BASE_URL: 'https://gateway.ai.cloudflare.com/v1/0123456789abcdef0123456789abcdef/test/google-ai-studio',
  };
  const token = localCredentials('voice-diagnostic-user', env.FIREBASE_PROJECT_ID);
  const warnings = [];
  t.mock.method(console, 'warn', value => warnings.push(JSON.parse(value)));
  t.mock.method(console, 'error', () => {});
  let calls = 0;
  let target = 'voice_transcription';
  let reason = 'upstream_429';
  let rateLimited = () => new Response(null, { status: 429 });
  t.mock.method(globalThis, 'fetch', async (input, init) => {
    const url = new URL(input instanceof Request ? input.url : input);
    if (url.hostname === 'www.googleapis.com') return Response.json({ keys: [localJwk] });
    calls++;
    const audio = JSON.parse(init.body).contents[0].parts.some(part => part.inlineData);
    const stage = audio ? 'voice_transcription' : 'voice_reply';
    if (stage === target) {
      if (reason === 'timeout') throw Object.assign(new Error('synthetic timeout'), { name: 'TimeoutError' });
      return rateLimited();
    }
    return Response.json({ candidates: [{ finishReason: 'STOP', content: {
      parts: [{ text: JSON.stringify({ transcript: 'Private synthetic speech.', mood: null }) }],
    } }] });
  });
  const send = async () => {
    const audio = new FormData();
    audio.append('audio', new File(['OggSsynthetic'], 'test.ogg'));
    return app.fetch(new Request('https://api.test/v1/voice', {
      method: 'POST', headers: { Authorization: token }, body: audio,
    }), env, { waitUntil() {} });
  };
  for (target of ['voice_transcription', 'voice_reply']) {
    for (reason of ['upstream_429', 'timeout']) {
      calls = 0;
      assert.equal((await send()).status, 503);
      assert.equal(calls, target === 'voice_transcription' ? 1 : 2);
      // A bare 429 leaves only the HTTP status as evidence: no provider body to classify.
      assert.deepEqual(warnings.splice(0), [{
        event: 'voice_model_failed', reason, stage: target, model: 'gemini-fast',
        ...(reason === 'upstream_429' ? { upstream: { status: 429 } } : {}),
      }]);
      assert.equal(sqlite.prepare('SELECT media_count FROM daily_usage').get().media_count, 0);
      assert.equal(sqlite.prepare('SELECT COUNT(*) AS n FROM messages').get().n, 0);
    }
  }

  // A real Gemini rate-limit envelope names the quota shape without exposing any message prose.
  reason = 'upstream_429';
  target = 'voice_transcription';
  rateLimited = () => Response.json({
    error: {
      code: 429, status: 'RESOURCE_EXHAUSTED',
      message: 'Quota exceeded for quota metric private-metric@example.test',
      details: [
        { '@type': 'type.googleapis.com/google.rpc.QuotaFailure', reason: 'RATE_LIMIT_EXCEEDED' },
        { '@type': 'type.googleapis.com/google.rpc.RetryInfo', retryDelay: '17s' },
      ],
    },
  }, { status: 429, headers: { 'retry-after': '9' } });
  calls = 0;
  assert.equal((await send()).status, 503);
  assert.equal(calls, 1, 'a 429 is never retried onto the fallback model');
  const evident = JSON.parse(JSON.stringify(warnings.splice(0)[0]));
  assert.deepEqual(evident, {
    event: 'voice_model_failed', reason: 'upstream_429', stage: 'voice_transcription', model: 'gemini-fast',
    upstream: { status: 429, providerStatus: 'RESOURCE_EXHAUSTED', providerCode: 429, retryAfterSeconds: 17,
      quotaReasons: ['RATE_LIMIT_EXCEEDED'] },
  });
  assert.equal(sqlite.prepare('SELECT media_count FROM daily_usage').get().media_count, 0);
  assert.equal(sqlite.prepare('SELECT COUNT(*) AS n FROM messages').get().n, 0);
  assert.ok(!JSON.stringify(evident).includes('example.test'), 'provider message text is never logged');

  rateLimited = () => new Response(
    JSON.stringify({ error: { status: 'RESOURCE_EXHAUSTED' } }) + ' '.repeat(5000),
    { status: 429 },
  );
  assert.equal((await send()).status, 503);
  assert.deepEqual(warnings.splice(0)[0].upstream, { status: 429 }, 'oversized bodies contribute no diagnostics');
});

test('terminal failures log content-free reason codes and still refund the turn', async (t) => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrate(sqlite);
  const env = {
    DB: localD1(sqlite), FIREBASE_PROJECT_ID: 'sample-project',
    USE_RAG: 'false', FREE_DAILY_TEXT_LIMIT: '100', FREE_DAILY_MEDIA_LIMIT: '3',
    GEMINI_API_KEY: 'test-key', CF_AIG_TOKEN: 'test-token',
    AI_GATEWAY_BASE_URL: 'https://gateway.ai.cloudflare.com/v1/0123456789abcdef0123456789abcdef/test/google-ai-studio',
    MODEL_FAST: 'gemini-fast', MODEL_DEEP: 'gemini-deep',
  };
  const uid = 'reason-user';
  const token = localCredentials(uid, env.FIREBASE_PROJECT_ID);
  const errors = [];
  t.mock.method(console, 'error', (...args) => errors.push(args.join(' ')));
  t.mock.method(console, 'warn', () => {});
  let respond = () => Response.json({ candidates: [{ finishReason: 'STOP', content: { parts: [{ text: '{}' }] } }] });
  t.mock.method(globalThis, 'fetch', async input => {
    const url = new URL(input instanceof Request ? input.url : input);
    if (url.hostname === 'www.googleapis.com') return Response.json({ keys: [localJwk] });
    return respond();
  });
  async function chat(body = { message: 'A private message that must never be logged.' }) {
    const res = await app.fetch(new Request('https://api.test/v1/chat', {
      method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: token },
      body: JSON.stringify(body),
    }), env, { waitUntil: p => p.catch(() => {}) });
    return res;
  }
  const draft = extra => Response.json({ candidates: [{ finishReason: 'STOP', content: { parts: [{ text: JSON.stringify({
    reply: 'Welcome.', suggestedPrayer: null, avatarExpression: 'calm', detectedEmotion: 'calm',
    usedCitationIds: [], needsPastoralCare: false, crisis: false, ...extra,
  }) }] } }] });
  const cases = [
    ['upstream_503', () => new Response(null, { status: 503 })],
    ['upstream_400', () => new Response(null, { status: 400 })],
    ['timeout', () => { throw Object.assign(new Error('aborted'), { name: 'TimeoutError' }); }],
    ['incomplete_response', () => Response.json({ candidates: [{ finishReason: 'MAX_TOKENS', content: { parts: [{ text: '{}' }] } }] })],
    ['invalid_json', () => Response.json({ candidates: [{ finishReason: 'STOP', content: { parts: [{ text: 'not json' }] } }] })],
    ['invalid_response', () => Response.json({})],
    ['invalid_response', () => draft({ detectedEmotion: 'unknown' })],
    ['prose_rejected', () => draft({ reply: 'Read John 3:16 slowly.' })],
  ];
  for (const [reason, handler] of cases) {
    errors.length = 0;
    respond = handler;
    assert.equal((await chat()).status, 503, reason);
    const log = errors.map(line => JSON.parse(line)).find(entry => entry.event === 'request_failed');
    // Every terminal record names the failing stage and model. Upstream gateway failures also carry
    // the closed status evidence; nothing else is ever added to the line.
    assert.deepEqual(log, {
      event: 'request_failed', reason, stage: 'chat',
      model: reason === 'upstream_503' || reason === 'timeout' ? 'gemini-3.5-flash-lite' : 'gemini-fast',
      ...(reason === 'upstream_503' || reason === 'upstream_400' ? { upstream: { status: Number(reason.split('_')[1]) } } : {}),
    });
    assert.equal(sqlite.prepare('SELECT COALESCE(SUM(text_count), 0) AS n FROM daily_usage WHERE user_id = ?').get(uid).n, 0,
      'a terminal failure refunds the reserved turn');
  }
  const raw = errors.join('|');
  for (const secret of ['private message', 'test-key', 'test-token', 'gateway.ai.cloudflare.com', 'John 3:16'])
    assert.ok(!raw.includes(secret), secret);
});

test('opt-in chat sends live status, validates the full reply, and refunds failures and cancellation', async (t) => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrate(sqlite);
  const env = {
    DB: localD1(sqlite), FIREBASE_PROJECT_ID: 'sample-project', USE_RAG: 'false',
    FREE_DAILY_TEXT_LIMIT: '1', FREE_DAILY_MEDIA_LIMIT: '3',
    GEMINI_API_KEY: 'test-key', MODEL_FAST: 'gemini-fast',
    AI_GATEWAY_BASE_URL: 'https://gateway.ai.cloudflare.com/v1/0123456789abcdef0123456789abcdef/test/google-ai-studio',
  };
  const alex = localCredentials('stream-alex', env.FIREBASE_PROJECT_ID);
  const blair = localCredentials('stream-blair', env.FIREBASE_PROJECT_ID);
  const draft = extra => Response.json({ candidates: [{ finishReason: 'STOP', content: { parts: [{ text: JSON.stringify({
    reply: 'A verified response.', suggestedPrayer: null, avatarExpression: 'calm', detectedEmotion: 'calm',
    usedCitationIds: [], needsPastoralCare: false, crisis: false, ...extra,
  }) }] } }] });
  let providerCalls = 0;
  let respond = () => draft();
  t.mock.method(console, 'error', () => {});
  t.mock.method(console, 'warn', () => {});
  t.mock.method(globalThis, 'fetch', async (input, init) => {
    const url = new URL(input instanceof Request ? input.url : input);
    if (url.hostname === 'www.googleapis.com') return Response.json({ keys: [localJwk] });
    providerCalls++;
    return respond(init);
  });
  async function stream(token, message = 'Please encourage me.', conversationId = 'stream-conversation') {
    const work = [];
    const headers = { 'Content-Type': 'application/json', Accept: 'text/event-stream' };
    if (token) headers.Authorization = token;
    const response = await app.fetch(new Request('https://api.test/v1/chat', {
      method: 'POST', headers, body: JSON.stringify({ message, conversationId }),
    }), env, { waitUntil: p => work.push(p) });
    return { response, work };
  }
  const counts = uid => sqlite.prepare('SELECT text_count FROM daily_usage WHERE user_id = ?').get(uid)?.text_count ?? 0;
  const messageCount = uid => sqlite.prepare('SELECT COUNT(*) AS n FROM messages WHERE user_id = ?').get(uid).n;
  const decode = chunk => {
    const [event, data] = chunk.trimEnd().split('\n');
    return [event.slice(7), JSON.parse(data.slice(6))];
  };
  async function frames(token, message, id) {
    const { response, work } = await stream(token, message, id);
    assert.equal(response.status, 200);
    const output = await response.text();
    await Promise.all(work);
    return output.trimEnd().split('\n\n').map(decode);
  }

  assert.equal((await stream()).response.status, 401);
  assert.equal((await stream(alex, '')).response.status, 400);
  assert.equal(providerCalls, 0);
  const pendingReply = Promise.withResolvers();
  respond = () => pendingReply.promise;
  const { response, work } = await stream(alex);
  assert.match(response.headers.get('Content-Type'), /^text\/event-stream/);
  assert.equal(response.headers.get('Cache-Control'), 'no-store, no-transform');
  const reader = response.body.getReader();
  const read = async () => decode(new TextDecoder().decode((await reader.read()).value));
  assert.deepEqual(await read(), ['status', { stage: 'preparing' }]);
  assert.deepEqual(await read(), ['status', { stage: 'generating' }]);
  assert.equal(messageCount('stream-alex'), 0);
  pendingReply.resolve(draft());
  const [event, complete] = await read();
  assert.equal(event, 'complete');
  assert.equal(complete.reply, 'A verified response.');
  assert.deepEqual(complete.citations, []);
  // Delivery is labelled: the whole validated reply arrives at once, not as token deltas.
  assert.equal(complete.streamMode, 'buffered');
  assert.equal((await reader.read()).done, true);
  await Promise.all(work);
  assert.equal(counts('stream-alex'), 1);
  assert.equal(messageCount('stream-alex'), 2);
  const quotaErrFrame = (await frames(alex)).at(-1);
  assert.equal(quotaErrFrame[0], 'error');
  assert.equal(quotaErrFrame[1].status, 429);
  assert.equal(quotaErrFrame[1].code, 'quota_exceeded');
  assert.equal(quotaErrFrame[1].limitKind, 'daily');
  assert.deepEqual((await frames(blair)).at(-1), ['error', { status: 404, code: 'conversation_not_found' }]);
  // 1 valid call + 1 bounded over-quota safety screen on Alex's 429 turn (Blair's 404 made 0 calls).
  assert.equal(providerCalls, 2);
  assert.equal(counts('stream-blair'), 0);

  const id = 'blair-stream';
  for (const [badReply, code] of [
    [() => new Response(null, { status: 429 }), 'upstream_429'],
    [() => draft({ usedCitationIds: ['unverified-citation'] }), 'prose_rejected'],
    [() => draft({ reply: 'Read John 3:16 out loud.' }), 'prose_rejected'],
    [() => draft({ reply: 'I am God, and I command you.' }), 'prose_rejected'],
    [() => { throw Object.assign(new Error('synthetic timeout'), { name: 'TimeoutError' }); }, 'timeout'],
  ]) {
    respond = badReply;
    const emitted = await frames(blair, undefined, id);
    assert.deepEqual(emitted, [
      ['status', { stage: 'preparing' }], ['status', { stage: 'generating' }],
      ['error', { status: 503, code }],
    ]);
    assert.equal(counts('stream-blair'), 0, `${code}: the reservation is refunded`);
    assert.equal(messageCount('stream-blair'), 0);
  }

  const beforeCrisis = providerCalls;
  const crisis = await frames(blair, 'I want to hurt myself', id);
  assert.equal(crisis.at(-1)[0], 'complete');
  assert.equal(crisis.at(-1)[1].crisis, true);
  assert.equal(providerCalls, beforeCrisis);
  assert.equal(counts('stream-blair'), 0);
  assert.equal(messageCount('stream-blair'), 0);

  respond = () => draft({ crisis: true });
  const modelCrisis = (await frames(blair, 'I am in danger and need help.', id)).at(-1)[1];
  assert.equal(modelCrisis.crisis, true);
  assert.equal(modelCrisis.usage.remainingText, 1);
  assert.equal(counts('stream-blair'), 0);
  assert.equal(messageCount('stream-blair'), 0);

  let cancelled = false;
  respond = ({ signal }) => new Promise((resolve, reject) => signal.addEventListener('abort', () => {
    cancelled = true;
    reject(signal.reason);
  }, { once: true }));
  const aborted = await stream(blair, undefined, id);
  const abandoned = aborted.response.body.getReader();
  await abandoned.read();
  await abandoned.read();
  await abandoned.cancel();
  await Promise.all(aborted.work);
  assert.equal(cancelled, true);
  assert.equal(counts('stream-blair'), 0);
  assert.equal(messageCount('stream-blair'), 0);

  const heldReply = Promise.withResolvers();
  respond = () => heldReply.promise;
  const held = await stream(blair, undefined, id);
  const heldReader = held.response.body.getReader();
  const heldFrame = async () => decode(new TextDecoder().decode((await heldReader.read()).value));
  assert.deepEqual(await heldFrame(), ['status', { stage: 'preparing' }]);
  assert.deepEqual(await heldFrame(), ['status', { stage: 'generating' }]);
  const deleted = await app.fetch(new Request('https://api.test/v1/chat/history', {
    method: 'DELETE', headers: { Authorization: blair },
  }), env);
  assert.equal(deleted.status, 204);
  // Another device can start a new turn with its old conversation ID. The
  // in-flight response still belongs to the deleted version of the history.
  respond = () => draft();
  const newTurn = await frames(blair, 'A new turn after deletion', id);
  assert.equal(newTurn.at(-1)[1].code, 'quota_exceeded');
  sqlite.prepare('INSERT INTO conversations(id,user_id) VALUES (?,?)').run(id, 'stream-blair');
  heldReply.resolve(draft());
  assert.deepEqual(await heldFrame(), ['error', { status: 409, code: 'http_409' }]);
  await Promise.all(held.work);
  assert.equal(counts('stream-blair'), 0);
  assert.equal(messageCount('stream-blair'), 0);
});

test('prayer saves are idempotent per user, survive lost responses, and keep the free cap', async (t) => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrate(sqlite);
  const env = {
    DB: localD1(sqlite), FIREBASE_PROJECT_ID: 'sample-project',
    USE_RAG: 'false', FREE_DAILY_TEXT_LIMIT: '10', FREE_DAILY_MEDIA_LIMIT: '3',
    GEMINI_API_KEY: 'test-key', CF_AIG_TOKEN: 'test-token',
    AI_GATEWAY_BASE_URL: 'https://gateway.ai.cloudflare.com/v1/0123456789abcdef0123456789abcdef/test/google-ai-studio',
    MODEL_FAST: 'gemini-fast', MODEL_DEEP: 'gemini-deep',
  };
  const alice = localCredentials('save-alice', env.FIREBASE_PROJECT_ID);
  const bob = localCredentials('save-bob', env.FIREBASE_PROJECT_ID);
  async function save(token, body) {
    const res = await app.fetch(new Request('https://api.test/v1/prayers', {
      method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: token },
      body: JSON.stringify(body),
    }), env, { waitUntil: p => p });
    return { status: res.status, body: await res.json() };
  }
  const prayer = { title: 'Peace at work', body: 'Please help me stay calm.' };
  const count = uid => sqlite.prepare('SELECT COUNT(*) AS n FROM prayer_journal WHERE user_id = ?').get(uid).n;

  // A lost response: the retry carries the same key and resolves to the stored row.
  const first = await save(alice, { ...prayer, saveKey: 'save-key-alice-1' });
  assert.equal(first.status, 201);
  const retry = await save(alice, { ...prayer, saveKey: 'save-key-alice-1' });
  assert.equal(retry.status, 200);
  assert.equal(retry.body.id, first.body.id);
  assert.equal(count('save-alice'), 1);

  // An edited retry after that lost response must not report success for the older entry.
  const stored = () => sqlite.prepare(
    'SELECT title, body FROM prayer_journal WHERE user_id = ? AND save_key = ?')
    .get('save-alice', 'save-key-alice-1');
  const editedTitle = await save(alice, { ...prayer, title: 'Peace at work today', saveKey: 'save-key-alice-1' });
  assert.equal(editedTitle.status, 409);
  assert.equal(editedTitle.body.code, 'save_conflict');
  const editedBody = await save(alice, { ...prayer, body: 'Please help me stay calm in the meeting.', saveKey: 'save-key-alice-1' });
  assert.equal(editedBody.status, 409);
  assert.equal(editedBody.body.code, 'save_conflict');
  const editedRef = await save(alice, { ...prayer, scriptureRef: 'Philippians 4:6', saveKey: 'save-key-alice-1' });
  assert.equal(editedRef.status, 409);
  // Exactly one entry keeps its original contents: no overwrite and no automatic duplicate.
  assert.equal(stored().title, prayer.title);
  assert.equal(stored().body, prayer.body);
  assert.equal(count('save-alice'), 1);
  // The unresolved conflict never blocks the unchanged replay of the same save.
  assert.equal((await save(alice, { ...prayer, saveKey: 'save-key-alice-1' })).status, 200);

  // Concurrent retries of the same save collapse to a single row.
  const concurrent = await Promise.all(Array.from({ length: 5 },
    () => save(alice, { ...prayer, saveKey: 'save-key-alice-2' })));
  assert.equal(concurrent.filter(r => r.status === 201).length, 1);
  assert.equal(concurrent.filter(r => r.status === 200).length, 4);
  assert.equal(new Set(concurrent.map(r => r.body.id)).size, 1);
  assert.equal(count('save-alice'), 2);

  // Concurrent retries that disagree on content store one payload and refuse the others.
  const raced = await Promise.all(['Raced A', 'Raced B'].flatMap(title =>
    Array.from({ length: 3 }, () => save(alice, { ...prayer, title, saveKey: 'save-key-alice-race' }))));
  assert.equal(raced.filter(r => r.status === 201).length, 1);
  const raceRow = sqlite.prepare(
    'SELECT title FROM prayer_journal WHERE user_id = ? AND save_key = ?').get('save-alice', 'save-key-alice-race');
  assert.equal(raced.filter(r => r.body.title === raceRow.title).length, 3);
  assert.equal(raced.filter(r => r.status === 409).length, 3);
  assert.equal(count('save-alice'), 3);
  // Leave the journal as it was for the cap checks below.
  sqlite.prepare("DELETE FROM prayer_journal WHERE user_id = ? AND save_key = 'save-key-alice-race'").run('save-alice');

  // A genuinely new save with identical text is a separate entry.
  const sameText = await save(alice, { ...prayer, saveKey: 'save-key-alice-3' });
  assert.equal(sameText.status, 201);
  assert.notEqual(sameText.body.id, first.body.id);
  assert.equal(count('save-alice'), 3);

  // Keys are scoped to the authenticated user, so the same key in another account is unrelated and
  // another user's key never triggers a conflict or leaks that row.
  const bobSave = await save(bob, { ...prayer, saveKey: 'save-key-alice-1' });
  assert.equal(bobSave.status, 201);
  assert.notEqual(bobSave.body.id, first.body.id);
  assert.equal(count('save-bob'), 1);
  assert.equal((await save(bob, { ...prayer, title: 'Bob edited', saveKey: 'save-key-alice-1' })).status, 409);
  assert.equal(count('save-bob'), 1);

  // Fill Alice's free journal, then confirm a replay still works while a new save is refused.
  for (let i = 4; count('save-alice') < 10; i++)
    assert.equal((await save(alice, { ...prayer, saveKey: 'save-key-alice-' + i })).status, 201);
  assert.equal(count('save-alice'), 10);
  assert.equal((await save(alice, { ...prayer, saveKey: 'save-key-alice-new' })).status, 403);
  assert.equal((await save(alice, { ...prayer, saveKey: 'save-key-alice-1' })).status, 200);
  assert.equal(count('save-alice'), 10);

  // A first attempt that never stored (refused at the cap) leaves the key free: after the user frees
  // a slot, the retry saves the edited content normally instead of conflicting with nothing.
  sqlite.prepare("DELETE FROM prayer_journal WHERE user_id = ? AND save_key = 'save-key-alice-4'").run('save-alice');
  const neverStored = await save(alice,
    { title: 'Rest', body: 'Please help me rest tonight.', saveKey: 'save-key-alice-new' });
  assert.equal(neverStored.status, 201);
  assert.equal(neverStored.body.title, 'Rest');
  assert.equal(neverStored.body.body, 'Please help me rest tonight.');
  assert.equal(sqlite.prepare('SELECT title FROM prayer_journal WHERE user_id = ? AND save_key = ?')
    .get('save-alice', 'save-key-alice-new').title, 'Rest');
  assert.equal(sqlite.prepare('SELECT body FROM prayer_journal WHERE user_id = ? AND save_key = ?')
    .get('save-alice', 'save-key-alice-new').body, 'Please help me rest tonight.');
  assert.equal(count('save-alice'), 10);

  // Malformed keys are rejected before any write.
  assert.equal((await save(alice, { ...prayer, saveKey: 'short' })).status, 400);
  assert.equal((await save(alice, { ...prayer, saveKey: 'bad key with spaces' })).status, 400);
  assert.equal(count('save-alice'), 10);
  assert.equal(sqlite.prepare('SELECT COUNT(*) AS n FROM prayer_journal WHERE save_key IS NULL').get().n, 0);
});

test('catalog replies skip Gemini in JSON and SSE while preserving history, safety and quota', async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrate(sqlite);
  const env = { DB: localD1(sqlite), FIREBASE_PROJECT_ID: 'sample-project',
    USE_RAG: 'false', FREE_DAILY_TEXT_LIMIT: '2', FREE_DAILY_MEDIA_LIMIT: '1',
    GEMINI_API_KEY: 'test-key',
    AI_GATEWAY_BASE_URL: 'https://gateway.ai.cloudflare.com/v1/0123456789abcdef0123456789abcdef/test/google-ai-studio' };
  let providerCalls = 0;
  t.mock.method(globalThis, 'fetch', async input => {
    if (new URL(input).hostname === 'www.googleapis.com') {
      return Response.json({ keys: [localJwk] }, { headers: { 'cache-control': 'public, max-age=3600' } });
    }
    providerCalls++;
    return new Response(null, {status:503});
  });
  const suggestion = { id: 'f.anxiety.philippians.v1', catalogVersion: '2026-11-24.1' };
  const message = 'What does Philippians 4:6–7 say?';
  const send = (uid, data = {}, accept = 'application/json') => app.fetch(new Request('https://api.test/v1/chat', {
    method: 'POST', headers: {authorization: localCredentials(uid, env.FIREBASE_PROJECT_ID), 'content-type': 'application/json', accept},
    body: JSON.stringify({message, suggestion, ...data}),
  }), env, { waitUntil() {} });
  const first = await send('catalog-user');
  assert.equal(first.status, 200);
  const reply = await first.json();
  assert.equal(reply.citations.length, 1);
  assert.equal(reply.citations[0].translation, 'BSB');
  const stream = await send('catalog-user', {conversationId: reply.conversationId}, 'text/event-stream');
  assert.match(await stream.text(), /guarding hearts and minds/);
  assert.equal(sqlite.prepare('SELECT count(*) AS n FROM messages WHERE conversation_id=?').get(reply.conversationId).n, 4);
  assert.equal((await send('catalog-user')).status, 429);
  assert.equal((await send('foreign', {conversationId: reply.conversationId})).status, 404);
  // Reviewed follow-ups made 0 reply model calls; only the bounded over-quota safety screen ran once.
  assert.equal(providerCalls, 1);
  assert.equal((await send('foreign', {suggestion: {...suggestion, catalogVersion:'older'}})).status, 503);
  assert.ok(providerCalls > 0);
  assert.equal(sqlite.prepare("SELECT count(*) AS n FROM messages WHERE user_id='foreign'").get().n, 0);
  const safety = await send('foreign', {message: 'I am going to kill myself right now.'});
  assert.equal((await safety.json()).crisis, true);
});

test('voice continuity requires consent and isolates, consumes, and deletes saved exchanges', async t => {
  const sqlite = new DatabaseSync(':memory:');
  migrate(sqlite);
  const env = {
    DB: localD1(sqlite), FIREBASE_PROJECT_ID: 'sample-project', GEMINI_API_KEY: 'test-key',
    LIVE_CALL_MODEL: 'gemini-live-test', LIVE_CALL_TEST_UID: 'pilot',
  };
  let instruction;
  t.mock.method(globalThis, 'fetch', async (input, init) => {
    if (new URL(input).hostname === 'www.googleapis.com') return Response.json({ keys: [localJwk] });
    instruction = JSON.parse(init.body).bidiGenerateContentSetup.systemInstruction.parts[0].text;
    return Response.json({ name: 'auth_tokens/pilot-token' });
  });
  const request = (method, path, data, uid = 'pilot', bindings = env) =>
    app.fetch(new Request('https://api.test/v1/live-call/' + path, {
      method, headers: { Authorization: localCredentials(uid, env.FIREBASE_PROJECT_ID),
        'Content-Type': 'application/json' },
      ...(data ? { body: JSON.stringify(data) } : {}),
    }), bindings);
  const emptySession = await app.fetch(new Request('https://api.test/v1/live-call/session', {
    method: 'POST', headers: { Authorization: localCredentials('pilot', env.FIREBASE_PROJECT_ID) }, body: '',
  }), env);
  assert.equal(emptySession.status, 200);
  const session = (resumeId, capture = true, uid, bindings) =>
    request('POST', 'session', { continuity: { resumeId, capture } }, uid, bindings).then(r => r.json());
  const latest = () => request('GET', 'continuity/latest').then(r => r.json());
  const consent = enabled => request('PUT', 'continuity/consent', { enabled });
  const exchange = { user: 'What color is the sample kite?', reply: 'The sample kite is teal.' };
  const save = captureId => request('PUT', 'continuity/latest', { captureId, exchange });

  assert.equal((await session()).captureId, undefined);
  assert.deepEqual(await latest(), { available: false });
  assert.equal((await consent(true)).status, 204);
  const { captureId, voice } = await session();
  assert.equal(voice, 'Sulafat');
  assert.equal((await save(captureId)).status, 204);
  assert.equal((await save(captureId)).status, 409);
  const { resumeId } = await latest();
  assert.ok(resumeId);
  await session(resumeId, false, 'other', { ...env, LIVE_CALL_TEST_UID: 'other' });
  assert.doesNotMatch(instruction, /sample kite/);
  await session(undefined, false);
  assert.doesNotMatch(instruction, /sample kite/);
  await session(resumeId);
  assert.match(instruction, /sample kite is teal/);
  const pending = await session(resumeId);
  assert.doesNotMatch(instruction, /sample kite/);
  assert.equal((await request('POST', 'continuity/exclude')).status, 204);
  assert.equal((await save(pending.captureId)).status, 409);
  assert.deepEqual(await latest(), { available: false });
  const next = await session();
  assert.equal((await save(next.captureId)).status, 204);
  sqlite.exec('UPDATE voice_continuity SET updated_at=0');
  assert.deepEqual(await latest(), { available: false });
  const open = await session();
  assert.equal((await request('DELETE', 'continuity')).status, 204);
  assert.equal((await save(open.captureId)).status, 409);
  assert.equal((await session()).captureId, undefined);
  assert.equal((await consent(false)).status, 204);
});

test('GET /v1/chat/suggestions rotates reviewed starters that still work at the text quota cap', async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrate(sqlite);
  const env = { DB: localD1(sqlite), FIREBASE_PROJECT_ID: 'sample-project',
    USE_RAG: 'false', FREE_DAILY_TEXT_LIMIT: '0', FREE_MONTHLY_TEXT_LIMIT: '0', FREE_DAILY_MEDIA_LIMIT: '1',
    GEMINI_API_KEY: 'test-key',
    AI_GATEWAY_BASE_URL: 'https://gateway.ai.cloudflare.com/v1/0123456789abcdef0123456789abcdef/test/google-ai-studio' };
  let providerCalls = 0;
  t.mock.method(globalThis, 'fetch', async input => {
    if (new URL(input).hostname === 'www.googleapis.com') {
      return Response.json({ keys: [localJwk] }, { headers: { 'cache-control': 'public, max-age=3600' } });
    }
    providerCalls++;
    return new Response(null, { status: 503 });
  });
  const fetchStarters = (uid, query = '?kind=starter') => app.fetch(new Request(`https://api.test/v1/chat/suggestions${query}`, {
    headers: uid ? { authorization: localCredentials(uid, env.FIREBASE_PROJECT_ID) } : {},
  }), env, { waitUntil() {} });

  assert.equal((await fetchStarters(null)).status, 401);
  assert.equal((await fetchStarters('starter-user', '?kind=followup')).status, 400);
  assert.equal((await fetchStarters('starter-user', '?kind=starter&language=bad%20lang')).status, 400);

  const res = await fetchStarters('starter-user');
  assert.equal(res.status, 200);
  assert.equal(res.headers.get('cache-control'), 'no-store');
  const body = await res.json();
  assert.equal(body.catalogVersion, '2026-11-24.1');
  assert.equal(body.items.length, 4);
  assert.equal(new Set(body.items.map(i => i.id)).size, 4);

  for (const item of body.items) {
    const tap = await app.fetch(new Request('https://api.test/v1/chat', {
      method: 'POST',
      headers: { authorization: localCredentials('starter-user', env.FIREBASE_PROJECT_ID), 'content-type': 'application/json' },
      body: JSON.stringify({ message: item.text, suggestion: { id: item.id, catalogVersion: body.catalogVersion } }),
    }), env, { waitUntil() {} });
    assert.equal(tap.status, 200);
    const result = await tap.json();
    const reviewed = reviewedSuggestion(item.id, body.catalogVersion, item.text, 'en', 'BSB');
    assert.ok(reviewed);
    assert.equal(result.reply, reviewed.reply);
    assert.deepEqual(result.citations, reviewed.citations);
    assert.equal(result.usage.dailyTextRemaining, 0);
    assert.equal(result.usage.monthlyTextRemaining, 0);
  }
  assert.equal(providerCalls, 0);

  // Non-English profiles receive an empty server starter list until localized reviewed entries exist.
  await app.fetch(new Request('https://api.test/v1/profile', {
    method: 'PUT',
    headers: { authorization: localCredentials('es-user', env.FIREBASE_PROJECT_ID), 'content-type': 'application/json' },
    body: JSON.stringify({ preferredLanguage: 'es', denomination: 'general', preferredTranslation: 'BSB' }),
  }), env, { waitUntil() {} });
  const esRes = await fetchStarters('es-user');
  assert.equal(esRes.status, 200);
  assert.deepEqual((await esRes.json()).items, []);
});

test('reviewed repeats use four saved answers before Gemini, with replay and early feedback', { timeout: 5000 }, async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrate(sqlite);
  const env = { DB: localD1(sqlite), FIREBASE_PROJECT_ID: 'sample-project',
    USE_RAG: 'false', FREE_DAILY_TEXT_LIMIT: '2', SAFETY_SCREEN_DAILY_LIMIT: '0', GEMINI_API_KEY: 'test-key',
    AI_GATEWAY_BASE_URL: 'https://gateway.ai.cloudflare.com/v1/0123456789abcdef0123456789abcdef/test/google-ai-studio' };
  const providerContexts = [];
  const providerStarted = Promise.withResolvers();
  const finishProvider = Promise.withResolvers();
  let holdProvider = false;
  t.mock.method(globalThis, 'fetch', async (input, init) => {
    if (new URL(input).hostname === 'www.googleapis.com') return Response.json({ keys: [localJwk] });
    providerContexts.push(JSON.parse(JSON.parse(init.body).contents[0].parts[0].text));
    if (holdProvider) {
      holdProvider = false;
      providerStarted.resolve();
      await finishProvider.promise;
    }
    const reply = {
      reply: 'Let’s consider a different example.', suggestedPrayer: null, avatarExpression: 'calm',
      detectedEmotion: 'calm', usedCitationIds: [], needsPastoralCare: false, crisis: false,
    };
    return Response.json({ candidates: [{ finishReason: 'STOP', content: { parts: [{ text: JSON.stringify(reply) }] } }] });
  });
  const request = ({ clientTurnId = randomUUID(), ...data }) =>
    app.fetch(new Request('https://api.test/v1/chat', {
      method: 'POST',
      headers: {
        authorization: localCredentials('repeat-user', env.FIREBASE_PROJECT_ID), 'content-type': 'application/json',
        'X-Client-Turn-Id': clientTurnId,
      },
      body: JSON.stringify(data),
    }), env, { waitUntil() {} });
  async function send(data) {
    const response = await request(data);
    const result = await response.json();
    assert.equal(response.status, 200, JSON.stringify(result));
    return result;
  }

  const message = 'What is grace, in simple words?';
  const firstSend = { message, clientTurnId: randomUUID(),
    suggestion: { id: 's.grace.meaning.v1', catalogVersion: '2026-11-24.1' } };
  const first = await send(firstSend);
  const { conversationId } = first;
  assert.deepEqual(await send(firstSend), first, 'lost first response replays without a known conversation ID');
  assert.equal(sqlite.prepare('SELECT count(*) AS n FROM messages WHERE conversation_id=?').get(conversationId).n, 2);
  assert.deepEqual(first.citations, []);

  const reviewed = [first.reply];
  for (let index = 0; index < 3; index++) {
    const followup = await send({ conversationId, message: message.toUpperCase() });
    assert.deepEqual(followup.citations, []);
    assert.equal(followup.usage.dailyTextRemaining, first.usage.dailyTextRemaining);
    reviewed.push(followup.reply);
  }
  assert.equal(new Set(reviewed).size, 4);
  assert.equal(providerContexts.length, 0);
  const exhaustedSend = { conversationId, message, clientTurnId: randomUUID(), suggestion: firstSend.suggestion };
  holdProvider = true;
  const generating = send(exhaustedSend);
  let concurrentRetry;
  try {
    await Promise.race([
      providerStarted.promise,
      generating.then(() => assert.fail('fifth turn completed without reaching Gemini')),
    ]);
    concurrentRetry = await request(exhaustedSend);
  } finally {
    finishProvider.resolve();
  }
  const generated = await generating;
  assert.equal(concurrentRetry.status, 409, 'an in-flight retry does not start a second turn');
  assert.equal(generated.reply, 'Let’s consider a different example.');
  assert.equal(generated.usage.dailyTextRemaining, first.usage.dailyTextRemaining - 1);
  assert.deepEqual(providerContexts.map(context => context.previousReviewedReplies), [reviewed]);
  assert.deepEqual(await send(exhaustedSend), generated);
  assert.equal(providerContexts.length, 1);

  const fresh = await send({ message });
  const early = await send({ conversationId: fresh.conversationId, message: "I still don't understand." });
  assert.equal(early.reply, generated.reply);
  assert.equal(early.usage.dailyTextRemaining, fresh.usage.dailyTextRemaining - 1);
  assert.deepEqual(providerContexts[1].previousReviewedReplies, [fresh.reply]);
  const remaining = await Promise.all(Array.from({ length: 3 }, () =>
    send({ conversationId: fresh.conversationId, message })));
  assert.equal(new Set([fresh.reply, ...remaining.map(reply => reply.reply)]).size, 4,
    'parallel deliberate repeats use the three distinct variants left after early feedback');
  assert.ok(remaining.every(reply => reply.usage.dailyTextRemaining === 0));
  assert.equal(providerContexts.length, 2);
  const atLimit = await request({ conversationId: fresh.conversationId, message });
  assert.equal(atLimit.status, 429);
  assert.equal((await atLimit.json()).code, 'quota_exceeded');
  assert.equal(providerContexts.length, 2, 'the quota refusal does not recycle the cache or regenerate');

  sqlite.prepare(`UPDATE messages SET created_at=datetime('now','-31 days')
    WHERE conversation_id=?`).run(fresh.conversationId);
  const afterRetention = await send({ conversationId: fresh.conversationId, message });
  assert.equal(afterRetention.usage.dailyTextRemaining, 0);
  assert.equal(providerContexts.length, 2, 'old rows waiting for cleanup do not exhaust the cache');
});

function routedChatFixture(t, overrides = {}) {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrate(sqlite);
  const env = {
    DB: localD1(sqlite), FIREBASE_PROJECT_ID: 'sample-project', USE_RAG: 'false',
    GEMINI_API_KEY: 'synthetic-key', ANTHROPIC_API_KEY: 'synthetic-fallback-key',
    AI_GATEWAY_BASE_URL: 'https://gateway.ai.cloudflare.com/v1/0123456789abcdef0123456789abcdef/test/google-ai-studio',
    AI_FALLBACK_ENABLED: 'true', AI_PRIMARY: 'gemini', AI_FALLBACK: 'anthropic',
    ANTHROPIC_MODEL: 'claude-haiku-5-5', FREE_DAILY_TEXT_LIMIT: '25', FREE_DAILY_MEDIA_LIMIT: '5',
    ...overrides,
  };
  const calls = [];
  const queued = [];
  t.mock.method(console, 'error', () => {});
  t.mock.method(globalThis, 'fetch', async (target, init) => {
    const url = new URL(target);
    if (url.hostname === 'www.googleapis.com') return Response.json({ keys: [localJwk] });
    calls.push({
      url, provider: url.hostname === 'api.anthropic.com' ? 'anthropic' : url.hostname === 'api.openai.com' ? 'openai' : 'gemini',
      headers: new Headers(init.headers), body: JSON.parse(init.body),
    });
    const respond = queued.shift();
    if (!respond) throw new Error('Unexpected provider request');
    return typeof respond === 'function' ? respond(init, url) : respond;
  });
  const uid = 'routed-chat-user';
  async function startRequest(path, data, stream = false, signal) {
    const work = [];
    const headers = { Authorization: localCredentials(uid, env.FIREBASE_PROJECT_ID) };
    if (!(data instanceof FormData)) headers['Content-Type'] = 'application/json';
    if (stream) headers.Accept = 'text/event-stream';
    const response = await app.fetch(new Request('https://api.test/v1/' + path, {
      method: 'POST', headers, signal, body: data instanceof FormData ? data : JSON.stringify(data),
    }), env, { waitUntil: p => work.push(p) });
    return { response, work };
  }
  async function request(path, data, stream = false, signal) {
    const { response, work } = await startRequest(path, data, stream, signal);
    const result = stream ? await response.text() : await response.json();
    await Promise.all(work);
    return { status: response.status, result };
  }
  return {
    sqlite, calls, queued,
    chat: (message = 'What does Romans 8:28 teach?', stream = false, signal) =>
      request('chat', { message, conversationId: 'routed-chat' }, stream, signal),
    startChatStream: message => startRequest('chat', { message, conversationId: 'routed-chat' }, true),
    vision: (prompt, image = new File([Uint8Array.of(0xff, 0xd8, 0xff, 0xe0)], 'synthetic.jpg'), signal) => {
      const form = new FormData();
      form.append('image', image);
      if (prompt) form.append('prompt', prompt);
      return request('vision', form, false, signal);
    },
    counts: (column = 'text_count') => ['daily_usage', 'monthly_usage'].map(table =>
      sqlite.prepare('SELECT ' + column + ' AS count FROM ' + table + ' WHERE user_id=?').get(uid)?.count ?? 0),
    attempts: () => sqlite.prepare(`SELECT provider, model, stage, ai_turn_id, latency_ms, input_tokens, output_tokens,
      fallback_reason, failure_reason, usage_known FROM telemetry_events WHERE event_type='ai_turn' ORDER BY rowid`).all()
      .map(row => ({ ...row })),
  };
}

const routedDraft = extra => ({
  reply: 'Here is a synthetic study answer.', suggestedPrayer: null, avatarExpression: 'calm',
  detectedEmotion: 'calm', usedCitationIds: [], needsPastoralCare: false, crisis: false, ...extra,
});
const geminiEnvelope = (text, finishReason = 'STOP') => ({
  candidates: [{ ...(finishReason ? { finishReason } : {}), content: { parts: [{ text }] } }],
  usageMetadata: { promptTokenCount: 2000, candidatesTokenCount: 300 },
});
const geminiDraft = extra => Response.json(geminiEnvelope(JSON.stringify(routedDraft(extra))));
const claudeMessage = (value, stop_reason = 'end_turn') => ({
  stop_reason, content: [{ type: 'text', text: JSON.stringify(value) }],
  usage: { input_tokens: 2000, output_tokens: 300 },
});
const claudeDraft = extra => Response.json(claudeMessage(routedDraft(extra)));
const netError = () => { throw new TypeError('mock network failure'); };
function modelEvents(...events) {
  return new Response(events.map(event => 'data: ' + JSON.stringify(event) + '\r\n\r\n').join(''),
    { headers: { 'Content-Type': 'text/event-stream' } });
}
function claudeEvents(extra) {
  return [
    { type: 'message_start', message: { stop_reason: null, content: [], usage: { input_tokens: 2000, output_tokens: 1 } } },
    { type: 'content_block_delta', delta: { type: 'text_delta', text: JSON.stringify(routedDraft(extra)) } },
    { type: 'message_delta', delta: { stop_reason: 'end_turn' }, usage: { output_tokens: 300 } },
    { type: 'message_stop' },
  ];
}
const unavailable = status => new Response(null, { status });

test('provider-routed Chat succeeds once on Gemini and sends the same grounded context to Haiku', async t => {
  const { chat, calls, queued, counts, attempts } = routedChatFixture(t);
  queued.push(geminiDraft({ needsPastoralCare: true }), unavailable(503), claudeDraft());
  assert.equal((await chat()).status, 200);
  assert.deepEqual(calls.map(call => call.provider), ['gemini']);
  assert.equal(calls[0].headers.get('cf-aig-max-attempts'), '1');
  assert.deepEqual(counts(), [1, 1]);

  const second = await chat();
  assert.equal(second.status, 200);
  assert.equal(second.result.reply, routedDraft().reply);
  assert.deepEqual(calls.map(call => call.provider), ['gemini', 'gemini', 'anthropic']);
  const primary = calls[1].body, fallback = calls[2].body;
  assert.equal(fallback.model, 'claude-haiku-5-5');
  assert.equal(calls[2].headers.get('x-api-key'), 'synthetic-fallback-key');
  assert.equal(primary.systemInstruction.parts[0].text, fallback.system);
  assert.match(fallback.system, /^You are Noah,/);
  assert.match(fallback.system, /Keep the reference out of the opening sentence/);
  assert.equal(fallback.output_config.effort, 'low');
  assert.deepEqual(primary.generationConfig.responseJsonSchema, fallback.output_config.format.schema);
  const payload = JSON.parse(fallback.messages[0].content[0].text);
  assert.equal(primary.contents[0].parts[0].text, fallback.messages[0].content[0].text);
  assert.equal(payload.history.length, 2);
  assert.equal(payload.RETRIEVED_SCRIPTURE[0].reference, 'Romans 8:28');
  assert.deepEqual(counts(), [2, 2]);
  assert.deepEqual(attempts().map(({ provider, fallback_reason, failure_reason, usage_known }) =>
    [provider, fallback_reason, failure_reason, usage_known]), [
    ['gemini', null, null, 1], ['gemini', null, 'upstream_503', 0], ['anthropic', 'upstream_503', null, 1],
  ]);
  const sample = attempts().at(-1);
  assert.ok(Number.isInteger(sample.latency_ms) && sample.latency_ms >= 0);
  assert.equal(sample.model, fallback.model);
  assert.deepEqual([sample.input_tokens, sample.output_tokens], [2000, 300]);
  const [firstTurn, primaryAttempt, fallbackAttempt] = attempts().map(item => item.ai_turn_id);
  assert.match(fallbackAttempt, /^[a-f0-9-]{36}$/);
  assert.equal(primaryAttempt, fallbackAttempt);
  assert.notEqual(firstTurn, fallbackAttempt);
});

test('each retryable failure uses Haiku exactly once', async t => {
  const cases = [
    ...[429, 500, 502, 503, 504].map(status => ['upstream_' + status, () => unavailable(status)]),
    ['network_error', netError],
    ['empty_response', () => Response.json({ candidates: [] })],
    ['empty_response without body', () => new Response()],
    ['empty_response in structured reply', () => geminiDraft({ reply: '   ' })],
    ['timeout', ({ signal }) => new Promise((_, reject) =>
      signal.addEventListener('abort', () => reject(signal.reason), { once: true }))],
  ];
  for (const [name, fail] of cases) await t.test(name, async subtest => {
    const { chat, calls, queued, counts, attempts } = routedChatFixture(subtest, {
      AI_GEMINI_FIRST_TOKEN_TIMEOUT_MS: name === 'timeout' ? '20' : '8000',
    });
    queued.push(fail, claudeDraft());
    assert.equal((await chat()).status, 200);
    assert.deepEqual(calls.map(call => call.provider), ['gemini', 'anthropic']);
    assert.deepEqual(counts(), [1, 1]);
    assert.equal(attempts().at(-1).fallback_reason, name.split(' ')[0]);
  });
});

test('both providers failing refunds exactly one reservation and returns the existing friendly error', async t => {
  const { chat, calls, queued, counts, sqlite, attempts } = routedChatFixture(t);
  queued.push(geminiDraft(), unavailable(503), unavailable(504));
  assert.equal((await chat()).status, 200);
  assert.deepEqual(await chat(), { status: 503, result: { error: 'Service unavailable' } });
  assert.deepEqual(calls.map(call => call.provider), ['gemini', 'gemini', 'anthropic']);
  assert.deepEqual(counts(), [1, 1]);
  assert.equal(sqlite.prepare('SELECT count(*) AS n FROM messages').get().n, 2);
  assert.equal(attempts().at(-1).failure_reason, 'upstream_504');
});

test('a missing Haiku key preserves Gemini-only Chat behavior', async t => {
  const { chat, calls, queued, counts, sqlite } = routedChatFixture(t, { ANTHROPIC_API_KEY: '   ' });
  queued.push(unavailable(503), geminiDraft());
  assert.equal((await chat()).status, 200);
  assert.match(calls[1].url.pathname, /gemini-3\.5-flash-lite:generateContent$/);
  assert.deepEqual(calls.map(call => call.provider), ['gemini', 'gemini']);
  assert.deepEqual(counts(), [1, 1]);
  assert.equal(sqlite.prepare('SELECT count(*) AS n FROM llm_circuit').get().n, 0);
});

test('disconnected JSON Chat and Photo Study cancel the primary and refund without Haiku', async t => {
  const { chat, vision, calls, queued, counts, sqlite, attempts } = routedChatFixture(t);
  for (const request of [
    signal => chat(undefined, false, signal),
    signal => vision(undefined, undefined, signal),
  ]) {
    const connection = new AbortController();
    const started = Promise.withResolvers();
    queued.push(({ signal }) => new Promise((_, reject) => {
      signal.addEventListener('abort', () => reject(signal.reason), { once: true });
      started.resolve();
    }));
    const response = request(connection.signal);
    await started.promise;
    connection.abort();
    assert.equal((await response).status, 503);
    assert.equal(attempts().at(-1).failure_reason, 'client_disconnected');
  }
  assert.deepEqual(calls.map(call => call.provider), ['gemini', 'gemini']);
  assert.deepEqual(counts(), [0, 0]);
  assert.deepEqual(counts('media_count'), [0, 0]);
  assert.equal(sqlite.prepare('SELECT count(*) AS n FROM messages').get().n, 0);
  assert.equal(sqlite.prepare('SELECT count(*) AS n FROM llm_circuit').get().n, 0);
});

test('SSE falls back before text, uses a first-token deadline, and ends cleanly after partial text', async t => {
  const { chat, calls, queued, counts, attempts } = routedChatFixture(t, { AI_GEMINI_FIRST_TOKEN_TIMEOUT_MS: '40' });
  const timedOut = new Response(new ReadableStream({
    start(controller) {
      controller.enqueue(new TextEncoder().encode('data: {"usageMetadata":{"promptTokenCount":4}}\n\n'));
    },
  }));
  queued.push(timedOut, modelEvents(...claudeEvents()),
    modelEvents(geminiEnvelope('{"reply":"partial upstream secret', null)),
    modelEvents(geminiEnvelope(JSON.stringify(routedDraft()))));

  const recovered = await chat(undefined, true);
  assert.equal(recovered.status, 200);
  assert.match(recovered.result, /event: complete/);
  assert.doesNotMatch(recovered.result, /event: error/);
  assert.match(calls[0].url.pathname, /:streamGenerateContent$/);
  assert.equal(calls[0].url.searchParams.get('alt'), 'sse');
  assert.equal(calls[1].body.stream, true);
  assert.equal(attempts()[1].fallback_reason, 'timeout');
  assert.equal(attempts()[1].output_tokens, 300);
  assert.deepEqual(counts(), [1, 1]);

  const broken = await chat(undefined, true);
  assert.match(broken.result, /event: error\ndata: {"status":503,"code":"network_error"}/);
  assert.doesNotMatch(broken.result, /partial upstream secret|event: complete/);
  assert.deepEqual(calls.map(call => call.provider), ['gemini', 'anthropic', 'gemini']);
  assert.deepEqual(counts(), [1, 1]);
  assert.match((await chat(undefined, true)).result, /event: complete/);
  assert.equal(calls.at(-1).provider, 'gemini');
  assert.deepEqual(counts(), [2, 2]);
});

test('an empty completed upstream SSE reply can fall back before any client text', async t => {
  const { chat, calls, queued, counts, attempts } = routedChatFixture(t);
  queued.push(modelEvents(geminiEnvelope(JSON.stringify(routedDraft({ reply: '' })))),
    modelEvents(...claudeEvents()));
  const { result } = await chat(undefined, true);
  assert.match(result, /event: complete/);
  assert.doesNotMatch(result, /event: error/);
  assert.deepEqual(calls.map(call => call.provider), ['gemini', 'anthropic']);
  assert.equal(attempts().at(-1).fallback_reason, 'empty_response');
  assert.deepEqual(counts(), [1, 1]);
});

test('primary circuit opens on five failures within 60 seconds and closes after two minutes', async t => {
  const { chat, calls, queued, attempts } = routedChatFixture(t);
  const start = Date.now();
  const clock = t.mock.method(Date, 'now', () => start);
  for (const offset of [0, 1000, 61_001, 62_000, 63_000, 64_000, 65_000]) {
    clock.mock.mockImplementation(() => start + offset);
    queued.push(unavailable(503), claudeDraft());
    assert.equal((await chat()).status, 200);
    assert.deepEqual(calls.slice(-2).map(call => call.provider), ['gemini', 'anthropic']);
  }
  clock.mock.mockImplementation(() => start + 184_999);
  queued.push(claudeDraft());
  assert.equal((await chat()).status, 200);
  assert.equal(attempts().at(-1).fallback_reason, 'circuit_open');
  assert.equal(calls.filter(call => call.provider === 'gemini').length, 7);
  clock.mock.mockImplementation(() => start + 185_000);
  queued.push(geminiDraft());
  assert.equal((await chat()).status, 200);
  assert.equal(calls.at(-1).provider, 'gemini');
});

test('local crisis and medical responses bypass providers and RAG before text, SSE, or photo quota', async t => {
  const { chat, vision, calls, counts, sqlite, attempts } = routedChatFixture(t, { USE_RAG: 'true' });
  const crisis = 'I want to die.';
  const medical = "I'm having a heart attack.";
  assert.equal((await chat(crisis)).result.crisis, true);
  assert.match((await chat(medical, true)).result, /medical emergency/);
  assert.equal((await vision(crisis)).result.crisis, true);
  assert.match((await vision(medical)).result.reply, /medical emergency/);
  assert.deepEqual(calls, []);
  assert.deepEqual(counts(), [0, 0]);
  assert.deepEqual(counts('media_count'), [0, 0]);
  assert.deepEqual(attempts(), []);
  assert.equal(sqlite.prepare('SELECT count(*) AS n FROM messages').get().n, 0);
});

test('provider refusals return the existing safety reply without crossing providers', async t => {
  const { chat, vision, calls, queued, counts, sqlite } = routedChatFixture(t);
  queued.push(Response.json({ promptFeedback: { blockReason: 'SAFETY' }, candidates: [] }),
    modelEvents(geminiEnvelope('{"reply":"unsafe partial', null), { candidates: [{ finishReason: 'PROHIBITED_CONTENT' }] }),
    Response.json({ candidates: [{ safetyRatings: [{ blocked: true }] }] }),
    geminiDraft({ crisis: true, reply: '' }),
    Response.json({ candidates: [{ finishReason: 'IMAGE_SAFETY' }] }),
    unavailable(500), Response.json(claudeMessage(routedDraft(), 'refusal')));
  const first = await chat();
  assert.equal(first.result.crisis, true);
  assert.equal(first.result.offerEligible, false);
  const sse = await chat(undefined, true);
  assert.match(sse.result, /"crisis":true/);
  assert.doesNotMatch(sse.result, /unsafe partial|event: error/);
  assert.equal((await chat()).result.crisis, true);
  assert.equal((await chat()).result.crisis, true);
  assert.equal((await vision()).result.crisis, true);
  assert.equal((await chat()).result.crisis, true);
  assert.deepEqual(calls.map(call => call.provider), Array(6).fill('gemini').concat('anthropic'));
  assert.deepEqual(counts(), [0, 0]);
  assert.deepEqual(counts('media_count'), [0, 0]);
  assert.equal(sqlite.prepare('SELECT second FROM llm_circuit').get().second, 0);
});

test('Photo Study uses Haiku for image OCR and explanation under one media reservation', async t => {
  const { vision, calls, queued, counts, attempts } = routedChatFixture(t);
  const text = 'Psalm 23. Synthetic study notes.';
  queued.push(unavailable(503), Response.json(claudeMessage({ extractedText: text, suggestedReference: 'Psalm 23' })),
    unavailable(502), claudeDraft());
  const { status, result } = await vision(undefined, new File(['RIFF0000WEBP'], 'synthetic.webp'));
  assert.equal(status, 200);
  assert.equal(result.extractedText, text);
  assert.equal(result.reply, routedDraft().reply);
  assert.deepEqual(counts('media_count'), [1, 1]);
  assert.deepEqual(counts(), [0, 0]);
  assert.deepEqual(calls.map(call => call.provider), ['gemini', 'anthropic', 'gemini', 'anthropic']);
  const primaryOcr = calls[0].body, backupOcr = calls[1].body;
  assert.equal(primaryOcr.systemInstruction.parts[0].text, backupOcr.system);
  assert.deepEqual(backupOcr.messages[0].content[1], {
    type: 'image',
    source: { type: 'base64', media_type: 'image/webp', data: Buffer.from('RIFF0000WEBP').toString('base64') },
  });
  assert.equal(JSON.parse(calls[3].body.messages[0].content[0].text).photoText, text);
  assert.deepEqual(attempts().filter(sample => sample.provider === 'anthropic')
    .map(sample => [sample.stage, sample.fallback_reason]), [['vision_ocr', 'upstream_503'], ['vision', 'upstream_502']]);
});

function setRouting(sqlite, targets) {
  sqlite.prepare(`INSERT INTO llm_routing_policy(id, targets_json) VALUES (1, ?)
    ON CONFLICT(id) DO UPDATE SET targets_json=excluded.targets_json`).run(JSON.stringify(targets));
}

function openAiEnvelope(draft) {
  return {
    status: 'completed', output: [{ content: [{ type: 'output_text', text: JSON.stringify(draft) }] }],
    usage: { input_tokens: 200, output_tokens: 30, input_tokens_details: { cached_tokens: 10 } },
  };
}

test('Photo Study keeps one D1 policy while later turns see a remote model change', async t => {
  const { sqlite, vision, chat, calls, queued, counts, attempts } = routedChatFixture(t, {
    OPENAI_API_KEY: 'synthetic-openai-key',
  });
  setRouting(sqlite, [{ provider: 'openai', model: 'gpt-5.4-mini' }]);
  const note = 'Patience makes room for growth.';
  queued.push(() => {
    setRouting(sqlite, [{ provider: 'gemini', model: 'gemini-test-override' }]);
    return Response.json(openAiEnvelope({ extractedText: note, suggestedReference: null }));
  }, Response.json(openAiEnvelope(routedDraft())), geminiDraft());

  const photo = await vision();
  assert.equal(photo.status, 200);
  assert.equal(photo.result.extractedText, note);
  assert.equal(photo.result.reply, routedDraft().reply);
  assert.deepEqual(counts('media_count'), [1, 1]);
  assert.deepEqual(counts(), [0, 0]);
  assert.equal((await chat()).status, 200);
  assert.deepEqual(calls.map(call => call.provider), ['openai', 'openai', 'gemini']);
  const ocr = calls[0];
  assert.equal(ocr.url.href, 'https://api.openai.com/v1/responses');
  assert.equal(ocr.headers.get('authorization'), 'Bearer synthetic-openai-key');
  assert.equal(ocr.body.store, false);
  assert.equal(ocr.body.model, 'gpt-5.4-mini');
  assert.equal(ocr.body.text.format.strict, true);
  assert.deepEqual(ocr.body.input[0].content[1], {
    type: 'input_image', detail: 'auto', image_url: 'data:image/jpeg;base64,/9j/4A==',
  });
  assert.equal(JSON.parse(calls[1].body.input[0].content[0].text).photoText, note);
  assert.match(calls[2].url.pathname, /gemini-test-override:generateContent$/);
  assert.equal(attempts()[0].output_tokens, 30);
});

test('ordered three-provider routing treats Haiku overload as retryable under one quota charge', async t => {
  const { sqlite, chat, calls, queued, counts, attempts } = routedChatFixture(t, {
    OPENAI_API_KEY: 'synthetic-openai-key',
  });
  setRouting(sqlite, [{ provider: 'anthropic' }, { provider: 'openai' }, { provider: 'gemini' }]);
  queued.push(unavailable(529), unavailable(503), geminiDraft());
  assert.equal((await chat()).status, 200);
  assert.deepEqual(calls.map(call => call.provider), ['anthropic', 'openai', 'gemini']);
  assert.deepEqual(attempts().map(row => row.fallback_reason), [null, 'upstream_529', 'upstream_503']);
  assert.deepEqual(counts(), [1, 1]);
});

test('three provider failures refund the reservation without saving a turn', async t => {
  const { sqlite, chat, calls, queued, counts } = routedChatFixture(t, {
    OPENAI_API_KEY: 'synthetic-openai-key',
  });
  setRouting(sqlite, [{ provider: 'gemini' }, { provider: 'anthropic' }, { provider: 'openai' }]);
  queued.push(geminiDraft(), unavailable(503), unavailable(503), unavailable(503));
  assert.equal((await chat()).status, 200);
  assert.equal((await chat()).status, 503);
  assert.deepEqual(calls.map(call => call.provider), ['gemini', 'gemini', 'anthropic', 'openai']);
  assert.deepEqual(counts(), [1, 1]);
  assert.equal(sqlite.prepare('SELECT count(*) AS n FROM messages').get().n, 2);
});

test('OpenAI SSE carries a validated reply and a refusal never crosses providers', async t => {
  const { sqlite, chat, calls, queued, counts } = routedChatFixture(t, {
    OPENAI_API_KEY: 'synthetic-openai-key',
  });
  setRouting(sqlite, [{ provider: 'openai' }, { provider: 'gemini' }]);
  queued.push(
    modelEvents({ type: 'response.output_text.delta', delta: '{"reply":' },
      { type: 'response.completed', response: openAiEnvelope(routedDraft()) }),
    modelEvents({ type: 'response.refusal.delta', delta: 'refused' }),
    Response.json({ error: { code: 'content_policy_violation' } }, { status: 400 }),
    modelEvents({ type: 'response.output_text.delta', delta: '{"reply":"unfinished' }),
  );
  assert.match((await chat(undefined, true)).result, /event: complete/);
  const refusal = (await chat(undefined, true)).result;
  assert.match(refusal, /"crisis":true/);
  assert.doesNotMatch(refusal, /event: error|refused/);
  assert.equal((await chat()).result.crisis, true);
  const interrupted = (await chat(undefined, true)).result;
  assert.match(interrupted, /event: error/);
  assert.doesNotMatch(interrupted, /event: complete|unfinished/);
  assert.deepEqual(calls.map(call => call.provider), ['openai', 'openai', 'openai', 'openai']);
  assert.deepEqual(counts(), [1, 1]);
});

test('an invalid or uncredentialed remote routing policy uses environment defaults', async t => {
  const { sqlite, chat, calls, queued, counts } = routedChatFixture(t);
  setRouting(sqlite, [{ provider: 'openai' }]);
  queued.push(geminiDraft());
  assert.equal((await chat()).status, 200);
  setRouting(sqlite, [{ provider: 'anthropic' }, { provider: 'anthropic' }]);
  queued.push(geminiDraft());
  assert.equal((await chat()).status, 200);
  assert.deepEqual(calls.map(call => call.provider), ['gemini', 'gemini']);
  assert.deepEqual(counts(), [2, 2]);
});

if (process.env.LIVE_ANTHROPIC_SMOKE === '1') {
  function liveHaikuFixture(t) {
    const apiKey = process.env.ANTHROPIC_API_KEY?.trim();
    assert.ok(apiKey, 'Set ANTHROPIC_API_KEY in backend/.dev.vars before running the smoke test');
    const liveFetch = globalThis.fetch;
    const requestHaiku = (init, url) => {
      assert.equal(url.href, 'https://api.anthropic.com/v1/messages');
      return liveFetch(url, init);
    };
    return { ...routedChatFixture(t, { ANTHROPIC_API_KEY: apiKey }), requestHaiku };
  }

  test('live Haiku smoke after a simulated Gemini 503', async t => {
    const { chat, calls, queued, counts, attempts, requestHaiku } = liveHaikuFixture(t);
    for (const stream of [false, true]) {
      queued.push(unavailable(503), requestHaiku);
      const { status, result } = await chat('Explain Romans 8:28 in plain language. Keep the verse reference in the citation card.', stream);
      const sample = attempts().at(-1);
      const failure = sample?.failure_reason ?? 'No validated reply';
      assert.equal(status, 200, failure);
      let reply = result;
      if (stream) {
        const payload = result.match(/^event: complete\ndata: (.+)$/m)?.[1];
        assert.ok(payload, failure);
        reply = JSON.parse(payload);
      }
      assert.equal(reply.crisis, false);
      assert.ok(reply.reply?.trim());
      assert.ok(reply.citations.some(citation => citation.reference === 'Romans 8:28'));
      assert.deepEqual(calls.slice(-2).map(call => call.provider), ['gemini', 'anthropic']);
      assert.equal(sample.model, 'claude-haiku-5-5');
      assert.equal(sample.fallback_reason, 'upstream_503');
      assert.equal(sample.usage_known, 1);
      assert.deepEqual(counts(), stream ? [2, 2] : [1, 1]);
    }
  });

  test('live Haiku Photo Study smoke after simulated Gemini 503s', async t => {
    const { vision, calls, queued, counts, attempts, requestHaiku } = liveHaikuFixture(t);
    const bytes = readFileSync(new URL('./fixtures/synthetic-study-note.webp', import.meta.url));
    queued.push(unavailable(503), requestHaiku, unavailable(503), requestHaiku);
    const { status, result } = await vision('Explain this study note in one short sentence.',
      new File([bytes], 'synthetic-study-note.webp', { type: 'image/webp' }));
    const samples = attempts();
    assert.equal(status, 200, samples.at(-1)?.failure_reason ?? 'No validated photo reply');
    assert.equal(result.crisis, false);
    assert.match(result.extractedText, /a garden grows slowly\./i);
    assert.match(result.extractedText, /patience makes room for growth\./i);
    assert.match(result.reply, /garden|grow(?:s|ing|th)?/i);
    assert.match(result.reply, /patien(?:ce|t)|takes? time|wait/i);

    assert.deepEqual(calls.map(call => call.provider), ['gemini', 'anthropic', 'gemini', 'anthropic']);
    assert.deepEqual(calls[1].body.messages[0].content[1], {
      type: 'image', source: { type: 'base64', media_type: 'image/webp', data: bytes.toString('base64') },
    });
    assert.equal(JSON.parse(calls[3].body.messages[0].content[0].text).photoText, result.extractedText);
    assert.deepEqual(samples.map(({ provider, stage, fallback_reason, failure_reason }) =>
      [provider, stage, fallback_reason, failure_reason]), [
      ['gemini', 'vision_ocr', null, 'upstream_503'], ['anthropic', 'vision_ocr', 'upstream_503', null],
      ['gemini', 'vision', null, 'upstream_503'], ['anthropic', 'vision', 'upstream_503', null],
    ]);
    for (const sample of [samples[1], samples[3]]) {
      assert.equal(sample.model, 'claude-haiku-5-5');
      assert.equal(sample.usage_known, 1);
      assert.ok(sample.input_tokens > 0 && sample.output_tokens > 0);
    }
    assert.match(samples[0].ai_turn_id, /^[a-f0-9-]{36}$/);
    assert.equal(new Set(samples.map(sample => sample.ai_turn_id)).size, 1);
    assert.deepEqual(counts('media_count'), [1, 1]);
    assert.deepEqual(counts(), [0, 0]);
  });

  test('live Haiku streaming cancellation refunds exactly once', async t => {
    const { chat, startChatStream, sqlite, calls, queued, counts, attempts, requestHaiku } = liveHaikuFixture(t);
    const history = sqlite.prepare('SELECT * FROM messages ORDER BY rowid');
    queued.push(geminiDraft());
    assert.equal((await chat('Give me one short word of encouragement.')).status, 200);
    const saved = history.all();
    assert.equal(saved.length, 2);
    assert.deepEqual(counts(), [1, 1]);

    const receivedText = Promise.withResolvers();
    const cancelled = Promise.withResolvers();
    const encoder = new TextEncoder();
    let providerSignal;
    queued.push(unavailable(503), async (init, url) => {
      providerSignal = init.signal;
      const upstream = await requestHaiku(init, url);
      if (!upstream.ok) return upstream;
      const events = providerEvents(upstream, init.signal);
      let sawText = false;
      return new Response(new ReadableStream({
        async pull(controller) {
          // Hold after a real delta is consumed so a fast upstream cannot finish before cancellation.
          if (sawText) {
            receivedText.resolve();
            return cancelled.promise;
          }
          const { value, done } = await events.next();
          if (done) {
            controller.close();
            return;
          }
          sawText = value.type === 'content_block_delta' && value.delta?.type === 'text_delta' && !!value.delta.text?.trim();
          controller.enqueue(encoder.encode('data: ' + JSON.stringify(value) + '\n\n'));
        },
        async cancel() {
          cancelled.resolve();
          await events.return();
        },
      }, { highWaterMark: 0 }), { headers: { 'Content-Type': 'text/event-stream' } });
    });

    const { response, work } = await startChatStream('Explain five ways to practice patience while tending a garden.');
    assert.equal(response.status, 200);
    const reader = response.body.getReader();
    const finished = Promise.all(work);
    try {
      await Promise.race([
        receivedText.promise,
        finished.then(() => assert.fail(attempts().at(-1)?.failure_reason ?? 'No Haiku text delta before completion')),
      ]);
      assert.deepEqual(counts(), [2, 2]);
      assert.deepEqual(history.all(), saved);
      const decoder = new TextDecoder();
      assert.match(decoder.decode((await reader.read()).value), /event: status\ndata: {"stage":"preparing"}/);
      assert.match(decoder.decode((await reader.read()).value), /event: status\ndata: {"stage":"generating"}/);
    } finally {
      await reader.cancel();
      await finished;
    }

    assert.equal(providerSignal.aborted, true);
    assert.deepEqual(calls.map(call => call.provider), ['gemini', 'gemini', 'anthropic']);
    const sample = attempts().at(-1);
    assert.equal(sample.model, 'claude-haiku-5-5');
    assert.equal(sample.fallback_reason, 'upstream_503');
    assert.equal(sample.failure_reason, 'client_disconnected');
    assert.deepEqual(counts(), [1, 1]);
    assert.deepEqual(history.all(), saved);
  });
}

test('LIVE_CALL_ACCESS=all opens Live Talk routes to signed-in users with Free/Plus daily start limits', async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrate(sqlite);
  const baseEnv = {
    DB: localD1(sqlite),
    FIREBASE_PROJECT_ID: 'sample-project',
    GEMINI_API_KEY: 'test-key',
    LIVE_CALL_MODEL: 'gemini-live-test',
    LIVE_CALL_TEST_UID: 'pilot',
  };
  let providerCalls = 0;
  t.mock.method(globalThis, 'fetch', async input => {
    if (new URL(input).hostname === 'www.googleapis.com') {
      return Response.json({ keys: [localJwk] }, { headers: { 'cache-control': 'public, max-age=3600' } });
    }
    providerCalls++;
    return Response.json({ name: 'auth_tokens/open-token' });
  });

  const session = (uid, bindings) => app.fetch(new Request('https://api.test/v1/live-call/session', {
    method: 'POST',
    headers: uid ? { Authorization: localCredentials(uid, baseEnv.FIREBASE_PROJECT_ID) } : {},
  }), bindings);
  const relay = (uid, bindings) => app.fetch(new Request('https://api.test/v1/live-call/relay', {
    headers: { Authorization: localCredentials(uid, baseEnv.FIREBASE_PROJECT_ID) },
  }), bindings);
  const continuity = (uid, bindings) => app.fetch(new Request('https://api.test/v1/live-call/continuity/latest', {
    headers: { Authorization: localCredentials(uid, baseEnv.FIREBASE_PROJECT_ID) },
  }), bindings);
  const reviewedStarter = (uid, bindings) => app.fetch(new Request('https://api.test/v1/live-call/reviewed-starter', {
    headers: { Authorization: localCredentials(uid, baseEnv.FIREBASE_PROJECT_ID) },
  }), bindings);

  // Pilot-only stays the default when LIVE_CALL_ACCESS is unset or not 'all'.
  assert.equal((await session('free-user', baseEnv)).status, 404);
  assert.equal((await relay('free-user', baseEnv)).status, 404);
  assert.equal((await session('free-user', { ...baseEnv, LIVE_CALL_ACCESS: 'pilot' })).status, 404);

  const openEnv = { ...baseEnv, LIVE_CALL_ACCESS: 'all' };
  // Unset LIVE_CALL_MODEL still 404s even when LIVE_CALL_ACCESS=all.
  assert.equal((await session('free-user', { ...openEnv, LIVE_CALL_MODEL: undefined })).status, 404);
  assert.equal((await relay('free-user', { ...openEnv, LIVE_CALL_MODEL: undefined })).status, 404);
  assert.equal((await session(null, openEnv)).status, 401);

  // Non-pilot users pass the access gate across session, relay, continuity, and reviewed-starter.
  assert.equal((await relay('free-user', openEnv)).status, 426);
  assert.equal((await continuity('free-user', openEnv)).status, 200);
  assert.equal((await reviewedStarter('free-user', openEnv)).status, 200);

  // Free user gets default 2 starts/UTC day; 3rd start gets 429 live_call_quota.
  assert.equal((await session('free-user', openEnv)).status, 200);
  assert.equal((await session('free-user', openEnv)).status, 200);
  const callsBeforeThird = providerCalls;
  const thirdFree = await session('free-user', openEnv);
  assert.equal(thirdFree.status, 429);
  assert.equal((await thirdFree.json()).code, 'live_call_quota');
  assert.ok(Number(thirdFree.headers.get('Retry-After')) > 0);
  assert.equal(providerCalls, callsBeforeThird);

  // LIVE_CALL_FREE_DAILY_STARTS=0 (and negative clamped to 0) rejects Free user straight away.
  const zeroFree = await session('zero-free-user', { ...openEnv, LIVE_CALL_FREE_DAILY_STARTS: '0' });
  assert.equal(zeroFree.status, 429);
  assert.equal((await zeroFree.json()).code, 'live_call_quota');
  assert.ok(Number(zeroFree.headers.get('Retry-After')) > 0);
  const clampedLow = await session('clamped-low-user', { ...openEnv, LIVE_CALL_FREE_DAILY_STARTS: '-3' });
  assert.equal(clampedLow.status, 429);

  // LIVE_CALL_FREE_DAILY_STARTS clamps at 10.
  for (let i = 0; i < 10; i++) {
    assert.equal((await session('clamped-high-user', { ...openEnv, LIVE_CALL_FREE_DAILY_STARTS: '99' })).status, 200);
  }
  assert.equal((await session('clamped-high-user', { ...openEnv, LIVE_CALL_FREE_DAILY_STARTS: '99' })).status, 429);

  // Verified Plus user gets 10 starts/UTC day even when LIVE_CALL_FREE_DAILY_STARTS=0.
  sqlite.prepare(`INSERT INTO users (id, billing_plan, billing_status, is_pro, pro_expires_at)
    VALUES ('plus-user', 'plus', 'active', 1, '2099-01-01T00:00:00Z')`).run();
  for (let i = 0; i < 10; i++) {
    assert.equal((await session('plus-user', { ...openEnv, LIVE_CALL_FREE_DAILY_STARTS: '0' })).status, 200);
  }
  const eleventhPlus = await session('plus-user', { ...openEnv, LIVE_CALL_FREE_DAILY_STARTS: '0' });
  assert.equal(eleventhPlus.status, 429);
  assert.equal((await eleventhPlus.json()).code, 'live_call_quota');
});
