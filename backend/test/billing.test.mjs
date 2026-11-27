import assert from 'node:assert/strict';
import { generateKeyPairSync, sign } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import app from '../src/index.ts';
import { localMidnightUtc, nextDailyResetIso, monthBoundsUtc } from '../src/services/quota.ts';

function migrateRange(sqlite, minPrefix = '0000', maxPrefix = '9999') {
  const dir = new URL('../migrations/', import.meta.url);
  for (const file of readdirSync(dir)
    .filter(name => name.endsWith('.sql') && name.slice(0, 4) >= minPrefix && name.slice(0, 4) <= maxPrefix)
    .sort()) {
    sqlite.exec(readFileSync(new URL(file, dir), 'utf8'));
  }
}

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

const localKeys = generateKeyPairSync('rsa', { modulusLength: 2048 });
const localJwk = { ...localKeys.publicKey.export({ format: 'jwk' }), kid: 'local', use: 'sig', alg: 'RS256' };
function tokenFor(uid, project = 'sample-project') {
  const b64 = value => Buffer.from(JSON.stringify(value)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  const data = b64({ alg: 'RS256', kid: 'local' }) + '.' + b64({
    sub: uid, iss: 'https://securetoken.google.com/' + project, aud: project, auth_time: now, iat: now, exp: now + 3600,
  });
  return 'Bearer ' + data + '.' + sign('RSA-SHA256', Buffer.from(data), localKeys.privateKey).toString('base64url');
}

function makeEnv(sqlite, overrides = {}) {
  return {
    DB: localD1(sqlite),
    FIREBASE_PROJECT_ID: 'sample-project',
    USE_RAG: 'false',
    GEMINI_API_KEY: 'test-key',
    CF_AIG_TOKEN: 'test-token',
    AI_GATEWAY_BASE_URL: 'https://gateway.ai.cloudflare.com/v1/0123456789abcdef0123456789abcdef/test/google-ai-studio',
    MODEL_FAST: 'gemini-4-hydrogen',
    MODEL_DEEP: 'gemini-3.8-flash',
    FREE_DAILY_TEXT_LIMIT: '5',
    FREE_MONTHLY_TEXT_LIMIT: '100',
    FREE_DAILY_MEDIA_LIMIT: '1',
    FREE_MONTHLY_MEDIA_LIMIT: '20',
    FREE_ACTIVE_PRAYER_LIMIT: '10',
    PLUS_DAILY_TEXT_LIMIT: '25',
    PLUS_MONTHLY_TEXT_LIMIT: '500',
    PLUS_DAILY_MEDIA_LIMIT: '5',
    PLUS_MONTHLY_MEDIA_LIMIT: '100',
    PLUS_ACTIVE_PRAYER_LIMIT: '100',
    SAFETY_SCREEN_DAILY_LIMIT: '10',
    PAYWALL_SELLING_ENABLED: 'true',
    PRICE_PHASE: 'launch',
    LAUNCH_PRICE_INR: '499',
    LAUNCH_PRICE_USD: '15.00',
    ALLOW_SANDBOX_PURCHASES: 'false',
    REVENUECAT_SECRET_API_KEY: 'rc_secret_test',
    REVENUECAT_WEBHOOK_SECRET: 'rc_webhook_secret_test',
    ...overrides,
  };
}

async function req(env, method, path, { token, body, headers = {} } = {}) {
  const work = [];
  const reqHeaders = new Headers(headers);
  if (token) reqHeaders.set('Authorization', token);
  if (body !== undefined && !(body instanceof FormData) && !reqHeaders.has('Content-Type')) {
    reqHeaders.set('Content-Type', 'application/json');
  }
  const res = await app.fetch(new Request('https://api.test' + path, {
    method,
    headers: reqHeaders,
    body: body === undefined || body instanceof FormData ? body : JSON.stringify(body),
  }), env, { waitUntil: p => work.push(p) });
  await Promise.all(work);
  return res;
}

test('migration 0007 backfills existing users and respects rollout & pricePhase flags', async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrateRange(sqlite, '0001', '0006');
  sqlite.prepare("INSERT INTO users(id, is_pro) VALUES ('legacy-user', 0)").run();
  migrateRange(sqlite, '0007', '0007');

  const env = makeEnv(sqlite, { PAYWALL_SELLING_ENABLED: 'false', PRICE_PHASE: 'launch' });
  t.mock.method(globalThis, 'fetch', async input => {
    if (new URL(input).hostname === 'www.googleapis.com') {
      return Response.json({ keys: [localJwk] }, { headers: { 'cache-control': 'public, max-age=3600' } });
    }
    throw new Error('Unexpected fetch: ' + input);
  });

  // Rollout flag off: even a brand-new user is ineligible.
  let statusNew = await (await req(env, 'GET', '/v1/billing/status', { token: tokenFor('new-user') })).json();
  assert.equal(statusNew.sellingEnabled, false);
  assert.equal(statusNew.firstChatOfferEligible, false);
  assert.equal(statusNew.offerEligible, false);
  assert.equal(statusNew.pricePhase, 'launch');
  assert.deepEqual(statusNew.launchPrices, { INR: 499, USD: 15 });

  // Rollout flag on + reduced phase: legacy user stays ineligible; new user is eligible until impression recorded.
  env.PAYWALL_SELLING_ENABLED = 'true';
  env.PRICE_PHASE = 'reduced';
  const statusLegacy = await (await req(env, 'GET', '/v1/billing/status', { token: tokenFor('legacy-user') })).json();
  assert.equal(statusLegacy.paywallSeen, true);
  assert.equal(statusLegacy.firstChatOfferEligible, false);
  assert.equal(statusLegacy.pricePhase, 'reduced');

  statusNew = await (await req(env, 'GET', '/v1/billing/status', { token: tokenFor('new-user') })).json();
  assert.equal(statusNew.paywallSeen, false);
  assert.equal(statusNew.firstChatOfferEligible, true);

  const imp = await req(env, 'POST', '/v1/billing/paywall-impression', {
    token: tokenFor('new-user'),
    body: { source: 'home_first_chat', storefront: 'IN', platform: 'android' },
  });
  assert.equal(imp.status, 204);
  statusNew = await (await req(env, 'GET', '/v1/billing/status', { token: tokenFor('new-user') })).json();
  assert.equal(statusNew.paywallSeen, true);
  assert.equal(statusNew.firstChatOfferEligible, false);
  assert.equal(statusNew.offerEligible, true);
});

