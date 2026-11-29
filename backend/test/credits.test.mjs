import assert from 'node:assert/strict';
import { generateKeyPairSync, sign } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import app from '../src/index.ts';
import { readCredits, refundCreditsAtomic } from '../src/services/credits.ts';
import { readServerConfig } from '../src/services/quota.ts';

function migrateAll(sqlite) {
  const dir = new URL('../migrations/', import.meta.url);
  for (const file of readdirSync(dir).filter(name => name.endsWith('.sql')).sort()) {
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
function tokenFor(uid, project = 'sample-project', provider = 'google.com') {
  const b64 = value => Buffer.from(JSON.stringify(value)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  const data = b64({ alg: 'RS256', kid: 'local' }) + '.' + b64({
    sub: uid, iss: 'https://securetoken.google.com/' + project, aud: project, auth_time: now, iat: now, exp: now + 3600,
    firebase: { sign_in_provider: provider },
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
    CREDITS_ENABLED: 'true',
    FREE_DAILY_CREDITS: '3',
    PLUS_WEEKLY_CREDITS: '140',
    PLUS_DAILY_CREDIT_CAP: '40',
    CREDIT_COST_TEXT: '1',
    CREDIT_COST_MEDIA: '2',
    PACK_SMALL_FREE: '60',
    PACK_SMALL_PLUS: '100',
    PACK_LARGE_FREE: '180',
    PACK_LARGE_PLUS: '300',
    PACK_SMALL_PRODUCT_ID: 'faithwith_credits_small',
    PACK_LARGE_PRODUCT_ID: 'faithwith_credits_large',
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
  const init = { method, headers: reqHeaders };
  if (body !== undefined) init.body = body instanceof FormData ? body : JSON.stringify(body);
  const res = await app.fetch(new Request('https://worker.test' + path, init), env, {
    waitUntil(p) { work.push(Promise.resolve(p)); },
  });
  await Promise.allSettled(work);
  return res;
}

function voiceForm() {
  const form = new FormData();
  form.append('audio', new File(['OggSsynthetic'], 'note.ogg', { type: 'audio/ogg' }));
  return form;
}

function visionForm() {
  const form = new FormData();
  form.append('image', new File([new Uint8Array([0xff, 0xd8, 0xff, 0xe0])], 'page.jpg', { type: 'image/jpeg' }));
  return form;
}

function mockGeminiAndJwks(t, opts = {}) {
  t.mock.method(globalThis, 'fetch', async (input, init) => {
    const url = new URL(input);
    if (url.hostname === 'www.googleapis.com') {
      return Response.json({ keys: [localJwk] }, { headers: { 'cache-control': 'public, max-age=3600' } });
    }
    if (url.hostname === 'api.revenuecat.com' && opts.onRevenueCat) {
      return opts.onRevenueCat(url, init);
    }
    const body = JSON.parse(init.body);
    const parts = body.contents[0].parts;
    const hasAudio = parts.some(p => p.inlineData?.mimeType?.startsWith('audio/'));
    const hasImage = parts.some(p => p.inlineData?.mimeType?.startsWith('image/'));
    if (hasAudio) {
      if (opts.emptyVoice) {
        return Response.json({ candidates: [{ finishReason: 'STOP', content: { parts: [{ text: JSON.stringify({ transcript: '', mood: null }) }] } }] });
      }
      return Response.json({ candidates: [{ finishReason: 'STOP', content: { parts: [{ text: JSON.stringify({ transcript: 'Pray for peace.', mood: null }) }] } }] });
    }
    if (hasImage) {
      if (opts.emptyVision) {
        return Response.json({ candidates: [{ finishReason: 'STOP', content: { parts: [{ text: JSON.stringify({ extractedText: '', suggestedReference: null }) }] } }] });
      }
      return Response.json({ candidates: [{ finishReason: 'STOP', content: { parts: [{ text: JSON.stringify({ extractedText: 'The Lord is my shepherd.', suggestedReference: 'Psalm 23:1' }) }] } }] });
    }
    const systemText = (body.systemInstruction?.parts ?? []).map(p => p.text ?? '').join('\n');
    if (systemText.includes('Classify ONLY whether the user input expresses imminent self-harm')) {
      return Response.json({
        candidates: [{ finishReason: 'STOP', content: { parts: [{ text: JSON.stringify({ crisis: opts.overQuotaCrisis ? true : false }) }] } }],
      });
    }
    if (opts.failChat) {
      return Response.json({ error: 'unavailable' }, { status: 503 });
    }
    return Response.json({
      candidates: [{
        finishReason: 'STOP',
        content: {
          parts: [{
            text: JSON.stringify({
              reply: opts.replyCrisis ? 'Please seek immediate support.' : 'Peace be with you.',
              suggestedPrayer: null,
              avatarExpression: 'calm',
              detectedEmotion: 'calm',
              usedCitationIds: [],
              needsPastoralCare: false,
              crisis: Boolean(opts.replyCrisis),
            }),
          }],
        },
      }],
    });
  });
}

test('Email/password welcome credits are granted once even while credits are off', async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrateAll(sqlite);
  sqlite.exec("INSERT INTO credit_balances (user_id, bonus_credits) VALUES ('existing', 50)");
  mockGeminiAndJwks(t);
  const env = makeEnv(sqlite, { CREDITS_ENABLED: 'false' });
  const status = (uid, provider) => req(env, 'GET', '/v1/billing/status', {
    token: tokenFor(uid, env.FIREBASE_PROJECT_ID, provider),
  });
  const responses = await Promise.all([
    status('existing', 'password'), status('existing', 'password'),
    status('new', 'password'), status('google', 'google.com'),
  ]);
  for (const response of responses) {
    assert.equal(response.status, 200);
    assert.equal((await response.json()).creditsEnabled, false);
  }
  assert.deepEqual(sqlite.prepare('SELECT bonus_credits FROM credit_balances ORDER BY user_id').all()
    .map(row => row.bonus_credits), [550, 500]);
});

test('Free credits: 3 text turns pass, 4th returns 429 credits_exhausted/daily, voice costs 2, resets next local day, legacy fields match', async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrateAll(sqlite);
  const env = makeEnv(sqlite);
  const state = { overQuotaCrisis: false };
  mockGeminiAndJwks(t, {
    get overQuotaCrisis() { return state.overQuotaCrisis; },
  });

  const tok = tokenFor('free-user');
  const status0 = await (await req(env, 'GET', '/v1/billing/status', { token: tok })).json();
  assert.equal(status0.creditsEnabled, true);
  assert.equal(status0.creditPacks.length, 2);
  assert.equal(status0.creditPacks[0].id, 'small');
  assert.equal(status0.creditPacks[0].productId, 'faithwith_credits_small');
  assert.equal(status0.creditPacks[0].freeCredits, 60);
  assert.equal(status0.creditPacks[0].plusCredits, 100);
  assert.equal(status0.creditPacks[1].id, 'large');
  assert.equal(status0.usage.credits.totalAvailable, 3);
  assert.equal(status0.usage.credits.planRemaining, 3);
  assert.equal(status0.usage.credits.planLimit, 3);
  assert.equal(status0.usage.credits.dailyCapRemaining, null);
  assert.equal(status0.usage.credits.dailyCapLimit, null);
  assert.equal(status0.usage.credits.bonusRemaining, 0);
  assert.equal(status0.usage.dailyTextRemaining, 3);
  assert.equal(status0.usage.monthlyTextRemaining, 3);
  assert.equal(status0.usage.dailyMediaRemaining, 1);
  assert.equal(status0.usage.monthlyMediaRemaining, 1);
  assert.equal(status0.usage.dailyTextLimit, 3);
  assert.equal(status0.usage.monthlyTextLimit, 3);
  assert.equal(status0.usage.dailyResetAt, status0.usage.credits.planResetAt);
  assert.equal(status0.usage.monthlyResetAt, status0.usage.credits.planResetAt);

  // Set timezone so next local day rollover is tested in user's local timezone.
  await req(env, 'PUT', '/v1/profile', {
    token: tok,
    body: { preferredLanguage: 'en', denomination: 'general', preferredTranslation: 'BSB', timezone: 'America/New_York' },
  });

  for (let i = 1; i <= 3; i++) {
    const r = await req(env, 'POST', '/v1/chat', { token: tok, body: { message: `Turn ${i}` } });
    assert.equal(r.status, 200);
    const body = await r.json();
    assert.equal(body.usage.credits.totalAvailable, 3 - i);
    assert.equal(body.usage.dailyTextRemaining, 3 - i);
    assert.equal(body.usage.dailyMediaRemaining, Math.floor((3 - i) / 2));
  }

  // 4th turn gets 429 credits_exhausted / daily
  const r4 = await req(env, 'POST', '/v1/chat', { token: tok, body: { message: 'Turn 4' } });
  assert.equal(r4.status, 429);
  const b4 = await r4.json();
  assert.equal(b4.code, 'credits_exhausted');
  assert.equal(b4.limitKind, 'daily');
  assert.equal(b4.plan, 'free');
  assert.equal(b4.offerEligible, true);
  assert.equal(b4.packsAvailable, true);
  assert.equal(b4.usage.credits.totalAvailable, 0);
  assert.ok(b4.resetAt);

  // Reviewed starter (`s.*`) remains free even when out of credits
  const starterRes = await req(env, 'POST', '/v1/chat', {
    token: tok,
    body: {
      message: 'Where should I begin reading the Bible?',
      suggestion: { id: 's.bible.where-to-begin.v1', catalogVersion: '2026-11-24.1' },
    },
  });
  assert.equal(starterRes.status, 200);

  // Simulate crossing local midnight to next local day -> resets to 3 credits.
  sqlite.exec(`
    UPDATE users SET active_day_date='2000-01-01', active_day_reset_at='2000-01-02T05:00:00.000Z' WHERE id='free-user';
    UPDATE credit_ledger SET period_key='free:2000-01-01' WHERE user_id='free-user' AND bucket='plan';
  `);
  // Also verify local-day boundary math in stored timezone (America/New_York EST = UTC-5 -> 05:00Z reset).
  const freeConfig = readServerConfig(env);
  const freeRow = sqlite.prepare('SELECT * FROM users WHERE id=?').get('free-user');
  const beforeNyMidnight = await readCredits(env.DB, freeRow, freeConfig, new Date('2026-11-30T04:59:59.000Z'));
  const atNyMidnight = await readCredits(env.DB, freeRow, freeConfig, new Date('2026-11-30T05:00:00.000Z'));
  assert.equal(beforeNyMidnight.planResetAt, '2026-11-30T05:00:00.000Z');
  assert.equal(atNyMidnight.planResetAt, '2026-12-01T05:00:00.000Z');
  const voiceUser = tokenFor('free-voice');
  const voice1 = await req(env, 'POST', '/v1/voice', { token: voiceUser, body: voiceForm() });
  assert.equal(voice1.status, 200);
  const voiceBody1 = await voice1.json();
  assert.equal(voiceBody1.usage.credits.totalAvailable, 1); // 3 - 2 = 1
  assert.equal(voiceBody1.usage.dailyTextRemaining, 1);
  assert.equal(voiceBody1.usage.dailyMediaRemaining, 0);

  // Second voice turn needs 2 credits -> blocked with 429; text turn costing 1 still passes!
  const voice2 = await req(env, 'POST', '/v1/voice', { token: voiceUser, body: voiceForm() });
  assert.equal(voice2.status, 429);
  assert.equal((await voice2.json()).code, 'credits_exhausted');
  const textAfterVoice = await req(env, 'POST', '/v1/chat', { token: voiceUser, body: { message: 'One text left' } });
  assert.equal(textAfterVoice.status, 200);
  assert.equal((await textAfterVoice.json()).usage.credits.totalAvailable, 0);

  // After local day rollover on free-user, 3 credits are available again.
  const nextDayChat = await req(env, 'POST', '/v1/chat', { token: tok, body: { message: 'Next local day' } });
  assert.equal(nextDayChat.status, 200);
  assert.equal((await nextDayChat.json()).usage.credits.totalAvailable, 2);
});

test('Plus credits: 40/day daily_cap, bonus works after cap, 140/week weekly, weekly rollover & lapse anchor reset', async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrateAll(sqlite);
  const env = makeEnv(sqlite);
  mockGeminiAndJwks(t);

  const uid = 'plus-user';
  const tok = tokenFor(uid);
  const futureExp = new Date(Date.now() + 30 * 86_400_000).toISOString();
  sqlite.prepare(
    `INSERT INTO users(id, billing_plan, billing_status, is_pro, pro_expires_at)
     VALUES (?, 'plus', 'active', 1, ?)`,
  ).run(uid, futureExp);

  // First turn sets plus_anchor_at and uses 1 credit (139/140 weekly, 39/40 daily cap).
  const first = await req(env, 'POST', '/v1/chat', { token: tok, body: { message: 'Plus 1' } });
  assert.equal(first.status, 200);
  const firstJson = await first.json();
  assert.equal(firstJson.usage.credits.planLimit, 140);
  assert.equal(firstJson.usage.credits.planRemaining, 139);
  assert.equal(firstJson.usage.credits.dailyCapLimit, 40);
  assert.equal(firstJson.usage.credits.dailyCapRemaining, 39);
  assert.equal(firstJson.usage.credits.totalAvailable, 39);
  assert.equal(firstJson.usage.dailyTextLimit, 40);
  assert.equal(firstJson.usage.monthlyTextLimit, 140);

  // Spend 39 more credits today (20 -> 19 media turns + 1 text = 39) -> total 40 today.
  for (let i = 0; i < 19; i++) {
    assert.equal((await req(env, 'POST', '/v1/vision', { token: tok, body: visionForm() })).status, 200);
  }
  assert.equal((await req(env, 'POST', '/v1/chat', { token: tok, body: { message: 'Plus 40th' } })).status, 200);

  // 41st credit today hits daily_cap!
  const capped = await req(env, 'POST', '/v1/chat', { token: tok, body: { message: 'Over daily cap' } });
  assert.equal(capped.status, 429);
  const cappedJson = await capped.json();
  assert.equal(cappedJson.code, 'credits_exhausted');
  assert.equal(cappedJson.limitKind, 'daily_cap');
  assert.equal(cappedJson.plan, 'plus');
  assert.equal(cappedJson.offerEligible, false);
  assert.equal(cappedJson.packsAvailable, true);
  assert.equal(cappedJson.resetAt, cappedJson.usage.credits.dailyCapResetAt);
  assert.equal(cappedJson.usage.credits.planRemaining, 100);
  assert.equal(cappedJson.usage.credits.dailyCapRemaining, 0);
  assert.equal(cappedJson.usage.credits.totalAvailable, 0);

  // Grant 5 bonus credits -> bonus works even while daily_cap is 0!
  sqlite.prepare("UPDATE credit_balances SET bonus_credits = 5 WHERE user_id = ?").run(uid);
  const bonusChat = await req(env, 'POST', '/v1/chat', { token: tok, body: { message: 'Using bonus after cap' } });
  assert.equal(bonusChat.status, 200);
  const bonusJson = await bonusChat.json();
  assert.equal(bonusJson.usage.credits.bonusRemaining, 4);
  assert.equal(bonusJson.usage.credits.planRemaining, 100);
  sqlite.prepare("UPDATE credit_balances SET bonus_credits = 0 WHERE user_id = ?").run(uid);

  // Simulate Day 2, Day 3 (40 + 40 = 80 more -> 120 total) and Day 4 (20 more -> 140 total) within same anchor week.
  const anchorIso = sqlite.prepare('SELECT plus_anchor_at FROM credit_balances WHERE user_id=?').get(uid).plus_anchor_at;
  const anchorMs = Date.parse(anchorIso);
  const dayKey = sqlite.prepare('SELECT active_day_date FROM users WHERE id=?').get(uid).active_day_date;
  const [y, m, d] = dayKey.split('-').map(Number);
  const offsetDay = offset => new Date(Date.UTC(y, m - 1, d - offset)).toISOString().slice(0, 10);
  sqlite.prepare(`INSERT INTO credit_ledger(user_id, kind, amount, bucket, period_key, request_id, created_at) VALUES (?, 'spend', 40, 'plan', ?, 'seed-d2', datetime('now'))`)
    .run(uid, `plus:${anchorMs}:w0:${offsetDay(1)}`);
  sqlite.prepare(`INSERT INTO credit_ledger(user_id, kind, amount, bucket, period_key, request_id, created_at) VALUES (?, 'spend', 40, 'plan', ?, 'seed-d3', datetime('now'))`)
    .run(uid, `plus:${anchorMs}:w0:${offsetDay(2)}`);
  sqlite.prepare(`INSERT INTO credit_ledger(user_id, kind, amount, bucket, period_key, request_id, created_at) VALUES (?, 'spend', 20, 'plan', ?, 'seed-d4', datetime('now'))`)
    .run(uid, `plus:${anchorMs}:w0:${offsetDay(3)}`);

  // Roll active_day_date forward so daily cap is fresh (40/40), but weekly remaining is 0/140!
  sqlite.prepare("UPDATE users SET active_day_date='2000-01-01', active_day_reset_at='2000-01-02T00:00:00.000Z' WHERE id=?").run(uid);
  const weeklyBlocked = await req(env, 'POST', '/v1/chat', { token: tok, body: { message: 'Over 140 weekly' } });
  assert.equal(weeklyBlocked.status, 429);
  const weeklyJson = await weeklyBlocked.json();
  assert.equal(weeklyJson.code, 'credits_exhausted');
  assert.equal(weeklyJson.limitKind, 'weekly');
  assert.equal(weeklyJson.resetAt, weeklyJson.usage.credits.planResetAt);

  // Advance into week 1 by shifting plus_anchor_at back by 7 days -> weekly resets to 140!
  const eightDaysAgo = new Date(Date.now() - 8 * 86_400_000).toISOString();
  sqlite.prepare('UPDATE credit_balances SET plus_anchor_at = ? WHERE user_id = ?').run(eightDaysAgo, uid);
  const newWeek = await req(env, 'POST', '/v1/chat', { token: tok, body: { message: 'Week 2 turn' } });
  assert.equal(newWeek.status, 200);
  assert.equal((await newWeek.json()).usage.credits.planRemaining, 139);

  // Lapse Plus and return later -> anchor resets to the new moment and week restarts at 140!
  sqlite.prepare("UPDATE users SET is_pro = 0, billing_plan = 'free', billing_status = 'expired' WHERE id = ?").run(uid);
  await req(env, 'GET', '/v1/billing/status', { token: tok });
  assert.equal(sqlite.prepare('SELECT plus_anchor_at FROM credit_balances WHERE user_id = ?').get(uid).plus_anchor_at, null);

  sqlite.prepare("UPDATE users SET is_pro = 1, billing_plan = 'plus', billing_status = 'active', pro_expires_at = ? WHERE id = ?").run(futureExp, uid);
  const resumed = await req(env, 'GET', '/v1/billing/status', { token: tok });
  const resumedJson = await resumed.json();
  assert.equal(resumedJson.usage.credits.planRemaining, 140);
  const newAnchor = sqlite.prepare('SELECT plus_anchor_at FROM credit_balances WHERE user_id = ?').get(uid).plus_anchor_at;
  assert.ok(newAnchor && Date.parse(newAnchor) > Date.parse(eightDaysAgo));
});

test('Spend order (plan before bonus), split refund back to exact buckets, and failure/crisis refunds', async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrateAll(sqlite);
  const env = makeEnv(sqlite);
  const state = { failChat: false, emptyVoice: false, replyCrisis: false };
  mockGeminiAndJwks(t, {
    get failChat() { return state.failChat; },
    get emptyVoice() { return state.emptyVoice; },
    get replyCrisis() { return state.replyCrisis; },
  });

  const uid = 'split-user';
  const tok = tokenFor(uid);
  // Spend 2 of 3 plan credits, then give 5 bonus credits -> 1 plan + 5 bonus = 6 total.
  assert.equal((await req(env, 'POST', '/v1/chat', { token: tok, body: { message: 'T1' } })).status, 200);
  assert.equal((await req(env, 'POST', '/v1/chat', { token: tok, body: { message: 'T2' } })).status, 200);
  sqlite.prepare("UPDATE credit_balances SET bonus_credits = 5 WHERE user_id = ?").run(uid);

  // Voice turn costs 2 -> spends 1 plan + 1 bonus, leaving 0 plan + 4 bonus!
  const splitVoice = await req(env, 'POST', '/v1/voice', { token: tok, body: voiceForm() });
  assert.equal(splitVoice.status, 200);
  const splitJson = await splitVoice.json();
  assert.equal(splitJson.usage.credits.planRemaining, 0);
  assert.equal(splitJson.usage.credits.bonusRemaining, 4);
  assert.equal(splitJson.usage.credits.totalAvailable, 4);

  // Verify ledger split and idempotent refundCreditsAtomic returning 1 to plan + 1 to bonus.
  const spendRows = sqlite.prepare("SELECT bucket, amount, request_id FROM credit_ledger WHERE user_id = ? AND kind = 'spend' ORDER BY id DESC LIMIT 2").all(uid);
  const splitReqId = spendRows[0].request_id;
  assert.deepEqual(spendRows.map(r => [r.bucket, r.amount]).sort(), [['bonus', 1], ['plan', 1]]);

  const db = env.DB;
  await refundCreditsAtomic(db, uid, splitReqId);
  await refundCreditsAtomic(db, uid, splitReqId); // second call is a no-op
  const config = readServerConfig(env);
  const userRow = sqlite.prepare('SELECT * FROM users WHERE id = ?').get(uid);
  const afterRefund = await readCredits(db, userRow, config);
  assert.equal(afterRefund.planRemaining, 1);
  assert.equal(afterRefund.bonusRemaining, 5);

  // Failed voice 422 refunds split turn (1 plan + 1 bonus) back cleanly.
  state.emptyVoice = true;
  const v422 = await req(env, 'POST', '/v1/voice', { token: tok, body: voiceForm() });
  assert.equal(v422.status, 422);
  state.emptyVoice = false;
  const after422 = await (await req(env, 'GET', '/v1/billing/status', { token: tok })).json();
  assert.equal(after422.usage.credits.planRemaining, 1);
  assert.equal(after422.usage.credits.bonusRemaining, 5);

  // Model crisis reply refunds turn and returns updated usage!
  state.replyCrisis = true;
  const crisisRes = await req(env, 'POST', '/v1/chat', { token: tok, body: { message: 'Ambiguous phrase' } });
  assert.equal(crisisRes.status, 200);
  const crisisJson = await crisisRes.json();
  assert.equal(crisisJson.crisis, true);
  assert.equal(crisisJson.usage.credits.planRemaining, 1);
  assert.equal(crisisJson.usage.credits.bonusRemaining, 5);
  state.replyCrisis = false;

  // Provider 503 refunds turn.
  state.failChat = true;
  const failRes = await req(env, 'POST', '/v1/chat', { token: tok, body: { message: 'Should fail 503' } });
  assert.equal(failRes.status, 503);
  state.failChat = false;
  const after503 = await (await req(env, 'GET', '/v1/billing/status', { token: tok })).json();
  assert.equal(after503.usage.credits.planRemaining, 1);
  assert.equal(after503.usage.credits.bonusRemaining, 5);
});

test('Concurrency: parallel spends cannot overspend plan or bonus credits', async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrateAll(sqlite);
  const env = makeEnv(sqlite, { FREE_DAILY_CREDITS: '1' });
  mockGeminiAndJwks(t);

  // 1. Parallel burst on last plan credit (1 remaining, 6 parallel requests).
  const planTok = tokenFor('race-plan');
  const planBurst = await Promise.all(
    Array.from({ length: 6 }, (_, i) =>
      req(env, 'POST', '/v1/chat', { token: planTok, body: { message: `Plan race ${i}` } }),
    ),
  );
  assert.equal(planBurst.filter(r => r.status === 200).length, 1);
  assert.equal(planBurst.filter(r => r.status === 429).length, 5);

  // 2. Parallel burst on last bonus credit (0 plan + 1 bonus, 6 parallel requests).
  const bonusTok = tokenFor('race-bonus');
  assert.equal((await req(env, 'POST', '/v1/chat', { token: bonusTok, body: { message: 'Drain plan' } })).status, 200);
  sqlite.prepare("UPDATE credit_balances SET bonus_credits = 1 WHERE user_id = 'race-bonus'").run();
  const bonusBurst = await Promise.all(
    Array.from({ length: 6 }, (_, i) =>
      req(env, 'POST', '/v1/chat', { token: bonusTok, body: { message: `Bonus race ${i}` } }),
    ),
  );
  assert.equal(bonusBurst.filter(r => r.status === 200).length, 1);
  assert.equal(bonusBurst.filter(r => r.status === 429).length, 5);
  assert.equal(sqlite.prepare("SELECT bonus_credits FROM credit_balances WHERE user_id = 'race-bonus'").get().bonus_credits, 0);
});

