import { Hono, type Context } from 'hono';
import { bodyLimit } from 'hono/body-limit';
import { cors } from 'hono/cors';
import { HTTPException } from 'hono/http-exception';
import { z } from 'zod';
import { firebaseAuth } from './middleware/firebaseAuth';
import { crisisFollowUp, crisisReply, deepModel, failureLog, failureReason, fastModel, generateReply, readStudyImage, safetyReply, transcribeVoice } from './services/gemini';
import { localScripturePassages, retrievePassages } from './services/rag';
import { dailyDevotional } from './services/devotional';
import { passageCandidates, resolvePassage } from './services/bsb';
import { reviewedSuggestion, starterSuggestions } from './services/chatSuggestions';
import { createLiveCallSession, liveCallVoice } from './services/liveCall';

// Wrangler generates literal types for vars; dashboard edits are valid at runtime.
export type Env = {
  [K in keyof CompanionBindings]: CompanionBindings[K] extends string ? string : CompanionBindings[K]
} & {
  FIREBASE_PROJECT_ID?: string; GEMINI_API_KEY: string; CF_AIG_TOKEN?: string;
  MODEL_FAST?: string; MODEL_DEEP?: string;
  LIVE_CALL_MODEL?: string; LIVE_CALL_TEST_UID?: string; LIVE_CALL_MANUAL_ACTIVITY?: string;
};
export type AppEnv = { Bindings: Env; Variables: { uid: string } };
type Ctx = Context<AppEnv>;
const app = new Hono<AppEnv>();
const text = (max: number) => z.string().trim().min(1).max(max);
const language = z.string().max(35).regex(/^[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})*$/i);
const profile = z.object({
  displayName: text(100).nullable().optional(), preferredLanguage: language,
  denomination: z.enum(['general', 'catholic', 'protestant', 'orthodox']),
  preferredTranslation: z.enum(['BSB', 'WEB', 'KJV']),
}).strict();
const chat = z.object({
  message: text(4000), conversationId: z.string().regex(/^[\w-]{1,100}$/).optional(),
  mood: text(48).optional(), language: language.optional(), includePrayer: z.boolean().optional(),
  includeAudio: z.boolean().optional(),
  suggestion: z.object({ id: z.string().max(80).regex(/^[sf]\.[a-z0-9-]+\.[a-z0-9-]+\.v\d+$/),
    catalogVersion: text(32) }).strict().optional(),
}).strict();
const replyReport = z.object({
  source: z.enum(['chat', 'live_call']),
  reason: z.enum(['inaccurate_scripture', 'harmful', 'theology', 'unhelpful', 'other']),
  reply: text(8000),
  citations: z.array(z.object({ reference: text(100), translation: text(24) }).strict()).max(16),
  note: text(500).optional(),
  conversationId: chat.shape.conversationId,
}).strict().refine(p => p.source === 'chat' || !p.conversationId);
const status = z.enum(['active', 'answered']);
const prayer = z.object({ title: text(160), body: text(4000), scriptureRef: text(160).nullable().optional() }).strict();
// Per-save idempotency key: generated once by the client for a save and reused across retries of that
// same save. Scoped to the authenticated user by the unique index in migration 0002.
const saveKey = z.string().regex(/^[\w-]{8,100}$/);
const prayerSave = prayer.extend({ saveKey: saveKey.optional() });
const patchPrayer = prayer.partial().extend({ status: status.optional(), answeredNote: text(2000).nullable().optional() })
  .refine(p => Object.keys(p).length > 0);
const fields = 'id, title, body, scripture_ref AS scriptureRef, status, answered_note AS answeredNote, answered_at AS answeredAt, created_at AS createdAt, updated_at AS updatedAt';
type StoredPrayer = { title: string; body: string; scriptureRef: string | null };
const proSql = "(is_pro = 1 AND (pro_expires_at IS NULL OR datetime(pro_expires_at) > datetime('now')))";

async function body<T extends z.ZodTypeAny>(c: Ctx, schema: T): Promise<z.output<T>> {
  if (c.req.header('content-type')?.split(';')[0].trim().toLowerCase() !== 'application/json')
    throw new HTTPException(415, { message: 'Use application/json' });
  const result = schema.safeParse(await c.req.json().catch(() => null));
  if (!result.success) throw new HTTPException(400, { message: 'Invalid request body' });
  return result.data;
}