test('reviewed starters consume zero quota; crisis & inconclusive safety suppress offers', async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrateRange(sqlite);
  const env = makeEnv(sqlite, {
    FREE_DAILY_TEXT_LIMIT: '1',
    FREE_DAILY_MEDIA_LIMIT: '1',
    SAFETY_SCREEN_DAILY_LIMIT: '2',
  });

  let mode = 'normal';
  let geminiCalls = 0;
  t.mock.method(globalThis, 'fetch', async (input, init) => {
    const url = new URL(input);
    if (url.hostname === 'www.googleapis.com') {
      return Response.json({ keys: [localJwk] }, { headers: { 'cache-control': 'public, max-age=3600' } });
    }
    geminiCalls++;
    const body = JSON.parse(init.body);
    const isScreen = body.systemInstruction.parts[0].text.includes('Classify ONLY whether');
    const hasAudio = body.contents[0].parts.some(p => p.inlineData?.mimeType?.startsWith('audio/'));
    if (mode === 'screen_timeout') {
      throw Object.assign(new Error('timeout'), { name: 'TimeoutError' });
    }
    if (mode === 'screen_crisis' && isScreen) {
      return Response.json({
        candidates: [{ finishReason: 'STOP', content: { parts: [{ text: JSON.stringify({ crisis: true }) }] } }],
        usageMetadata: { promptTokenCount: 50, candidatesTokenCount: 5 },
      });
    }
    if (isScreen) {
      return Response.json({
        candidates: [{ finishReason: 'STOP', content: { parts: [{ text: JSON.stringify({ crisis: false }) }] } }],
        usageMetadata: { promptTokenCount: 50, candidatesTokenCount: 5 },
      });
    }
    if (hasAudio) {
      return Response.json({
        candidates: [{ finishReason: 'STOP', content: { parts: [{ text: JSON.stringify({ transcript: 'Hello there.', mood: 'calm' }) }] } }],
        usageMetadata: { promptTokenCount: 120, candidatesTokenCount: 20 },
      });
    }
    return Response.json({
      candidates: [{
        finishReason: 'STOP',
        content: {
          parts: [{
            text: JSON.stringify({
              reply: 'Normal reply.',
              suggestedPrayer: null,
              avatarExpression: 'calm',
              detectedEmotion: 'calm',
              usedCitationIds: [],
              needsPastoralCare: false,
              crisis: mode === 'model_crisis',
            }),
          }],
        },
      }],
      usageMetadata: { promptTokenCount: 1000, candidatesTokenCount: 150, cachedContentTokenCount: 200, thoughtsTokenCount: 50 },
    });
  });

  const u1 = tokenFor('user-1');
  // Reviewed starter succeeds with 0 Gemini calls and 0 quota used.
  const starterRes = await req(env, 'POST', '/v1/chat', {
    token: u1,
    body: {
      message: 'How do I start praying when I don’t know what to say?',
      suggestion: { id: 's.prayer.how-to-start.v1', catalogVersion: '2026-11-24.1' },
    },
  });
  assert.equal(starterRes.status, 200);
  const starterJson = await starterRes.json();
  assert.equal(starterJson.usage.dailyTextRemaining, 1);
  assert.equal(starterJson.usage.monthlyTextRemaining, 100);
  assert.equal(geminiCalls, 0);

  // Use the 1 daily text turn.
  const turn1 = await req(env, 'POST', '/v1/chat', { token: u1, body: { message: 'Hello Noah' } });
  assert.equal(turn1.status, 200);
  assert.equal((await turn1.json()).usage.dailyTextRemaining, 0);

  // Reviewed starter STILL works even when daily text limit is 0!
  const starterAtZero = await req(env, 'POST', '/v1/chat', {
    token: u1,
    body: {
      message: 'Where should I begin reading the Bible?',
      suggestion: { id: 's.bible.where-to-begin.v1', catalogVersion: '2026-11-24.1' },
    },
  });
  assert.equal(starterAtZero.status, 200);

  // Over-quota text with inconclusive timeout -> 429 with offerEligible=false.
  mode = 'screen_timeout';
  const inconclusive = await req(env, 'POST', '/v1/chat', { token: u1, body: { message: 'Second question' } });
  assert.equal(inconclusive.status, 429);
  const incJson = await inconclusive.json();
  assert.equal(incJson.limitKind, 'daily');
  assert.equal(incJson.offerEligible, false);

  // Over-quota voice with safety screen detecting crisis -> returns 200 safety reply & sets 24h suppression!
  const voiceForm = () => {
    const f = new FormData();
    f.append('audio', new File(['OggSsynthetic'], 'note.ogg', { type: 'audio/ogg' }));
    return f;
  };
  await req(env, 'POST', '/v1/voice', { token: u1, body: voiceForm() }); // consume 1/1 daily media first (mode still screen_timeout? switch to normal)
  // Actually mode was screen_timeout, so the voice attempt refunded! Let's run normal voice first:
  mode = 'normal';
  assert.equal((await req(env, 'POST', '/v1/voice', { token: u1, body: voiceForm() })).status, 200);

  mode = 'screen_crisis';
  const overQuotaVoiceCrisis = await req(env, 'POST', '/v1/voice', { token: u1, body: voiceForm() });
  assert.equal(overQuotaVoiceCrisis.status, 200);
  const oqCrisisJson = await overQuotaVoiceCrisis.json();
  assert.equal(oqCrisisJson.crisis, true);
  assert.equal(oqCrisisJson.offerEligible, false);

  // Suppression persists server-side for 24h even on ordinary status reads.
  const statusAfterCrisis = await (await req(env, 'GET', '/v1/billing/status', { token: u1 })).json();
  assert.equal(statusAfterCrisis.safetySuppressed, true);
  assert.equal(statusAfterCrisis.offerEligible, false);
  assert.equal(statusAfterCrisis.firstChatOfferEligible, false);

  // Per-UID over-quota safety-screen daily cap (2/day): 3rd screen skips Gemini and returns inconclusive 429.
  const u2 = tokenFor('user-2');
  mode = 'normal';
  assert.equal((await req(env, 'POST', '/v1/chat', { token: u2, body: { message: 'One turn' } })).status, 200);
  const beforeCapCalls = geminiCalls;
  const ok429_1 = await req(env, 'POST', '/v1/chat', { token: u2, body: { message: 'Over 1' } });
  assert.equal(ok429_1.status, 429);
  assert.equal((await ok429_1.json()).offerEligible, true);
  const ok429_2 = await req(env, 'POST', '/v1/chat', { token: u2, body: { message: 'Over 2' } });
  assert.equal(ok429_2.status, 429);
  assert.equal((await ok429_2.json()).offerEligible, true);
  assert.equal(geminiCalls, beforeCapCalls + 2);
  // 3rd over-quota hits per-UID screen rate limit -> 0 extra Gemini calls, inconclusive -> offerEligible=false.
  const rateLimitedScreen = await req(env, 'POST', '/v1/chat', { token: u2, body: { message: 'Over 3' } });
  assert.equal(rateLimitedScreen.status, 429);
  assert.equal((await rateLimitedScreen.json()).offerEligible, false);
  assert.equal(geminiCalls, beforeCapCalls + 2);

  // Model-flagged crisis during normal turn refunds quota and suppresses offers.
  const u3 = tokenFor('user-3');
  mode = 'model_crisis';
  const modelCrisisRes = await req(env, 'POST', '/v1/chat', { token: u3, body: { message: 'Everything feels dark' } });
  assert.equal(modelCrisisRes.status, 200);
  const modelCrisisJson = await modelCrisisRes.json();
  assert.equal(modelCrisisJson.crisis, true);
  assert.equal(modelCrisisJson.offerEligible, false);
  assert.equal(modelCrisisJson.usage.dailyTextRemaining, 1);
  assert.equal(modelCrisisJson.usage.monthlyTextRemaining, 100);
});

