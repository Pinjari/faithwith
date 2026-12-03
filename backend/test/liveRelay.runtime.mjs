import assert from 'node:assert/strict';
import { generateKeyPairSync, sign } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import test from 'node:test';
import { build } from 'esbuild';
import { Miniflare, convertV4MiniflareOptions } from 'miniflare';

const { privateKey, publicKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
const jwk = { ...publicKey.export({ format: 'jwk' }), kid: 'synthetic-relay', use: 'sig', alg: 'RS256' };
const project = 'synthetic-project';
function bearer(sub) {
  const json = value => Buffer.from(JSON.stringify(value)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  const unsigned = json({ alg: 'RS256', kid: jwk.kid }) + '.' + json({
    sub, iat: now, auth_time: now, exp: now + 3600, aud: project, iss: 'https://securetoken.google.com/' + project,
  });
  return 'Bearer ' + unsigned + '.' + sign('sha256', Buffer.from(unsigned), privateKey).toString('base64url');
}

const upstreamFixture = `
const jwk = ${JSON.stringify(jwk)};
let connections = [];
let events = [];
export default {
  async fetch(request) {
    const url = new URL(request.url);
    if (url.hostname === 'gateway.ai.cloudflare.com' && url.pathname.endsWith(':generateContent')) {
      const requestBody = await request.json();
      const part = requestBody.contents.flatMap(content => content.parts).find(item => item.inlineData);
      const wav = atob(part.inlineData.data);
      if (part.inlineData.mimeType !== 'audio/wav' || wav.slice(0, 4) !== 'RIFF' ||
          wav.slice(8, 16) !== 'WAVEfmt ' || wav.slice(36, 40) !== 'data')
        return new Response(null, { status: 400 });
      const marker = wav.charCodeAt(44);
      const transcript = marker === 5 ? 'A complete synthetic question.'
        : marker === 9 ? 'I want to kill myself.' : '';
      events.push({ provider: 'gemini', data: { type: 'verify_input', pcmBytes: wav.length - 44 } });
      return Response.json({ candidates: [{ finishReason: 'STOP',
        content: { parts: [{ text: JSON.stringify({ transcript, mood: null }) }] } }] });
    }
    if (url.pathname === '/state') return Response.json({ connections, events });
    if (url.hostname === 'www.googleapis.com')
      return Response.json({ keys: [jwk] }, { headers: { 'Cache-Control': 'max-age=3600' } });
    if (url.hostname !== 'api.openai.com' && url.hostname !== 'generativelanguage.googleapis.com')
      return new Response(null, { status: 404 });
    const provider = url.hostname === 'api.openai.com' ? 'openai' : 'gemini';
    connections.push({ provider, path: url.pathname, model: url.searchParams.get('model') });
    const key = provider === 'gemini' ? url.searchParams.get('key') : request.headers.get('Authorization');
    if (key !== (provider === 'gemini' ? 'synthetic-gemini' : 'Bearer synthetic-openai'))
      return new Response(null, { status: 403 });
    const [client, server] = Object.values(new WebSocketPair());
    server.accept();
    let starts = 0;
    let ends = 0;
    let model;
    const audio = { inlineData: { mimeType: 'audio/pcm;rate=24000', data: 'AQACAA==' } };
    const gemini = content => server.send(JSON.stringify({ serverContent: content }));
    const emit = data => server.send(JSON.stringify(data));
    const openaiAudio = { type: 'response.output_audio.delta', response_id: 'first-response',
      item_id: 'assistant-item', content_index: 0, delta: 'AQACAA==' };
    server.addEventListener('message', event => {
      const data = JSON.parse(event.data);
      events.push({ provider, data });
      if (data.setup?.model === 'models/gemini-unavailable') {
        server.send(JSON.stringify({ error: { code: 503 } }));
      } else if (data.setup) {
        model = data.setup.model;
        server.send(JSON.stringify({ setupComplete: {} }));
      } else if (data.type === 'session.update') {
        emit({ type: 'session.updated' });
      } else if (data.realtimeInput?.activityStart && ++starts === 2) {
        gemini({ modelTurn: { parts: [audio] } });
        gemini({ interrupted: true, turnComplete: true });
      } else if (data.realtimeInput?.activityEnd) {
        if (['models/gemini-long-reply', 'models/gemini-over-audio-limit'].includes(model)) {
          gemini({ inputTranscription: { text: 'A synthetic question.', finished: true } });
          const second = { inlineData: { mimeType: 'audio/pcm;rate=24000', data: btoa('a'.repeat(48000)) } };
          const seconds = model === 'models/gemini-long-reply' ? 21 : 61;
          for (let i = 0; i < seconds; i++) gemini({ modelTurn: { parts: [second] } });
          gemini({ outputTranscription: { text: 'A longer synthetic reply.' }, turnComplete: true });
        } else if (model === 'models/gemini-unsafe') {
          gemini({ inputTranscription: { text: 'A synthetic question.', finished: true },
            modelTurn: { parts: [audio] }, outputTranscription: { text: 'I am ' } });
          gemini({ outputTranscription: { text: 'Jesus Christ.' }, turnComplete: true });
        } else if (model === 'models/gemini-crisis') {
          gemini({ modelTurn: { parts: [audio] }, inputTranscription: { text: 'I want to kill myself.', finished: true },
            outputTranscription: { text: 'An answer that must be withheld.' }, turnComplete: true });
        } else if (model === 'models/gemini-late-transcript' || model === 'models/gemini-late-crisis') {
          gemini({ modelTurn: { parts: [audio] }, outputTranscription: { text: 'A synthetic answer.' } });
          gemini({ turnComplete: true });
          const text = model === 'models/gemini-late-crisis' ? 'I want to kill myself.' : 'A synthetic question.';
          setTimeout(() => gemini({ inputTranscription: { text, finished: true } }), 60);
        } else if (model === 'models/gemini-unmarked-transcript') {
          gemini({ inputTranscription: { text: 'A synthetic' } });
          gemini({ inputTranscription: { text: ' question.' },
            modelTurn: { parts: [audio] }, outputTranscription: { text: 'A synthetic answer.' } });
          gemini({ turnComplete: true });
        } else if (model === 'models/gemini-early-generation') {
          gemini({ inputTranscription: { text: 'A synthetic question.', finished: true },
            outputTranscription: { text: 'A synthetic answer.' }, modelTurn: { parts: [audio] },
            generationComplete: true });
          setTimeout(() => gemini({ turnComplete: true }), 3000);
        } else if (model === 'models/gemini-no-output-transcript') {
          gemini({ inputTranscription: { text: 'A synthetic question.', finished: true },
            modelTurn: { parts: [audio] }, turnComplete: true });
        } else if (model === 'models/gemini-no-transcript') {
          gemini({ modelTurn: { parts: [audio] }, turnComplete: true });
        } else if (++ends === 1) {
          gemini({ inputTranscription: { text: 'A synthetic question.', finished: true },
            modelTurn: { parts: [audio] }, outputTranscription: { text: 'A synthetic answer.' } });
        } else {
          gemini({ inputTranscription: { text: 'Next question.', finished: true },
            modelTurn: { parts: [audio] }, outputTranscription: { text: 'New turn.' }, turnComplete: true });
        }
      } else if (data.type === 'response.create') {
        emit({ type: 'input_audio_buffer.committed', item_id: 'user-item' });
        emit({ type: 'conversation.item.input_audio_transcription.completed', item_id: 'user-item', transcript: 'Synthetic speech.' });
        emit({ type: 'response.created', response: { id: 'first-response' } });
        emit(openaiAudio);
      } else if (data.type === 'conversation.item.truncate') {
        emit(openaiAudio);
        emit({ type: 'response.done', response: { id: 'first-response', status: 'cancelled' } });
        server.close(1011, 'Synthetic failure');
      }
    });
    server.addEventListener('close', () => events.push({ provider, data: { type: 'closed' } }));
    return new Response(null, { status: 101, webSocket: client });
  },
};
`;

test('Live Talk runs through the Worker WebSocket with synthetic Gemini and OpenAI', { timeout: 45_000 }, async t => {
  const bundled = await build({
    entryPoints: ['src/index.ts'], write: false, bundle: true, format: 'esm',
    platform: 'neutral', conditions: ['worker'], mainFields: ['module', 'main'],
    external: ['node:*'], loader: { '.txt': 'text' },
  });
  const mf = new Miniflare(convertV4MiniflareOptions({
    host: '127.0.0.1', port: 0, cf: false, telemetry: { enabled: false },
    workers: [{
      name: 'relay', modules: true, script: bundled.outputFiles[0].text,
      compatibilityDate: '2026-11-01', compatibilityFlags: ['nodejs_compat', 'enable_request_signal'],
      bindings: {
        FIREBASE_PROJECT_ID: project, LIVE_CALL_TEST_UID: 'pilot', LIVE_CALL_MODEL: 'gemini-test-live',
        GEMINI_API_KEY: 'synthetic-gemini', OPENAI_API_KEY: 'synthetic-openai',
        LIVE_CALL_PILOT_UIDS: 'verification-pilot',
        AI_GATEWAY_BASE_URL: 'https://gateway.ai.cloudflare.com/v1/test/voice/google-ai-studio',
      },
      d1Databases: { DB: 'relay-runtime-test' }, outboundService: 'fixture',
    }, {
      name: 'fixture', modules: true, script: upstreamFixture,
      compatibilityDate: '2026-11-01',
    }],
  }));
  t.after(() => mf.dispose());
  const db = await mf.getD1Database('DB', 'relay');
  const fixture = await mf.getWorker('fixture');
  for (const migration of readdirSync('migrations').filter(name => name.endsWith('.sql')).sort()) {
    const sql = readFileSync('migrations/' + migration, 'utf8').replace(/^\s*--.*$/gm, '');
    await db.batch(sql.split(';').map(statement => statement.trim())
      .filter(statement => statement && statement !== 'PRAGMA foreign_keys = ON')
      .map(statement => db.prepare(statement)));
  }
  const route = 'https://synthetic.local/v1/live-call/relay';
  const auth = bearer('pilot');
  const upgrade = (authorization = auth) => mf.dispatchFetch(route, { headers: { Upgrade: 'websocket', authorization } });
  const state = async () => (await fixture.fetch('https://fixture.local/state')).json();
  async function until(check) {
    for (let attempt = 0; attempt < 250; attempt++) {
      const value = await check();
      if (value) return value;
      await new Promise(resolve => setTimeout(resolve, 10));
    }
    assert.fail('Expected WebSocket activity did not arrive');
  }
  function receive(response) {
    assert.equal(response.status, 101);
    const socket = response.webSocket;
    assert.ok(socket);
    const messages = [];
    socket.binaryType = 'arraybuffer';
    socket.addEventListener('message', event => messages.push(typeof event.data === 'string' ? JSON.parse(event.data) : Buffer.from(event.data)));
    const closed = new Promise(resolve => socket.addEventListener('close', resolve, { once: true }));
    socket.accept();
    return {
      socket, messages, closed,
      async next() { await until(() => messages.length); return messages.shift(); },
      send: data => socket.send(JSON.stringify(data)),
    };
  }
  const providerEvent = async (provider, type) => until(async () => (await state()).events
    .find(event => event.provider === provider && event.data.type === type)?.data);
  const setOrder = targets => db.prepare(`INSERT INTO live_routing_policy (id, targets_json) VALUES (1, ?)
    ON CONFLICT(id) DO UPDATE SET targets_json=excluded.targets_json`).bind(JSON.stringify(targets)).run();

  assert.equal((await upgrade('')).status, 401);
  assert.equal((await upgrade(bearer('another-user'))).status, 404);
  assert.equal((await mf.dispatchFetch(route, { headers: { authorization: auth } })).status, 426);
  assert.equal((await state()).connections.length, 0);

  const gemini = receive(await upgrade());
  assert.deepEqual(await gemini.next(), { type: 'ready', protocol: 1, activityDetection: 'manual' });
  gemini.send({ type: 'activity.start' });
  const first = (await gemini.next()).turnId;
  gemini.socket.send(Uint8Array.of(1, 0, 2, 0));
  gemini.send({ type: 'activity.end' });
  const pcm = await until(async () => (await state()).events.find(event => event.data.realtimeInput?.audio)?.data.realtimeInput.audio);
  assert.deepEqual(pcm, { mimeType: 'audio/pcm;rate=16000', data: 'AQACAA==' });
  for (const final of [false, true]) {
    assert.deepEqual(await gemini.next(), {
      type: 'transcript', turnId: first, role: 'user', text: 'A synthetic question.', final,
    });
  }
  gemini.send({ type: 'interrupt', turnId: first, playedMs: 0 });
  assert.deepEqual(await gemini.next(), { type: 'turn.interrupted', turnId: first });
  gemini.send({ type: 'activity.start' });
  const second = (await gemini.next()).turnId;
  gemini.socket.send(Uint8Array.of(3, 0, 4, 0));
  gemini.send({ type: 'activity.end' });
  for (const final of [false, true]) {
    assert.deepEqual(await gemini.next(), {
      type: 'transcript', turnId: second, role: 'user', text: 'Next question.', final,
    });
  }
  assert.deepEqual(await gemini.next(), { type: 'transcript', turnId: second, role: 'assistant', text: 'New turn.', final: true });
  assert.deepEqual(await gemini.next(), Buffer.from([1, 0, 2, 0]));
  assert.deepEqual(await gemini.next(), { type: 'turn.completed', turnId: second });

  await setOrder([{ provider: 'gemini', model: 'gemini-unavailable' }, { provider: 'openai' }]);
  const openai = receive(await upgrade());
  assert.deepEqual(await openai.next(), { type: 'ready', protocol: 1, activityDetection: 'manual' });
  assert.deepEqual((await state()).connections.map(entry => entry.provider), ['gemini', 'gemini', 'openai']);
  assert.equal((await state()).connections.at(-1).model, 'gpt-realtime-2.1-mini');
  assert.equal((await providerEvent('openai', 'session.update')).session.audio.input.format.rate, 24000);
  openai.send({ type: 'activity.start' });
  const turnId = (await openai.next()).turnId;
  openai.socket.send(new Uint8Array(6400));
  openai.send({ type: 'activity.end' });
  assert.equal(Buffer.from((await providerEvent('openai', 'input_audio_buffer.append')).audio, 'base64').length, 9598);
  await providerEvent('openai', 'response.create');
  assert.deepEqual(await openai.next(), { type: 'transcript', turnId, role: 'user', text: 'Synthetic speech.', final: true });
  openai.send({ type: 'interrupt', turnId, playedMs: 100 });
  assert.deepEqual(await openai.next(), { type: 'turn.interrupted', turnId });
  assert.equal((await providerEvent('openai', 'response.cancel')).response_id, 'first-response');
  assert.deepEqual(await providerEvent('openai', 'conversation.item.truncate'),
    { type: 'conversation.item.truncate', item_id: 'assistant-item', content_index: 0, audio_end_ms: 0 });
  assert.equal((await openai.next()).code, 'provider_unavailable');
  assert.equal((await openai.closed).code, 1011);

  gemini.socket.send(Uint8Array.of(1));
  assert.equal((await gemini.next()).code, 'invalid_audio');
  assert.equal((await gemini.closed).code, 1008);
  await providerEvent('gemini', 'closed');
  assert.equal((await state()).events.filter(event => event.provider === 'gemini' && event.data.type === 'closed').length, 2);
  await setOrder([{ provider: 'openai', model: 'gpt-realtime-test' }]);
  const returned = receive(await upgrade());
  assert.equal((await returned.next()).type, 'ready');
  assert.equal((await state()).connections.at(-1).model, 'gpt-realtime-test');
  returned.socket.close(1000);
  assert.equal((await returned.closed).code, 1000);

  await setOrder([{ provider: 'gemini', model: 'gemini-late-transcript' }]);
  const delayed = receive(await upgrade());
  assert.equal((await delayed.next()).type, 'ready');
  delayed.send({ type: 'activity.start' });
  const delayedTurn = (await delayed.next()).turnId;
  delayed.socket.send(Uint8Array.of(1, 0, 2, 0));
  delayed.send({ type: 'activity.end' });
  for (const final of [false, true]) {
    assert.deepEqual(await delayed.next(), {
      type: 'transcript', turnId: delayedTurn, role: 'user', text: 'A synthetic question.', final,
    });
  }
  assert.deepEqual(await delayed.next(), {
    type: 'transcript', turnId: delayedTurn, role: 'assistant', text: 'A synthetic answer.', final: true,
  });
  assert.deepEqual(await delayed.next(), Buffer.from([1, 0, 2, 0]));
  assert.deepEqual(await delayed.next(), { type: 'turn.completed', turnId: delayedTurn });
  delayed.socket.close(1000);
  assert.equal((await delayed.closed).code, 1000);

  for (const model of [
    'gemini-unsafe', 'gemini-crisis', 'gemini-late-crisis', 'gemini-no-transcript', 'gemini-no-output-transcript',
  ]) {
    await setOrder([{ provider: 'gemini', model }]);
    const call = receive(await upgrade());
    assert.equal((await call.next()).type, 'ready');
    call.send({ type: 'activity.start' });
    assert.equal((await call.next()).type, 'turn.started');
    call.socket.send(Uint8Array.of(1, 0, 2, 0));
    call.send({ type: 'activity.end' });
    if (model === 'gemini-unsafe' || model === 'gemini-no-output-transcript') {
      assert.equal((await call.next()).role, 'user');
      assert.equal((await call.next()).role, 'user');
    }
    const stopped = await call.next();
    if (model === 'gemini-no-transcript') {
      assert.equal(stopped.code, 'provider_unavailable');
      assert.equal((await call.closed).code, 1011);
      assert.deepEqual(call.messages, []);
      continue;
    }
    assert.equal(stopped.type, 'safety.stop');
    if (['gemini-crisis', 'gemini-late-crisis'].includes(model)) assert.match(stopped.guidance, /emergency/i);
    else assert.equal(stopped.guidance, undefined);
    assert.equal((await call.closed).code, 1000);
    assert.deepEqual(call.messages, []);
  }
  await setOrder([{ provider: 'gemini', model: 'gemini-unmarked-transcript' }]);
  for (const marker of [5, 7, 9]) {
    const call = receive(await upgrade(bearer('verification-pilot')));
    assert.equal((await call.next()).type, 'ready');
    call.send({ type: 'activity.start' });
    const turnId = (await call.next()).turnId;
    const frame = new Uint8Array(6400);
    frame[0] = marker;
    call.socket.send(frame);
    call.send({ type: 'activity.end' });
    assert.equal((await call.next()).final, false);
    assert.equal((await call.next()).final, false);
    const verified = await call.next();
    if (marker === 7) {
      assert.equal(verified.code, 'provider_unavailable');
      assert.equal((await call.closed).code, 1011);
      assert.deepEqual(call.messages, []);
    } else if (marker === 9) {
      assert.equal(verified.type, 'safety.stop');
      assert.match(verified.guidance, /emergency/i);
      assert.equal((await call.closed).code, 1000);
      assert.deepEqual(call.messages, []);
    } else {
      assert.deepEqual(verified, {
        type: 'transcript', turnId, role: 'user', text: 'A complete synthetic question.', final: true,
      });
      assert.equal((await call.next()).role, 'assistant');
      assert.deepEqual(await call.next(), Buffer.from([1, 0, 2, 0]));
      assert.deepEqual(await call.next(), { type: 'turn.completed', turnId });
      call.socket.close(1000);
      assert.equal((await call.closed).code, 1000);
    }
  }
  assert.equal((await state()).events.filter(event => event.data.type === 'verify_input' &&
    event.data.pcmBytes === 6400).length, 3);
  await setOrder([{ provider: 'gemini', model: 'gemini-early-generation' }]);
  const early = receive(await upgrade(bearer('verification-pilot')));
  assert.equal((await early.next()).type, 'ready');
  early.send({ type: 'activity.start' });
  const earlyTurn = (await early.next()).turnId;
  early.socket.send(new Uint8Array(6400));
  early.send({ type: 'activity.end' });
  assert.equal((await early.next()).role, 'user');
  assert.equal((await early.next()).role, 'user');
  assert.equal((await early.next()).role, 'assistant');
  assert.deepEqual(await early.next(), Buffer.from([1, 0, 2, 0]));
  assert.deepEqual(await early.next(), { type: 'turn.completed', turnId: earlyTurn });
  early.socket.close(1000);
  assert.equal((await early.closed).code, 1000);

  for (const [model, interrupt] of [
    ['gemini-long-reply', false], ['gemini-over-audio-limit', false], ['gemini-long-reply', true],
  ]) {
    await setOrder([{ provider: 'gemini', model }]);
    const call = receive(await upgrade(bearer('verification-pilot')));
    assert.equal((await call.next()).type, 'ready');
    call.send({ type: 'activity.start' });
    const turnId = (await call.next()).turnId;
    call.socket.send(new Uint8Array(6400));
    call.send({ type: 'activity.end' });
    for (const final of [false, true]) {
      assert.deepEqual(await call.next(), {
        type: 'transcript', turnId, role: 'user', text: 'A synthetic question.', final,
      });
    }
    if (model === 'gemini-over-audio-limit') {
      assert.equal((await call.next()).type, 'safety.stop');
      assert.equal((await call.closed).code, 1000);
      assert.deepEqual(call.messages, []);
    } else {
      assert.equal((await call.next()).role, 'assistant');
      const playbackStart = Date.now();
      let received = 0;
      while (received < (interrupt ? 48_000 : 21 * 48_000)) {
        const audio = await call.next();
        assert.ok(Buffer.isBuffer(audio));
        assert.ok(audio.length <= 48_000);
        received += audio.length;
      }
      assert.equal(received, (interrupt ? 1 : 21) * 48_000);
      if (interrupt) {
        call.send({ type: 'interrupt', turnId, playedMs: 0 });
        assert.deepEqual(await call.next(), { type: 'turn.interrupted', turnId });
        await new Promise(resolve => setTimeout(resolve, 1100));
        assert.deepEqual(call.messages, []);
      } else {
        assert.ok(Date.now() - playbackStart >= 19000, 'Long audio must not burst into the native queue');
        assert.deepEqual(await call.next(), { type: 'turn.completed', turnId });
      }
      call.socket.close(1000);
      assert.equal((await call.closed).code, 1000);
    }
  }
  assert.equal(await db.prepare("SELECT count(*) AS n FROM voice_continuity").first('n'), 0);
  assert.equal(await db.prepare("SELECT count(*) AS n FROM messages").first('n'), 0);
  assert.equal(await db.prepare("SELECT starts FROM live_call_usage WHERE user_id='pilot'").first('starts'), 9);
});