function ensureUser(db: D1Database, uid: string) {
  return db.prepare('INSERT INTO users(id) VALUES (?) ON CONFLICT(id) DO NOTHING').bind(uid);
}
function dailyLimit(value: string) {
  if (!/^\d{1,6}$/.test(value)) throw new Error('Invalid daily limit');
  return Number(value);
}
app.use('*', cors());
app.use('/v1/*', async (c, next) => { c.header('Cache-Control', 'no-store'); await next(); });
app.use('/v1/*', firebaseAuth);
const maxVoiceBytes = 5_000_000;
const maxVisionBytes = 2_000_000;
const rejectLarge = (c: Ctx) => c.json({ error: 'Body too large' }, 413);
const jsonLimit = bodyLimit({ maxSize: 32 * 1024, onError: rejectLarge });
const voiceLimit = bodyLimit({ maxSize: maxVoiceBytes + 8192, onError: rejectLarge });
const visionLimit = bodyLimit({ maxSize: maxVisionBytes + 8192, onError: rejectLarge });
app.use('/v1/*', (c, next) => {
  const limit = c.req.path === '/v1/voice' ? voiceLimit : c.req.path === '/v1/vision' ? visionLimit : jsonLimit;
  return limit(c, next);
});
app.onError((err, c) => {
  if (err instanceof HTTPException) return c.json({ error: err.message }, err.status);
  // Content-free: the record names the failure class, model stage and model only — never user text,
  // media, transcripts or provider URLs.
  console.error(JSON.stringify({ event: 'request_failed', ...failureLog(err) }));
  return c.json({ error: 'Service unavailable' }, 503);
});
app.get('/health', c => {
  c.header('Cache-Control', 'no-store');
  return c.json({ ok: true, ragEnabled: c.env.USE_RAG === 'true',
    models: { fast: fastModel(c.env), deep: deepModel(c.env) }, timestamp: new Date().toISOString() });
});
app.get('/v1/avatar/config', c => c.json({ error: 'Avatar storage unavailable' }, 503));

app.get('/v1/devotional/daily', c => {
  const requested = c.req.queries('lang') ?? ['en'];
  const parsed = language.safeParse(requested[0]);
  if (requested.length !== 1 || !parsed.success)
    return c.json({ error: 'Invalid devotional language' }, 400);
  return c.json(dailyDevotional(new Date(), parsed.data));
});

app.get('/v1/profile', async c => {
  const saved = await c.env.DB.prepare(
    `SELECT display_name AS displayName, preferred_language AS preferredLanguage, denomination,
      preferred_translation AS preferredTranslation FROM users WHERE id=?`
  ).bind(c.get('uid')).first();
  return c.json(saved ?? { displayName: null, preferredLanguage: 'en', denomination: 'general', preferredTranslation: 'BSB' });
});

app.put('/v1/profile', async c => {
  const p = await body(c, profile);
  await c.env.DB.prepare(`INSERT INTO users(id, display_name, preferred_language, denomination, preferred_translation)
    VALUES (?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET display_name=excluded.display_name,
    preferred_language=excluded.preferred_language, denomination=excluded.denomination,
    preferred_translation=excluded.preferred_translation, updated_at=datetime('now')`)
    .bind(c.get('uid'), p.displayName ?? null, p.preferredLanguage, p.denomination, p.preferredTranslation).run();
  return c.json({ ...p, displayName: p.displayName ?? null });
});

app.get('/v1/prayers', async c => {
  const filter = c.req.query('status');
  const page = z.object({ limit: z.coerce.number().int().min(1).max(100).default(50),
    offset: z.coerce.number().int().min(0).max(1_000_000).default(0) }).safeParse(c.req.query());
  if ((filter !== undefined && !status.safeParse(filter).success) || !page.success)
    throw new HTTPException(400, { message: 'Invalid prayer filter or page' });
  const params = filter ? [c.get('uid'), filter] : [c.get('uid')];
  const { results } = await c.env.DB.prepare(`SELECT ${fields} FROM prayer_journal WHERE user_id=?
    ${filter ? 'AND status=?' : ''} ORDER BY updated_at DESC, id LIMIT ? OFFSET ?`)
    .bind(...params, page.data.limit, page.data.offset).all();
  return c.json({ prayers: results });
});
app.get('/v1/prayers/:id', async c => {
  const row = await c.env.DB.prepare(`SELECT ${fields} FROM prayer_journal WHERE user_id=? AND id=?`)
    .bind(c.get('uid'), c.req.param('id')).first();
  return row ? c.json(row) : c.json({ error: 'Prayer not found' }, 404);
});
app.post('/v1/prayers', async c => {
  const p = await body(c, prayerSave);
  const { DB } = c.env;
  const uid = c.get('uid');
  const key = p.saveKey ?? null;
  // One statement both deduplicates and enforces the free cap: the NOT EXISTS check handles a
  // sequential retry, and the unique (user_id, save_key) index handles concurrent retries.
  const [, inserted] = await DB.batch([ensureUser(DB, uid), DB.prepare(`INSERT INTO prayer_journal
    (id,user_id,title,body,scripture_ref,save_key) SELECT ?, id, ?, ?, ?, ? FROM users WHERE id=?
    AND (? IS NULL OR NOT EXISTS (SELECT 1 FROM prayer_journal WHERE user_id=? AND save_key=?))
    AND (${proSql} OR (SELECT COUNT(*) FROM prayer_journal WHERE user_id=?) < 10)
    ON CONFLICT DO NOTHING RETURNING ${fields}`)
    .bind(crypto.randomUUID(), p.title, p.body, p.scriptureRef ?? null, key, uid, key, uid, key, uid)]);
  if (inserted.results.length) return c.json(inserted.results[0], 201);
  if (key) {
    const existing = await DB.prepare(`SELECT ${fields} FROM prayer_journal WHERE user_id=? AND save_key=?`)
      .bind(uid, key).first<StoredPrayer>();
    if (existing) {
      // The save may already be stored and only the response lost. Replaying the same content is
      // idempotent; replaying a key with edited content is a conflict, never a silent overwrite and
      // never a second entry. A key that was never stored (for example a refused first attempt)
      // reaches the insert above and saves the edited content normally.
      const unchanged = existing.title === p.title && existing.body === p.body &&
        (existing.scriptureRef ?? null) === (p.scriptureRef ?? null);
      if (unchanged) return c.json(existing, 200);
      return c.json({ error: 'Save key already used for a different prayer', code: 'save_conflict' }, 409);
    }
  }
  return c.json({ error: 'Free prayer journal is full' }, 403);
});
app.patch('/v1/prayers/:id', async c => {
  const p = await body(c, patchPrayer);
  const row = await c.env.DB.prepare(`UPDATE prayer_journal SET title=COALESCE(?1,title), body=COALESCE(?2,body),
    scripture_ref=CASE WHEN ?3 THEN ?4 ELSE scripture_ref END, status=COALESCE(?5,status),
    answered_at=CASE WHEN ?5='answered' THEN COALESCE(answered_at,datetime('now')) WHEN ?5='active' THEN NULL ELSE answered_at END,
    answered_note=CASE WHEN COALESCE(?5,status)='active' THEN NULL WHEN ?6 THEN ?7 ELSE answered_note END,
    updated_at=datetime('now') WHERE id=?8 AND user_id=?9 RETURNING ${fields}`)
    .bind(p.title ?? null, p.body ?? null, Number(p.scriptureRef !== undefined), p.scriptureRef ?? null,
      p.status ?? null, Number(p.answeredNote !== undefined), p.answeredNote ?? null, c.req.param('id'), c.get('uid')).first();
  return row ? c.json(row) : c.json({ error: 'Prayer not found' }, 404);
});
app.delete('/v1/prayers/:id', async c => {
  const row = await c.env.DB.prepare('DELETE FROM prayer_journal WHERE id=? AND user_id=? RETURNING id')
    .bind(c.req.param('id'), c.get('uid')).first();
  return row ? c.body(null, 204) : c.json({ error: 'Prayer not found' }, 404);
});