test('timezone daily/monthly resets, DST math, 24h change lock, and monthly-exhausted concurrency', async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrateRange(sqlite);
  const env = makeEnv(sqlite, {
    FREE_DAILY_TEXT_LIMIT: '5',
    FREE_MONTHLY_TEXT_LIMIT: '2',
  });
  t.mock.method(globalThis, 'fetch', async input => {
    if (new URL(input).hostname === 'www.googleapis.com') {
      return Response.json({ keys: [localJwk] }, { headers: { 'cache-control': 'public, max-age=3600' } });
    }
    return Response.json({
      candidates: [{
        finishReason: 'STOP',
        content: {
          parts: [{
            text: JSON.stringify({
              reply: 'Peace.', suggestedPrayer: null, avatarExpression: 'calm',
              detectedEmotion: 'calm', usedCitationIds: [], needsPastoralCare: false, crisis: false,
            }),
          }],
        },
      }],
    });
  });

  // Verify DST midnight computation across America/New_York spring-forward (2026-03-08) and Asia/Kolkata.
  const springDst = localMidnightUtc('2026-03-09', 'America/New_York');
  const prevDst = localMidnightUtc('2026-03-08', 'America/New_York');
  assert.equal((springDst.getTime() - prevDst.getTime()) / 3600000, 23);
  const istNext = nextDailyResetIso('2026-11-27', 'Asia/Kolkata');
  assert.equal(istNext, '2026-11-27T18:30:00.000Z');
  const nyMonth = monthBoundsUtc('2026-11', 'America/New_York');
  assert.equal(nyMonth.startIso, '2026-11-01T04:00:00.000Z'); // EDT (-4) -> EST (-5)
  assert.equal(nyMonth.resetIso, '2026-12-01T05:00:00.000Z');

  const tzUser = tokenFor('tz-user');
  const baseProfile = { displayName: null, preferredLanguage: 'en', denomination: 'general', preferredTranslation: 'BSB' };
  assert.equal((await req(env, 'PUT', '/v1/profile', { token: tzUser, body: { ...baseProfile, timezone: 'Invalid/Zone' } })).status, 400);
  assert.equal((await req(env, 'PUT', '/v1/profile', { token: tzUser, body: { ...baseProfile, timezone: 'Asia/Kolkata' } })).status, 200);

  // First turn opens the Asia/Kolkata window.
  assert.equal((await req(env, 'POST', '/v1/chat', { token: tzUser, body: { message: 'Turn 1' } })).status, 200);
  const statusBeforeChange = await (await req(env, 'GET', '/v1/billing/status', { token: tzUser })).json();
  assert.equal(statusBeforeChange.activeTimezone, 'Asia/Kolkata');

  // Changing timezone more than once within 24h returns 429.
  assert.equal((await req(env, 'PUT', '/v1/profile', { token: tzUser, body: { ...baseProfile, timezone: 'America/New_York' } })).status, 429);

  // Simulate 25h elapsed since last timezone change so timezone edit is accepted, yet active day hasn't reset yet.
  sqlite.prepare("UPDATE users SET timezone_changed_at=datetime('now','-25 hours'), active_day_reset_at=datetime('now','+2 hours') WHERE id='tz-user'").run();
  assert.equal((await req(env, 'PUT', '/v1/profile', { token: tzUser, body: { ...baseProfile, timezone: 'America/New_York' } })).status, 200);
  const midDayStatus = await (await req(env, 'GET', '/v1/billing/status', { token: tzUser })).json();
  // Active window stays on Asia/Kolkata until the next reset!
  assert.equal(midDayStatus.activeTimezone, 'Asia/Kolkata');

  // Once the reset boundary passes, the new timezone takes effect.
  sqlite.prepare("UPDATE users SET active_day_reset_at=datetime('now','-1 minute') WHERE id='tz-user'").run();
  const afterResetStatus = await (await req(env, 'GET', '/v1/billing/status', { token: tzUser })).json();
  assert.equal(afterResetStatus.activeTimezone, 'America/New_York');

  // Daily-OK (5/day) but monthly-exhausted (2/mo) under concurrent requests.
  const monthlyUser = tokenFor('monthly-user');
  assert.equal((await req(env, 'POST', '/v1/chat', { token: monthlyUser, body: { message: 'First' } })).status, 200);
  const race = await Promise.all([
    req(env, 'POST', '/v1/chat', { token: monthlyUser, body: { message: 'Second A' } }),
    req(env, 'POST', '/v1/chat', { token: monthlyUser, body: { message: 'Second B' } }),
  ]);
  assert.deepEqual(race.map(r => r.status).sort(), [200, 429]);
  const rejectedBody = await race.find(r => r.status === 429).json();
  assert.equal(rejectedBody.limitKind, 'monthly');
  assert.equal(rejectedBody.usage.dailyTextRemaining, 3);
  assert.equal(rejectedBody.usage.monthlyTextRemaining, 0);
});