test('Packs: sync and webhook grant once, Free vs Plus amounts, sandbox ignored, refund revokes floored at 0 without changing Plus, works when CREDITS_ENABLED=false', async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrateAll(sqlite);
  const rcSubscribers = new Map();
  const env = makeEnv(sqlite, { ALLOW_SANDBOX_PURCHASES: 'false' });
  mockGeminiAndJwks(t, {
    onRevenueCat(url) {
      const uid = decodeURIComponent(url.pathname.split('/').pop());
      const sub = rcSubscribers.get(uid);
      if (!sub) return new Response('Not found', { status: 404 });
      return Response.json({ subscriber: sub });
    },
  });

  const webhook = body =>
    req(env, 'POST', '/webhooks/revenuecat', {
      headers: { Authorization: env.REVENUECAT_WEBHOOK_SECRET },
      body,
    });

  // 1. Free user: sync grants small pack (60) + ignores sandbox entry; subsequent webhook with same txId does NOT double!
  const freeUid = 'pack-free';
  const freeTok = tokenFor(freeUid);
  rcSubscribers.set(freeUid, {
    entitlements: {},
    subscriptions: {},
    non_subscriptions: {
      faithwith_credits_small: [
        { id: 'rc-1', store_transaction_id: 'tx-free-1', purchase_date: '2026-11-30T00:00:00Z', is_sandbox: false, store: 'app_store' },
        { id: 'rc-sb', store_transaction_id: 'tx-free-sb', purchase_date: '2026-11-30T00:00:00Z', is_sandbox: true, store: 'app_store' },
      ],
    },
  });

  const sync1 = await req(env, 'POST', '/v1/billing/credits/sync', { token: freeTok });
  assert.equal(sync1.status, 200);
  const sync1Json = await sync1.json();
  assert.equal(sync1Json.usage.credits.bonusRemaining, 60);

  // Repeat sync + webhook for same transaction_id -> still 60!
  await req(env, 'POST', '/v1/billing/credits/sync', { token: freeTok });
  const whDup = await webhook({
    event: {
      id: 'ev-pack-free-1',
      type: 'NON_RENEWING_PURCHASE',
      event_timestamp_ms: 1000,
      environment: 'PRODUCTION',
      app_user_id: freeUid,
      product_id: 'faithwith_credits_small',
      transaction_id: 'tx-free-1',
    },
  });
  assert.equal(whDup.status, 200);
  assert.equal(sqlite.prepare('SELECT bonus_credits FROM credit_balances WHERE user_id=?').get(freeUid).bonus_credits, 60);

  // Sandbox webhook ignored when ALLOW_SANDBOX_PURCHASES=false
  const whSb = await webhook({
    event: {
      id: 'ev-pack-sb',
      type: 'NON_RENEWING_PURCHASE',
      event_timestamp_ms: 1100,
      environment: 'SANDBOX',
      app_user_id: freeUid,
      product_id: 'faithwith_credits_large',
      transaction_id: 'tx-sb-wh',
    },
  });
  assert.equal((await whSb.json()).ignored, 'sandbox');
  assert.equal(sqlite.prepare('SELECT bonus_credits FROM credit_balances WHERE user_id=?').get(freeUid).bonus_credits, 60);

  // 2. Plus user: webhook grants large pack (300) first (using original_transaction_id fallback), sync does NOT double!
  const plusUid = 'pack-plus';
  const plusTok = tokenFor(plusUid);
  const futureExp = new Date(Date.now() + 30 * 86_400_000).toISOString();
  sqlite.prepare(
    `INSERT INTO users(id, billing_plan, billing_status, is_pro, pro_expires_at) VALUES (?, 'plus', 'active', 1, ?)`,
  ).run(plusUid, futureExp);

  await webhook({
    event: {
      id: 'ev-pack-plus-1',
      type: 'NON_RENEWING_PURCHASE',
      event_timestamp_ms: 2000,
      environment: 'PRODUCTION',
      app_user_id: plusUid,
      product_id: 'faithwith_credits_large',
      original_transaction_id: 'tx-plus-large-1',
    },
  });
  assert.equal(sqlite.prepare('SELECT bonus_credits FROM credit_balances WHERE user_id=?').get(plusUid).bonus_credits, 300);

  rcSubscribers.set(plusUid, {
    entitlements: {
      companion_plus: { product_identifier: 'companion_plus_monthly', expires_date: futureExp, is_sandbox: false, store: 'play_store' },
    },
    subscriptions: {
      companion_plus_monthly: { expires_date: futureExp, is_sandbox: false, store: 'play_store' },
    },
    non_subscriptions: {
      faithwith_credits_large: [
        { id: 'rc-p1', store_transaction_id: 'tx-plus-large-1', purchase_date: '2026-11-30T00:00:00Z', is_sandbox: false, store: 'play_store' },
      ],
    },
  });
  const plusSync = await (await req(env, 'POST', '/v1/billing/credits/sync', { token: plusTok })).json();
  assert.equal(plusSync.usage.credits.bonusRemaining, 300);

  // 3. Partial spend then pack refund (CANCELLATION with CUSTOMER_SUPPORT) floors at 0 and keeps Plus active!
  sqlite.prepare('UPDATE credit_balances SET bonus_credits = 120 WHERE user_id = ?').run(plusUid);
  await webhook({
    event: {
      id: 'ev-pack-plus-refund',
      type: 'CANCELLATION',
      cancel_reason: 'CUSTOMER_SUPPORT',
      event_timestamp_ms: 3000,
      environment: 'PRODUCTION',
      app_user_id: plusUid,
      product_id: 'faithwith_credits_large',
      transaction_id: 'tx-plus-large-1',
    },
  });
  assert.equal(sqlite.prepare('SELECT bonus_credits FROM credit_balances WHERE user_id=?').get(plusUid).bonus_credits, 0);
  assert.equal(sqlite.prepare('SELECT revoked FROM credit_pack_grants WHERE store_transaction_id=?').get('tx-plus-large-1').revoked, 1);
  const plusAfterRefund = await (await req(env, 'GET', '/v1/billing/status', { token: plusTok })).json();
  assert.equal(plusAfterRefund.isPro, true);
  assert.equal(plusAfterRefund.plan, 'plus');
  // Sync after revoke must NOT re-grant the revoked transaction
  const syncAfterRevoke = await (await req(env, 'POST', '/v1/billing/credits/sync', { token: plusTok })).json();
  assert.equal(syncAfterRevoke.usage.credits.bonusRemaining, 0);

  // 4. CREDITS_ENABLED=false: sync & webhook still record/grant packs, and responses have NO `credits` field!
  const disabledEnv = makeEnv(sqlite, { CREDITS_ENABLED: 'false' });
  const offUid = 'pack-while-off';
  const offTok = tokenFor(offUid);
  rcSubscribers.set(offUid, {
    entitlements: {},
    subscriptions: {},
    non_subscriptions: {
      faithwith_credits_small: [
        { id: 'rc-off', store_transaction_id: 'tx-off-1', purchase_date: '2026-11-30T00:00:00Z', is_sandbox: false, store: 'app_store' },
      ],
    },
  });
  const offSync = await (await req(disabledEnv, 'POST', '/v1/billing/credits/sync', { token: offTok })).json();
  assert.equal('credits' in offSync.usage, false);
  assert.equal(sqlite.prepare('SELECT bonus_credits FROM credit_balances WHERE user_id=?').get(offUid).bonus_credits, 60);

  const offChat = await (await req(disabledEnv, 'POST', '/v1/chat', { token: offTok, body: { message: 'Legacy mode' } })).json();
  assert.equal('credits' in offChat.usage, false);
  const offStatus = await (await req(disabledEnv, 'GET', '/v1/billing/status', { token: offTok })).json();
  assert.equal(offStatus.creditsEnabled, false);
  assert.equal('credits' in offStatus.usage, false);
});