type User = { language: string; denomination: string; translation: string; pro: number; chat_epoch: number };
type Usage = { text_count: number; media_count: number };
const zeroUsage: Usage = { text_count: 0, media_count: 0 };
const chatRetentionCutoff = "datetime('now','-30 days')";

const noteBody = z.object({ content: text(200) }).strict();
const notesPreference = z.object({ enabled: z.boolean() }).strict();

app.get('/v1/notes', async c => {
  const uid = c.get('uid');
  const [user, notes] = await c.env.DB.batch([
    c.env.DB.prepare('SELECT notes_enabled AS enabled FROM users WHERE id=?').bind(uid),
    c.env.DB.prepare('SELECT id, content FROM noah_notes WHERE user_id=? ORDER BY rowid DESC LIMIT 30').bind(uid),
  ]);
  return c.json({ enabled: (user.results[0] as { enabled: number } | undefined)?.enabled === 1, notes: notes.results });
});

app.put('/v1/notes/settings', async c => {
  const { enabled } = await body(c, notesPreference);
  await c.env.DB.prepare(`INSERT INTO users(id,notes_enabled) VALUES (?,?)
    ON CONFLICT(id) DO UPDATE SET notes_enabled=excluded.notes_enabled`).bind(c.get('uid'), Number(enabled)).run();
  return c.body(null, 204);
});

app.post('/v1/notes', async c => {
  const { content } = await body(c, noteBody);
  const uid = c.get('uid');
  const note = await c.env.DB.prepare(`INSERT INTO noah_notes(id,user_id,content)
    SELECT ?,id,? FROM users WHERE id=? AND notes_enabled=1
      AND (SELECT count(*) FROM noah_notes WHERE user_id=users.id)<30
    RETURNING id,content`).bind(crypto.randomUUID(), content, uid).first();
  return note ? c.json(note, 201) : c.json({ error: 'Enable notes and keep fewer than 30 saved notes' }, 409);
});

app.patch('/v1/notes/:id', async c => {
  const { content } = await body(c, noteBody);
  const note = await c.env.DB.prepare('UPDATE noah_notes SET content=? WHERE id=? AND user_id=? RETURNING id,content')
    .bind(content, c.req.param('id'), c.get('uid')).first();
  return note ? c.json(note) : c.json({ error: 'Note not found' }, 404);
});

app.delete('/v1/notes/:id', async c => {
  const note = await c.env.DB.prepare('DELETE FROM noah_notes WHERE id=? AND user_id=? RETURNING id')
    .bind(c.req.param('id'), c.get('uid')).first();
  return note ? c.body(null, 204) : c.json({ error: 'Note not found' }, 404);
});

app.get('/v1/chat/suggestions', async c => {
  const kinds = c.req.queries('kind') ?? ['starter'];
  if (kinds.length !== 1 || kinds[0] !== 'starter')
    return c.json({ error: 'Invalid suggestion kind' }, 400);
  const requestedLang = c.req.queries('language');
  if (requestedLang && (requestedLang.length !== 1 || !language.safeParse(requestedLang[0]).success))
    return c.json({ error: 'Invalid suggestion language' }, 400);
  const lang = requestedLang?.[0] ?? (await c.env.DB.prepare(
    'SELECT preferred_language AS language FROM users WHERE id=?',
  ).bind(c.get('uid')).first<{ language: string }>())?.language ?? 'en';
  return c.json(starterSuggestions({ language: lang }));
});