test('upgrade/downgrade mid-month, Plus limit enforcement, prayers cap on reopen, webhooks, transfer, sandbox, and deletion', async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrateRange(sqlite);
  const env = makeEnv(sqlite, {
    FREE_DAILY_TEXT_LIMIT: '5',
    FREE_MONTHLY_TEXT_LIMIT: '10',
    PLUS_DAILY_TEXT_LIMIT: '2',
    PLUS_MONTHLY_TEXT_LIMIT: '3',
    FREE_ACTIVE_PRAYER_LIMIT: '2',
    PLUS_ACTIVE_PRAYER_LIMIT: '4',
  });

  const rcSubscribers = new Map();
  let rcOutage = false;

  t.mock.method(globalThis, 'fetch', async input => {
    const url = new URL(input);
    if (url.hostname === 'www.googleapis.com') {
      return Response.json({ keys: [localJwk] }, { headers: { 'cache-control': 'public, max-age=3600' } });
    }
    if (url.hostname === 'api.revenuecat.com') {
      if (rcOutage) return new Response(null, { status: 503 });
      const uid = decodeURIComponent(url.pathname.split('/').at(-1));
      const sub = rcSubscribers.get(uid);
      if (!sub) return new Response(null, { status: 404 });
      return Response.json({ subscriber: sub });
    }
    return Response.json({
      candidates: [{
        finishReason: 'STOP',
        content: {
          parts: [{
            text: JSON.stringify({
              reply: 'Answer.', suggestedPrayer: null, avatarExpression: 'calm',
              detectedEmotion: 'calm', usedCitationIds: [], needsPastoralCare: false, crisis: false,
            }),
          }],
        },
      }],
      usageMetadata: { promptTokenCount: 400, candidatesTokenCount: 100 },
    });
  });

  const future = days => new Date(Date.now() + days * 86_400_000).toISOString();
  const past = days => new Date(Date.now() - days * 86_400_000).toISOString();
  const makeSub = (opts = {}) => ({
    entitlements: {
      companion_plus: {
        product_identifier: 'companion_plus_monthly',
        purchase_date: opts.purchaseDate ?? past(1),
        expires_date: opts.expiresDate ?? future(29),
        is_sandbox: opts.sandbox ?? false,
        store: opts.store ?? 'play_store',
      },
    },
    subscriptions: {
      companion_plus_monthly: {
        purchase_date: opts.purchaseDate ?? past(1),
        expires_date: opts.expiresDate ?? future(29),
        is_sandbox: opts.sandbox ?? false,
        store: opts.store ?? 'play_store',
        unsubscribe_detected_at: opts.unsubscribedAt ?? null,
        grace_period_expires_date: opts.graceExpires ?? null,
        billing_issues_detected_at: opts.billingIssueAt ?? null,
        refunded_at: opts.refundedAt ?? null,
      },
    },
  });

  const alice = tokenFor('alice');
  // 1. Free user uses 2 text turns and saves 2 active prayers.
  assert.equal((await req(env, 'POST', '/v1/chat', { token: alice, body: { message: 'Free 1' } })).status, 200);
  assert.equal((await req(env, 'POST', '/v1/chat', { token: alice, body: { message: 'Free 2' } })).status, 200);
  const p1 = await (await req(env, 'POST', '/v1/prayers', { token: alice, body: { title: 'P1', body: 'B1' } })).json();
  const p2 = await (await req(env, 'POST', '/v1/prayers', { token: alice, body: { title: 'P2', body: 'B2' } })).json();
  assert.equal((await req(env, 'POST', '/v1/prayers', { token: alice, body: { title: 'P3', body: 'B3' } })).status, 403);

  // 2. Sandbox purchase is ignored in production.
  rcSubscribers.set('alice', makeSub({ sandbox: true }));
  let st = await (await req(env, 'POST', '/v1/billing/refresh', { token: alice })).json();
  assert.equal(st.plan, 'free');
  assert.equal(st.isPro, false);

  // 3. Real Plus upgrade starts fresh Plus counters and enforces Plus limits (no unlimited bypass!).
  const pStart1 = past(1);
  rcSubscribers.set('alice', makeSub({ purchaseDate: pStart1, expiresDate: future(29) }));
  st = await (await req(env, 'POST', '/v1/billing/refresh', { token: alice })).json();
  assert.equal(st.plan, 'plus');
  assert.equal(st.isPro, true);
  assert.equal(st.usage.dailyTextRemaining, 2);
  assert.equal(st.usage.monthlyTextRemaining, 3);
  assert.equal(st.usage.activePrayersLimit, 4);

  // Save 1 more active prayer (now 3 active while Plus).
  const p3 = await (await req(env, 'POST', '/v1/prayers', { token: alice, body: { title: 'P3', body: 'B3' } })).json();
  assert.ok(p3.id);

  // Plus hits its daily limit (2/day) and NEVER gets a paywall offer!
  assert.equal((await req(env, 'POST', '/v1/chat', { token: alice, body: { message: 'Plus 1' } })).status, 200);
  assert.equal((await req(env, 'POST', '/v1/chat', { token: alice, body: { message: 'Plus 2' } })).status, 200);
  const plusLimit = await req(env, 'POST', '/v1/chat', { token: alice, body: { message: 'Plus 3' } });
  assert.equal(plusLimit.status, 429);
  const plusLimitJson = await plusLimit.json();
  assert.equal(plusLimitJson.plan, 'plus');
  assert.equal(plusLimitJson.offerEligible, false);

  // 4. Outage resilience: RC 503 preserves verified Plus access!
  rcOutage = true;
  st = await (await req(env, 'POST', '/v1/billing/refresh', { token: alice })).json();
  assert.equal(st.plan, 'plus');
  assert.equal(st.isPro, true);
  assert.equal(st.verificationDegraded, true);
  rcOutage = false;

  // 5. Renewal starts a new billing period and resets Plus monthly counter!
  const pStart2 = new Date(Date.now() - 1000).toISOString();
  rcSubscribers.set('alice', makeSub({ purchaseDate: pStart2, expiresDate: future(30) }));
  const webhook = (body, secret = env.REVENUECAT_WEBHOOK_SECRET) =>
    req(env, 'POST', '/webhooks/revenuecat', { headers: secret ? { Authorization: secret } : {}, body });

  assert.equal((await webhook({ event: { id: 'ev1', type: 'RENEWAL', event_timestamp_ms: 1000, app_user_id: 'alice', environment: 'PRODUCTION', store: 'PLAY_STORE', country_code: 'IN', currency: 'INR', price: 3.19, price_in_purchased_currency: 299 } }, 'wrong')).status, 401);
  const renewRes = await webhook({
    event: {
      id: 'ev-renew-1', type: 'RENEWAL', event_timestamp_ms: 2000, app_user_id: 'alice',
      environment: 'PRODUCTION', store: 'PLAY_STORE', country_code: 'IN', currency: 'INR',
      price: 3.19, price_in_purchased_currency: 299, takehome_percentage: 0.85,
    },
  });
  assert.equal(renewRes.status, 200);
  st = await (await req(env, 'GET', '/v1/billing/status', { token: alice })).json();
  assert.equal(st.usage.monthlyTextRemaining, 3); // Fresh billing period!

  // Duplicate webhook id is deduplicated cleanly.
  const dup = await (await webhook({
    event: { id: 'ev-renew-1', type: 'RENEWAL', event_timestamp_ms: 2000, app_user_id: 'alice', environment: 'PRODUCTION' },
  })).json();
  assert.equal(dup.deduplicated, true);

  // Stale out-of-order webhook (timestamp 1500 < 2000) is ignored.
  const stale = await (await webhook({
    event: { id: 'ev-stale', type: 'EXPIRATION', event_timestamp_ms: 1500, app_user_id: 'alice', environment: 'PRODUCTION' },
  })).json();
  assert.equal(stale.ignoredStale, 1);

  // Grace period stays active; canceled stays active until expiry; billing hold & refund revoke!
  rcSubscribers.set('alice', makeSub({ purchaseDate: pStart2, expiresDate: past(1), graceExpires: future(2), billingIssueAt: past(1) }));
  await webhook({ event: { id: 'ev-grace', type: 'BILLING_ISSUE', event_timestamp_ms: 2500, app_user_id: 'alice', environment: 'PRODUCTION' } });
  assert.equal((await (await req(env, 'GET', '/v1/billing/status', { token: alice })).json()).status, 'grace');
  assert.equal((await (await req(env, 'GET', '/v1/billing/status', { token: alice })).json()).isPro, true);

  rcSubscribers.set('alice', makeSub({ purchaseDate: pStart2, expiresDate: future(10), unsubscribedAt: new Date().toISOString() }));
  await webhook({ event: { id: 'ev-cancel', type: 'CANCELLATION', event_timestamp_ms: 3000, app_user_id: 'alice', environment: 'PRODUCTION' } });
  st = await (await req(env, 'GET', '/v1/billing/status', { token: alice })).json();
  assert.equal(st.status, 'canceled');
  assert.equal(st.willRenew, false);
  assert.equal(st.isPro, true);

  // 6. Downgrade via refund: resumes Free monthly usage (2/10 used earlier -> 8 remaining), keeps 3 active prayers readable,
  // allows marking answered, and enforces Free cap (2) on reopening answered prayers!
  rcSubscribers.set('alice', makeSub({ purchaseDate: pStart2, expiresDate: future(10), refundedAt: new Date().toISOString() }));
  await webhook({
    event: {
      id: 'ev-refund', type: 'CANCELLATION', cancel_reason: 'CUSTOMER_SUPPORT', event_timestamp_ms: 4000,
      app_user_id: 'alice', environment: 'PRODUCTION', store: 'PLAY_STORE', country_code: 'IN',
      currency: 'INR', price: -3.19, price_in_purchased_currency: -299,
    },
  });
  st = await (await req(env, 'GET', '/v1/billing/status', { token: alice })).json();
  assert.equal(st.plan, 'free');
  assert.equal(st.status, 'refunded');
  assert.equal(st.isPro, false);
  assert.equal(st.usage.monthlyTextRemaining, 8); // Resumed from the 2 Free turns earlier this calendar month!

  assert.equal((await (await req(env, 'GET', '/v1/prayers', { token: alice })).json()).prayers.length, 3);
  assert.equal((await req(env, 'PATCH', '/v1/prayers/' + p1.id, { token: alice, body: { status: 'answered' } })).status, 200);
  // Still 2 active (p2, p3) == Free cap 2 -> cannot reopen p1!
  assert.equal((await req(env, 'PATCH', '/v1/prayers/' + p1.id, { token: alice, body: { status: 'active' } })).status, 403);
  // Deleting p2 drops active to 1 -> reopening p1 succeeds!
  assert.equal((await req(env, 'DELETE', '/v1/prayers/' + p2.id, { token: alice })).status, 204);
  assert.equal((await req(env, 'PATCH', '/v1/prayers/' + p1.id, { token: alice, body: { status: 'active' } })).status, 200);

  // 7. Transfer reconciles BOTH sides (revokes old UID, grants new UID).
  rcSubscribers.set('bob', makeSub({ purchaseDate: past(1), expiresDate: future(20), store: 'app_store' }));
  await req(env, 'POST', '/v1/billing/refresh', { token: tokenFor('bob') });
  assert.equal((await (await req(env, 'GET', '/v1/billing/status', { token: tokenFor('bob') })).json()).isPro, true);

  rcSubscribers.delete('bob');
  rcSubscribers.set('carol', makeSub({ purchaseDate: past(1), expiresDate: future(20), store: 'app_store' }));
  await webhook({
    event: {
      id: 'ev-transfer', type: 'TRANSFER', event_timestamp_ms: 5000,
      transferred_from: ['bob'], transferred_to: ['carol'], environment: 'PRODUCTION',
    },
  });
  assert.equal((await (await req(env, 'GET', '/v1/billing/status', { token: tokenFor('bob') })).json()).isPro, false);
  assert.equal((await (await req(env, 'GET', '/v1/billing/status', { token: tokenFor('carol') })).json()).isPro, true);

  // 8. Missed-webhook scheduled reconcile catches expired subscription.
  rcSubscribers.set('carol', makeSub({ purchaseDate: past(31), expiresDate: past(1), store: 'app_store' }));
  sqlite.prepare("UPDATE users SET pro_expires_at = datetime('now', '+1 hour') WHERE id='carol'").run();
  await app.scheduled({}, env);
  const carolRow = sqlite.prepare('SELECT is_pro, billing_plan, billing_status FROM users WHERE id=?').get('carol');
  assert.equal(carolRow.is_pro, 0);
  assert.equal(carolRow.billing_plan, 'free');
  assert.equal(carolRow.billing_status, 'expired');

  // 9. Public account-deletion page + in-app deletion tombstone prevents late webhook from recreating user!
  const delPage = await req(env, 'GET', '/account-deletion');
  assert.equal(delPage.status, 200);
  assert.match(await delPage.text(), /does not automatically cancel/i);

  const delRes = await req(env, 'DELETE', '/v1/account', { token: alice });
  assert.equal(delRes.status, 200);
  assert.equal(sqlite.prepare("SELECT id FROM users WHERE id='alice'").get(), undefined);
  rcSubscribers.set('alice', makeSub());
  await webhook({
    event: { id: 'ev-late-deleted', type: 'INITIAL_PURCHASE', event_timestamp_ms: 9000, app_user_id: 'alice', environment: 'PRODUCTION' },
  });
  assert.equal(sqlite.prepare("SELECT id FROM users WHERE id='alice'").get(), undefined);

  // 10. Content-free telemetry recorded proceeds, refund, limit_hit, ai_turn; 90-day retention cleans old rows.
  const telemetryTypes = sqlite.prepare('SELECT DISTINCT event_type FROM telemetry_events').all().map(r => r.event_type);
  assert.ok(telemetryTypes.includes('ai_turn'));
  assert.ok(telemetryTypes.includes('limit_hit'));
  assert.ok(telemetryTypes.includes('subscription_proceeds'));
  assert.ok(telemetryTypes.includes('subscription_refund'));
  sqlite.prepare("INSERT INTO telemetry_events(id, day, event_type, tier, created_at) VALUES ('old-tel', '2026-01-01', 'ai_turn', 'free', datetime('now','-95 days'))").run();
  await app.scheduled({}, env);
  assert.equal(sqlite.prepare("SELECT id FROM telemetry_events WHERE id='old-tel'").get(), undefined);
});