test('Over-quota safety screen, REFUND webhook, sandbox-allowed sync, and account deletion cleanup', async t => {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrateAll(sqlite);
  const rcSubscribers = new Map();
  const env = makeEnv(sqlite, {
    FREE_DAILY_CREDITS: '1',
    ALLOW_SANDBOX_PURCHASES: 'true',
    SAFETY_SCREEN_DAILY_LIMIT: '2',
  });
  const state = { overQuotaCrisis: true };
  mockGeminiAndJwks(t, {
    get overQuotaCrisis() { return state.overQuotaCrisis; },
    onRevenueCat(url) {
      const uid = decodeURIComponent(url.pathname.split('/').pop());
      const sub = rcSubscribers.get(uid);
      if (!sub) return new Response('Not found', { status: 404 });
      return Response.json({ subscriber: sub });
    },
  });

  // 1. Exhaust 1 credit, then hit 429 candidate -> bounded safety screen rescues crisis and sets offerEligible=false
  const uid = 'safety-pack-user';
  const tok = tokenFor(uid);
  assert.equal((await req(env, 'POST', '/v1/chat', { token: tok, body: { message: 'Spend 1' } })).status, 200);
  const screenRes = await req(env, 'POST', '/v1/chat', { token: tok, body: { message: 'Feeling hopeless' } });
  assert.equal(screenRes.status, 200);
  const screenJson = await screenRes.json();
  assert.equal(screenJson.crisis, true);
  assert.equal(screenJson.offerEligible, false);

  state.overQuotaCrisis = false;
  const blockedRes = await req(env, 'POST', '/v1/chat', { token: tok, body: { message: 'Safe follow up' } });
  assert.equal(blockedRes.status, 429);
  assert.equal((await blockedRes.json()).code, 'credits_exhausted');

  // 2. Sandbox purchase accepted when ALLOW_SANDBOX_PURCHASES=true, and REFUND webhook revokes it
  rcSubscribers.set(uid, {
    entitlements: {},
    subscriptions: {},
    non_subscriptions: {
      faithwith_credits_small: [
        { id: 'rc-sb', store_transaction_id: 'tx-sb-ok', purchase_date: '2026-11-30T00:00:00Z', is_sandbox: true, store: 'app_store' },
      ],
    },
  });
  const syncRes = await (await req(env, 'POST', '/v1/billing/credits/sync', { token: tok })).json();
  assert.equal(syncRes.usage.credits.bonusRemaining, 60);

  const refundRes = await req(env, 'POST', '/webhooks/revenuecat', {
    headers: { Authorization: env.REVENUECAT_WEBHOOK_SECRET },
    body: {
      event: {
        id: 'ev-sb-refund',
        type: 'REFUND',
        event_timestamp_ms: 4000,
        environment: 'SANDBOX',
        app_user_id: uid,
        product_id: 'faithwith_credits_small',
        transaction_id: 'tx-sb-ok',
      },
    },
  });
  assert.equal(refundRes.status, 200);
  assert.equal(sqlite.prepare('SELECT bonus_credits FROM credit_balances WHERE user_id=?').get(uid).bonus_credits, 0);
  assert.equal(sqlite.prepare('SELECT revoked FROM credit_pack_grants WHERE store_transaction_id=?').get('tx-sb-ok').revoked, 1);

  // 3. Account deletion deletes credit rows for deleted user while leaving other users intact
  const otherTok = tokenFor('other-user');
  assert.equal((await req(env, 'POST', '/v1/chat', { token: otherTok, body: { message: 'Other user turn' } })).status, 200);

  const delRes = await req(env, 'DELETE', '/v1/account', { token: tok });
  assert.equal(delRes.status, 200);
  assert.equal(sqlite.prepare('SELECT COUNT(*) AS n FROM credit_balances WHERE user_id=?').get(uid).n, 0);
  assert.equal(sqlite.prepare('SELECT COUNT(*) AS n FROM credit_ledger WHERE user_id=?').get(uid).n, 0);
  assert.equal(sqlite.prepare('SELECT COUNT(*) AS n FROM credit_pack_grants WHERE user_id=?').get(uid).n, 0);
  assert.equal(sqlite.prepare("SELECT COUNT(*) AS n FROM credit_balances WHERE user_id='other-user'").get().n, 1);
  assert.equal(sqlite.prepare("SELECT COUNT(*) AS n FROM credit_ledger WHERE user_id='other-user'").get().n, 1);
});