app.get('/v1/chat/recent', async c => {
  const { results } = await c.env.DB.prepare(`
    SELECT conversation_id AS conversationId, role, content, modality,
      suggested_prayer AS suggestedPrayer, detected_emotion AS detectedEmotion,
      CASE WHEN json_valid(citations_json) THEN citations_json ELSE '[]' END AS citationsJson
    FROM messages WHERE user_id=?1 AND created_at >= ${chatRetentionCutoff}
      AND conversation_id = (
        SELECT id FROM conversations WHERE user_id=?1 AND updated_at >= ${chatRetentionCutoff}
          AND EXISTS (SELECT 1 FROM messages AS m WHERE m.conversation_id=conversations.id
            AND m.user_id=?1 AND m.created_at >= ${chatRetentionCutoff})
        ORDER BY updated_at DESC, rowid DESC LIMIT 1
      )
    ORDER BY created_at DESC, rowid DESC LIMIT 40`)
    .bind(c.get('uid')).all<{
      conversationId: string; role: 'user' | 'assistant'; content: string; modality: string;
      suggestedPrayer: string | null; detectedEmotion: string | null; citationsJson: string;
    }>();
  const conversationId = results[0]?.conversationId ?? null;
  const messages = results.reverse().map(({ conversationId: _id, citationsJson, ...message }) =>
    ({ ...message, citations: JSON.parse(citationsJson) as unknown }));
  return c.json({ conversationId, messages });
});

app.post('/v1/chat', async c => {
  const p = await body(c, chat);
  if (c.req.header('accept') === 'text/event-stream') {
    return streamChat(c, progress => respond(c, p, p.message, progress));
  }
  return c.json(await respond(c, p, p.message));
});

app.delete('/v1/chat/history', async c => {
  const { DB } = c.env;
  const uid = c.get('uid');
  await DB.batch([
    DB.prepare('UPDATE users SET chat_epoch=chat_epoch+1 WHERE id=?').bind(uid),
    DB.prepare('DELETE FROM conversations WHERE user_id=?').bind(uid),
    DB.prepare('DELETE FROM memories WHERE user_id=?').bind(uid),
    DB.prepare("DELETE FROM reply_reports WHERE user_id=? AND source='chat'").bind(uid),
  ]);
  return c.body(null, 204);
});

app.post('/v1/feedback/report', async c => {
  const report = await body(c, replyReport);
  const { DB } = c.env;
  const uid = c.get('uid');
  if (report.conversationId && !await DB.prepare('SELECT 1 FROM conversations WHERE id=? AND user_id=?')
    .bind(report.conversationId, uid).first()) throw new HTTPException(404, { message: 'Conversation not found' });

  const reportId = crypto.randomUUID();
  const [, write] = await DB.batch([
    ensureUser(DB, uid),
    DB.prepare(`INSERT INTO reply_reports (id,user_id,source,reason,reply,citations_json,note,conversation_id)
      SELECT ?,?,?,?,?,?,?,? WHERE (SELECT count(*) FROM reply_reports
        WHERE user_id=? AND created_at >= datetime('now','-1 day')) < 10`)
      .bind(reportId, uid, report.source, report.reason, report.reply, JSON.stringify(report.citations),
        report.note ?? null, report.conversationId ?? null, uid),
  ]);
  if (!write.success) throw new Error('Report write failed');
  if (write.meta.changes === 0) throw new HTTPException(429, { message: 'Report limit reached' });
  return c.json({ reportId }, 201);
});

const voiceMemory = '/v1/live-call/continuity';
const voiceMemoryTtl = 30 * 24 * 60 * 60 * 1000;
const exchange = z.object({ user: text(400), reply: text(600) }).strict();
const continuityRequest = z.object({
  continuity: z.object({ resumeId: z.string().uuid().optional(), capture: z.boolean().optional() }).strict(),
}).strict();

function requireLiveCallPilot(c: Ctx) {
  const { LIVE_CALL_MODEL, LIVE_CALL_TEST_UID } = c.env;
  if (!LIVE_CALL_MODEL || !LIVE_CALL_TEST_UID || c.get('uid') !== LIVE_CALL_TEST_UID)
    throw new HTTPException(404, { message: 'Live Call unavailable' });
  return LIVE_CALL_MODEL;
}
app.use(voiceMemory, async (c, next) => { requireLiveCallPilot(c); await next(); });
app.use(voiceMemory + '/*', async (c, next) => { requireLiveCallPilot(c); await next(); });

app.put(voiceMemory + '/consent', async c => {
  const { enabled } = await body(c, z.object({ enabled: z.boolean() }).strict());
  const { DB } = c.env;
  const uid = c.get('uid');
  if (enabled) {
    await DB.batch([ensureUser(DB, uid), DB.prepare(
      'INSERT INTO voice_continuity(user_id) VALUES (?) ON CONFLICT(user_id) DO NOTHING',
    ).bind(uid)]);
  } else {
    await DB.prepare('DELETE FROM voice_continuity WHERE user_id=?').bind(uid).run();
  }
  return c.body(null, 204);
});

app.get(voiceMemory + '/latest', async c => {
  const offer = await c.env.DB.prepare(`UPDATE voice_continuity
    SET resume_id=coalesce(resume_id, ?)
    WHERE user_id=? AND updated_at>? RETURNING resume_id, updated_at`)
    .bind(crypto.randomUUID(), c.get('uid'), Date.now() - voiceMemoryTtl)
    .first<{ resume_id: string; updated_at: number }>();
  return c.json(offer ? {
    available: true, resumeId: offer.resume_id, updatedAt: new Date(offer.updated_at).toISOString(),
  } : { available: false });
});

app.delete(voiceMemory, async c => {
  await c.env.DB.prepare('DELETE FROM voice_continuity WHERE user_id=?').bind(c.get('uid')).run();
  return c.body(null, 204);
});

app.post(voiceMemory + '/exclude', async c => {
  await c.env.DB.prepare(`UPDATE voice_continuity
    SET capture_id=NULL, resume_id=NULL, exchange_json=NULL, updated_at=NULL WHERE user_id=?`)
    .bind(c.get('uid')).run();
  return c.body(null, 204);
});

app.put(voiceMemory + '/latest', async c => {
  const snapshot = await body(c, z.object({ captureId: z.string().uuid(), exchange }).strict());
  const result = await c.env.DB.prepare(`UPDATE voice_continuity
    SET capture_id=NULL, resume_id=NULL, exchange_json=?, updated_at=?
    WHERE user_id=? AND capture_id=?`)
    .bind(JSON.stringify(snapshot.exchange), Date.now(), c.get('uid'), snapshot.captureId).run();
  if (!result.meta.changes) throw new HTTPException(409, { message: 'Call cannot be saved' });
  return c.body(null, 204);
});

app.post('/v1/live-call/session', async c => {
  const { GEMINI_API_KEY, LIVE_CALL_MANUAL_ACTIVITY, DB } = c.env;
  const LIVE_CALL_MODEL = requireLiveCallPilot(c);
  if (!GEMINI_API_KEY || !/^gemini-[\w.-]+$/.test(LIVE_CALL_MODEL))
    throw new HTTPException(503, { message: 'Live Call unavailable' });
  const manualActivity = LIVE_CALL_MANUAL_ACTIVITY === 'true' && c.req.query('activityDetection') === 'manual';
  const voices = c.req.queries('voice');
  const voice = liveCallVoice.safeParse(voices?.[0]);
  if ((voices?.length ?? 0) > 1 || !voice.success)
    throw new HTTPException(400, { message: 'Unsupported Live Call voice' });
  const options = (await c.req.text()).trim() ? (await body(c, continuityRequest)).continuity : undefined;
  const uid = c.get('uid');
  const previous = options?.resumeId ? await DB.prepare(`UPDATE voice_continuity SET resume_id=NULL
    WHERE user_id=? AND resume_id=? AND updated_at>? RETURNING exchange_json`)
    .bind(uid, options.resumeId, Date.now() - voiceMemoryTtl).first<{ exchange_json: string }>() : null;
  const session = await createLiveCallSession(
    GEMINI_API_KEY, LIVE_CALL_MODEL, c.req.raw.signal, manualActivity, voice.data, previous?.exchange_json,
  );
  const captureId = options?.capture ? await DB.prepare(
    'UPDATE voice_continuity SET capture_id=? WHERE user_id=? RETURNING capture_id',
  ).bind(crypto.randomUUID(), uid).first<string>('capture_id') : null;
  return c.json({ ...session, ...(captureId ? { captureId } : {}) });
});

type ChatProgress = { signal: AbortSignal; generating: () => void };

// Client-facing refusal copy stays in the app, keyed by this closed code set. `status` is kept for
// older clients that map on HTTP semantics only. Codes distinguish the app's own daily-quota 429
// (`quota_exceeded`) from an upstream provider rate limit (`upstream_429`) on purpose.
function streamErrorBody(error: unknown) {
  if (error instanceof HTTPException) {
    const code = error.status === 429 ? 'quota_exceeded' : error.status === 404 ? 'conversation_not_found'
      : error.status === 422 ? 'unintelligible' : 'http_' + error.status;
    return { status: error.status, code };
  }
  return { status: 503, code: failureReason(error) };
}

function streamChat(c: Ctx, run: (progress: ChatProgress) => ReturnType<typeof respond>) {
  const cancelled = new AbortController();
  const signal = AbortSignal.any([c.req.raw.signal, cancelled.signal]);
  const encoder = new TextEncoder();
  const stream = new ReadableStream<Uint8Array>({
    start(controller) {
      function emit(event: string, data: unknown) {
        if (signal.aborted) return;
        // A consumer that has already gone away makes enqueue throw; the turn still finishes below so
        // the refund/history decision is never skipped by a closed stream.
        try { controller.enqueue(encoder.encode(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`)); }
        catch { /* stream already closed */ }
      }
      emit('status', { stage: 'preparing' });
      // Poll the connection while the provider is quiet so workerd can notice a lost client.
      const heartbeat = setInterval(() => {
        if (!signal.aborted && (controller.desiredSize ?? 0) > 0) {
          try { controller.enqueue(encoder.encode(': keep-alive\n\n')); }
          catch { clearInterval(heartbeat); }
        }
      }, 1000);
      c.executionCtx.waitUntil((async () => {
        try {
          const result = await run({ signal, generating: () => emit('status', { stage: 'generating' }) });
          // `streamMode: buffered` is the honest delivery label: the guards and citation cards need the
          // complete reply, so this event carries the whole validated response and no token deltas.
          emit('complete', { ...result, streamMode: 'buffered' });
        } catch (err) {
          if (signal.aborted) {
            // Cancelled or disconnected: respond's refund already ran, and nothing is stored.
            console.warn(JSON.stringify({ event: 'stream_client_closed', ...failureLog(err), reason: 'client_disconnected' }));
            return;
          }
          console.error(JSON.stringify({ event: 'request_failed', ...failureLog(err) }));
          emit('error', streamErrorBody(err));
        } finally {
          clearInterval(heartbeat);
          if (!cancelled.signal.aborted) controller.close();
        }
      })());
    },
    cancel() { cancelled.abort(); },
  });
  c.header('Cache-Control', 'no-store, no-transform');
  c.header('Content-Type', 'text/event-stream; charset=utf-8');
  return c.body(stream);
}

// Confirms a user-approved reference against the local BSB source. No quota, no provider call, and
// no retained text: an extra media turn is never charged for confirmation.
const scriptureQuery = z.object({ reference: text(120) }).strict();
app.post('/v1/scripture/resolve', async c => {
  const p = await body(c, scriptureQuery);
  return c.json(resolvePassage(p.reference));
});

const mediaFields = chat.pick({ conversationId: true, language: true });
const visionFields = mediaFields.extend({ prompt: text(1000).optional() });
type Modality = 'voice' | 'vision';
type Upload = { file: File; mimeType: string; modality: Modality; prompt?: string };

async function mediaForm<T extends z.ZodTypeAny>(c: Ctx, field: 'audio' | 'image', maxBytes: number, schema: T) {
  if (!/^multipart\/form-data\s*;/i.test(c.req.header('content-type') ?? ''))
    throw new HTTPException(415, { message: 'Use multipart/form-data' });
  const form = await c.req.formData().catch(() => null);
  const file = form?.get(field);
  if (!(file instanceof File) || !form || file.size === 0 || form.getAll(field).length !== 1)
    throw new HTTPException(400, { message: 'Provide one ' + field + ' file' });
  if (file.size > maxBytes) throw new HTTPException(413, { message: 'Body too large' });
  const metadata = [...form.entries()].filter(([key]) => key !== field);
  const fields = schema.safeParse(Object.fromEntries(metadata));
  if (!fields.success || metadata.length !== new Set(metadata.map(([key]) => key)).size)
    throw new HTTPException(400, { message: 'Invalid upload fields' });
  return { file, fields: fields.data as z.output<T> };
}

app.post('/v1/voice', async c => {
  const { file, fields } = await mediaForm(c, 'audio', maxVoiceBytes, mediaFields);
  const prefix = new TextDecoder().decode(await file.slice(0, 12).arrayBuffer());
  let mimeType: string;
  if (/\.ogg$/i.test(file.name) && prefix.startsWith('OggS')) mimeType = 'audio/ogg';
  else if (/\.m4a$/i.test(file.name) && prefix.slice(4, 8) === 'ftyp') mimeType = 'audio/mp4';
  else throw new HTTPException(415, { message: 'Upload an M4A or Ogg audio file' });
  return c.json(await respond(c, fields, { file, mimeType, modality: 'voice' }));
});

app.post('/v1/vision', async c => {
  const { file, fields } = await mediaForm(c, 'image', maxVisionBytes, visionFields);
  const prefix = new Uint8Array(await file.slice(0, 12).arrayBuffer());
  let mimeType: string;
  if (prefix[0] === 0xff && prefix[1] === 0xd8 && prefix[2] === 0xff) mimeType = 'image/jpeg';
  else if (String.fromCharCode(...prefix.slice(0, 4)) === 'RIFF' &&
    String.fromCharCode(...prefix.slice(8, 12)) === 'WEBP') mimeType = 'image/webp';
  else throw new HTTPException(415, { message: 'Upload a JPEG or WebP image' });
  return c.json(await respond(c, { ...fields, includePrayer: false }, {
    file, mimeType, modality: 'vision', prompt: fields.prompt ?? 'Explain this Bible page or study note in plain language.',
  }));
});

async function respond(c: Ctx, p: Omit<z.infer<typeof chat>, 'message'>, input: string | Upload, progress?: ChatProgress) {
  const signal = progress?.signal;
  signal?.throwIfAborted();
  const modality = typeof input === 'string' ? 'text' : input.modality;
  const isMedia = modality !== 'text';
  const column = isMedia ? 'media_count' : 'text_count';
  const env = c.env, db = env.DB, uid = c.get('uid');
  const day = new Date().toISOString().slice(0, 10);
  const maxText = dailyLimit(env.FREE_DAILY_TEXT_LIMIT), maxMedia = dailyLimit(env.FREE_DAILY_MEDIA_LIMIT);
  const id = p.conversationId ?? crypto.randomUUID();
  const [, userRows] = await db.batch<User>([ensureUser(db, uid), db.prepare(`SELECT preferred_language AS language,
    denomination, preferred_translation AS translation, ${proSql} AS pro, chat_epoch FROM users WHERE id=?`).bind(uid)]);
  const user = userRows.results[0];
  const lang = p.language ?? user.language;
  const emergency = typeof input === 'string' ? crisisReply(input, lang) : null;
  const usage = (row: Usage) => ({ remainingText: user.pro ? null : Math.max(0, maxText-row.text_count),
    remainingMedia: user.pro ? null : Math.max(0, maxMedia-row.media_count), isPro: !!user.pro });
  const recentSafetyTurn = typeof input === 'string' && !emergency && p.conversationId && crisisFollowUp.test(input)
    ? await db.prepare("SELECT id FROM conversations WHERE id=? AND user_id=? AND safety_until > datetime('now')")
      .bind(id, uid).first()
    : null;
  if (emergency || recentSafetyTurn) {
    let responseId = id;
    if (emergency) {
      const mark = (conversationId: string) => db.prepare(`INSERT INTO conversations(id,user_id,safety_until)
        SELECT ?1,id,datetime('now','+10 minutes') FROM users WHERE id=?2 AND chat_epoch=?3
        ON CONFLICT(id) DO UPDATE SET safety_until=excluded.safety_until WHERE conversations.user_id=excluded.user_id RETURNING id`)
        .bind(conversationId, uid, user.chat_epoch).first();
      if (!await mark(id)) {
        responseId = crypto.randomUUID();
        await mark(responseId);
      }
    }
    const counts = await db.prepare('SELECT text_count,media_count FROM daily_usage WHERE user_id=? AND usage_date=?')
      .bind(uid, day).first<Usage>();
    return { ...(emergency ?? safetyReply(lang)), conversationId: responseId, audioUrl: null, usage: usage(counts ?? zeroUsage) };
  }

  // SQLite evaluates the limit and the increment in one write, including the first turn of the day.
  signal?.throwIfAborted();
  const counts = await db.prepare(`INSERT INTO daily_usage(user_id,usage_date,${column})
    SELECT ?1,?2,1 WHERE ?3 OR ?4>0 ON CONFLICT(user_id,usage_date) DO UPDATE SET ${column}=${column}+1
    WHERE ?3 OR ${column}<?4 RETURNING text_count,media_count`)
    .bind(uid, day, user.pro, isMedia ? maxMedia : maxText).first<Usage>();
  if (!counts) {
    if (!progress) c.header('Retry-After', String(Math.ceil((Date.parse(day+'T00:00:00Z') + 86_400_000 - Date.now()) / 1000)));
    throw new HTTPException(429, { message: isMedia ? 'Daily media limit reached' : 'Daily text limit reached' });
  }
  const refund = db.prepare(`UPDATE daily_usage SET ${column}=${column}-1 WHERE user_id=? AND usage_date=? AND ${column}>0
    RETURNING text_count,media_count`).bind(uid, day);
  const markSafety = db.prepare(`UPDATE conversations SET safety_until=datetime('now','+10 minutes') WHERE id=?1 AND user_id=?2
    AND EXISTS(SELECT 1 FROM users WHERE id=?2 AND chat_epoch=?3)`).bind(id, uid, user.chat_epoch);
  try {
    signal?.throwIfAborted();
    const owned = await db.prepare(`INSERT INTO conversations(id,user_id)
      SELECT ?1,id FROM users WHERE id=?2 AND chat_epoch=?3
      ON CONFLICT(id) DO UPDATE SET safety_until=CASE WHEN safety_until > datetime('now') THEN safety_until END
      WHERE conversations.user_id=excluded.user_id RETURNING id,safety_until`)
      .bind(id, uid, user.chat_epoch).first<{ id: string; safety_until: string | null }>();
    if (!owned) throw new HTTPException(404, { message: 'Conversation not found' });
    const voice = typeof input !== 'string' && input.modality === 'voice'
      ? await transcribeVoice(env, input.file, input.mimeType) : null;
    const study = typeof input !== 'string' && input.modality === 'vision'
      ? await readStudyImage(env, input.file, input.mimeType) : null;
    const photoText = study?.extractedText;
    if (voice?.transcript === '') throw new HTTPException(422, { message: 'No intelligible speech detected' });
    if (photoText === '') throw new HTTPException(422, { message: 'No readable text detected' });
    const message = typeof input === 'string' ? input : voice?.transcript ?? input.prompt ?? '';
    const speechCrisis = voice ? crisisReply(message, lang) : null;
    if (speechCrisis) {
      const [, released] = await db.batch<Usage>([markSafety, refund]);
      return { conversationId: id, ...speechCrisis, transcript: message, audioUrl: null, usage: usage(released.results[0] ?? zeroUsage) };
    }
    const mood = voice?.mood ?? p.mood;
    const reviewed = typeof input === 'string' && p.suggestion && !owned.safety_until
      ? reviewedSuggestion(p.suggestion.id, p.suggestion.catalogVersion, message, lang, user.translation) : undefined;
    const result = reviewed ?? await (async () => {
      const [history, retrievedPassages, notes] = await Promise.all([
        db.prepare(`SELECT role, content FROM messages WHERE conversation_id=? AND user_id=?
          AND created_at >= ${chatRetentionCutoff}
          ORDER BY created_at DESC, rowid DESC LIMIT 8`).bind(id, uid).all<{role:'user'|'assistant'; content:string}>(),
        retrievePassages(env, photoText === undefined ? message : photoText + '\n' + message, mood, signal),
        typeof input === 'string' ? db.prepare(`SELECT content FROM noah_notes WHERE user_id=?1
          AND EXISTS (SELECT 1 FROM users WHERE id=?1 AND notes_enabled=1)
          AND NOT EXISTS (SELECT 1 FROM conversations WHERE id=?2 AND user_id=?1 AND safety_until > datetime('now'))
          ORDER BY rowid DESC LIMIT 30`).bind(uid, id).all<{content: string}>() : {results: []},
      ]);
      signal?.throwIfAborted();
      const passages = !retrievedPassages.length && photoText === undefined ? localScripturePassages(message) : retrievedPassages;
      // shortcut: shared keywords rank notes until relevance tests justify semantic retrieval.
      const keywords = (value: string) => new Set(value.toLowerCase().match(/[\p{L}\p{N}]{4,}/gu) ?? []);
      const currentWords = keywords(message);
      const memories = notes.results.filter(note => [...keywords(note.content)].some(word =>
        currentWords.has(word) && !['please', 'about', 'would', 'could', 'should', 'remember', 'with', 'that', 'this', 'what', 'have'].includes(word)))
        .slice(0, 3).map(note => note.content);
      // The deep-escalation retry reports `generating` again: it is a second, longer model call.
      return generateReply(env, { message, language: lang, denomination: user.denomination,
        preferredTranslation: user.translation, mood, photoText, includePrayer: p.includePrayer,
        history: history.results.reverse(), memories, prayers: [], passages },
        { voice: modality === 'voice', signal,
          // `generating` is emitted per model call, so a deep-escalation retry reports progress again.
          // `validating` is deliberately not forwarded: the whole-reply guards take no measurable time.
          onStage: stage => { if (stage !== 'validating') progress?.generating(); } });
    })();
    signal?.throwIfAborted();
    if (result.crisis) {
      const [, released] = await db.batch<Usage>([markSafety, refund]);
      return { conversationId: id, ...result, ...(voice ? { transcript: message } : {}), audioUrl: null,
        usage: usage(released.results[0] ?? zeroUsage) };
    }
    // A reply already generating when history is deleted must not restore either turn.
    const [written] = await db.batch([
      db.prepare(`WITH turns(id,role,content,suggested_prayer,detected_emotion,citations_json) AS (
        VALUES (?1,'user',?4,NULL,NULL,NULL),(?5,'assistant',?6,?7,?8,?9))
        INSERT INTO messages(id,conversation_id,user_id,role,content,suggested_prayer,detected_emotion,citations_json,modality)
        SELECT turns.id,?2,?3,role,content,suggested_prayer,detected_emotion,citations_json,?10 FROM turns
        WHERE EXISTS (SELECT 1 FROM users WHERE id=?3 AND chat_epoch=?11) RETURNING id`)
        .bind(crypto.randomUUID(), id, uid, message, crypto.randomUUID(), result.reply, result.suggestedPrayer,
          result.detectedEmotion, JSON.stringify(result.citations), modality, user.chat_epoch),
      db.prepare(`UPDATE conversations SET updated_at=datetime('now') WHERE id=?1 AND user_id=?2
        AND EXISTS (SELECT 1 FROM users WHERE id=?2 AND chat_epoch=?3)`).bind(id, uid, user.chat_epoch),
    ]);
    if (!written.results.length) throw new HTTPException(409, { message: 'Chat history was deleted' });
    return { conversationId: id, ...result, ...(voice ? { transcript: message } : {}),
      ...(photoText === undefined ? {} : { extractedText: photoText,
        passageCandidates: passageCandidates(photoText, study?.suggestedReference) }),
      audioUrl: null, usage: usage(counts) };
  } catch (err) {
    await refund.run();
    throw err;
  }
}

export default {
  fetch: app.fetch,
  async scheduled(_event: ScheduledController, { DB }: Env) {
    await DB.batch([
      DB.prepare(`DELETE FROM messages WHERE rowid IN (
        SELECT rowid FROM messages WHERE created_at < ${chatRetentionCutoff} ORDER BY created_at LIMIT 1000)`),
      DB.prepare(`DELETE FROM conversations WHERE rowid IN (
        SELECT rowid FROM conversations WHERE updated_at < ${chatRetentionCutoff} ORDER BY updated_at LIMIT 250)`),
      DB.prepare(`DELETE FROM memories WHERE rowid IN (
        SELECT rowid FROM memories WHERE created_at < datetime('now','-90 days') ORDER BY created_at LIMIT 1000)`),
      DB.prepare(`DELETE FROM reply_reports WHERE rowid IN (
        SELECT rowid FROM reply_reports WHERE created_at < datetime('now','-30 days') ORDER BY created_at LIMIT 1000)`),
      DB.prepare("UPDATE conversations SET safety_until=NULL WHERE safety_until <= datetime('now')"),
      DB.prepare(`UPDATE voice_continuity SET exchange_json=NULL, resume_id=NULL, updated_at=NULL
        WHERE updated_at<=?`).bind(Date.now() - voiceMemoryTtl),
    ]);
  },
};
