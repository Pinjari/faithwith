import type { Hono, Context } from 'hono';
import { HTTPException } from 'hono/http-exception';
import { z } from 'zod';
import type { AppEnv } from './index';
import {
  annotation, bookId, byteRange, chapterNumber, epoch, ftsMatch, location,
  neighbors, parseReference, searchQuery, verseNumber, versionId, type BibleBook,
} from './services/bible';
import { oldTestamentBooks } from './services/bibleCanon';
import { biblePlans } from './services/biblePlans';

type Ctx = Context<AppEnv>;
type ReadBody = <T extends z.ZodTypeAny>(c: Ctx, schema: T) => Promise<z.output<T>>;
type EnsureUser = (db: D1Database, uid: string) => D1PreparedStatement;
type ApiFailure = (status: 403 | 404 | 409 | 429, code: string, message?: string, headers?: Record<string, string>) => never;

type Version = {
  id: string; abbreviation: string; name: string; language: string; direction: string; edition: string;
  license_kind: string; license_attribution: string; license_url: string | null;
  offline_allowed: number; bundle_key: string | null; bundle_bytes: number | null; bundle_sha256: string | null;
};
type BookRow = Omit<BibleBook, 'aliases'> & { versionId: string; aliasesJson: string };
const bookFields = 'version_id AS versionId, book_id AS id, name, short_name AS shortName, testament, chapters, aliases_json AS aliasesJson';
const shapeBook = ({ versionId: _, aliasesJson, ...book }: BookRow): BibleBook =>
  ({ ...book, aliases: JSON.parse(aliasesJson) });

async function getBooks(db: D1Database, version: string) {
  const { results } = await db.prepare(`SELECT ${bookFields} FROM bible_books WHERE version_id=? ORDER BY sort_order`)
    .bind(version).all<BookRow>();
  return results.map(shapeBook);
}

function query<T extends z.ZodTypeAny>(schema: T, value: unknown): z.output<T> {
  const parsed = schema.safeParse(value);
  if (!parsed.success) throw new HTTPException(400, { message: 'Invalid query parameters' });
  return parsed.data;
}

type AnnotationRow = Omit<z.output<typeof annotation>, 'deleted'> & { deleted: number; serverUpdatedAt: number };
const annotationFields = `a.id, a.kind, a.book_id AS book, a.chapter, a.verse_start AS verseStart,
  a.verse_end AS verseEnd, a.version_id AS versionId, a.color, a.note, a.updated_at AS updatedAt,
  a.deleted, a.server_updated_at AS serverUpdatedAt`;
function annotationPayload(rows: AnnotationRow[], since: number) {
  return {
    items: rows.map(({ serverUpdatedAt: _, deleted, ...item }) => ({ ...item, deleted: Boolean(deleted) })),
    serverTime: rows.reduce((time, row) => Math.max(time, row.serverUpdatedAt), since),
  };
}

// Work out the live-row delta from winning writes only, in the same D1 transaction as the upsert.
const annotationChanges = `WITH incoming AS (
  SELECT value AS item FROM json_each(?1)
  UNION ALL SELECT value FROM json_each(?2)
  UNION ALL SELECT value FROM json_each(?3)
), changes AS (
  SELECT item, COALESCE(1 - a.deleted, 0) AS was_live
  FROM incoming LEFT JOIN bible_annotations a ON a.id=item->>'id'
  WHERE a.id IS NULL OR (a.user_id=?4 AND a.updated_at < (item->>'updatedAt'))
), allowed AS (
  SELECT (SELECT count(*) FROM bible_annotations WHERE user_id=?4 AND deleted=0)
    + COALESCE(sum(1 - (item->>'deleted') - was_live), 0) <= 5000 AS ok FROM changes
)`;

const stateSchema = z.object({
  lastRead: location.extend({ verse: verseNumber }).nullable(),
  settings: z.record(z.unknown()).nullable(),
}).strict();

const progressSchema = z.object({
  startedOn: z.string().date(),
  completedDays: z.array(z.number().int().min(1)).max(365),
}).strict();

const versionParam = ':versionId{[A-Z0-9-]{2,16}}';
const chapterPath = `/${versionParam}/:bookId{[1-3A-Z]{3}}/:chapter{[0-9]{1,3}}`;
const path = '/v1/bible';

export function registerBibleRoutes(app: Hono<AppEnv>, body: ReadBody, ensureUser: EnsureUser, fail: ApiFailure) {
  const missing = () => fail(404, 'bible_not_found');
  async function rateLimit(c: Ctx, limiter?: RateLimit) {
    if (limiter && !(await limiter.limit({ key: c.get('uid') })).success)
      fail(429, 'bible_rate_limited', 'Please slow down a little.', { 'Retry-After': '60' });
  }

  app.get(path + '/versions', async c => {
    await rateLimit(c, c.env.BIBLE_READ_LIMITER);
    const { DB } = c.env;
    const [versions, books] = await DB.batch<Version | BookRow>([
      DB.prepare('SELECT * FROM bible_versions WHERE enabled=1 ORDER BY sort_order, id'),
      DB.prepare(`SELECT ${bookFields} FROM bible_books WHERE version_id IN
        (SELECT id FROM bible_versions WHERE enabled=1) ORDER BY sort_order`),
    ]);
    const defaults = new Map<string, string>();
    const items = (versions.results as Version[]).map(v => {
      if (!defaults.has(v.language) || v.id === 'BSB') defaults.set(v.language, v.id);
      return {
        id: v.id, abbreviation: v.abbreviation, name: v.name, language: v.language,
        direction: v.direction, edition: v.edition,
        license: { kind: v.license_kind, attribution: v.license_attribution, url: v.license_url },
        offline: { allowed: Boolean(v.offline_allowed), bytes: v.bundle_bytes, sha256: v.bundle_sha256 },
        books: (books.results as BookRow[]).filter(b => b.versionId === v.id).map(shapeBook),
      };
    });
    return c.json({
      defaultVersionId: items.find(v => v.id === 'BSB')?.id ?? items[0]?.id ?? null,
      defaultsByLanguage: Object.fromEntries(defaults),
      versions: items,
    });
  });

  app.get(path + '/search', async c => {
    await rateLimit(c, c.env.BIBLE_SEARCH_LIMITER);
    const { version, q, scope, limit, cursor } = query(searchQuery, c.req.query());
    const { DB } = c.env;
    const active = await DB.prepare('SELECT edition FROM bible_versions WHERE id=? AND enabled=1').bind(version).first('edition');
    if (!active) return missing();
    const books = await getBooks(DB, version);
    const parsed = parseReference(q, books);
    const reference = parsed && await DB.prepare(`SELECT 1 FROM bible_chapters
      WHERE version_id=? AND book_id=? AND chapter=? AND edition=?`)
      .bind(version, parsed.book, parsed.chapter, active).first() ? parsed : null;
    const match = ftsMatch(q);
    if (!match) return c.json({ query: q, reference, results: [], nextCursor: null });
    const values: (string | number)[] = [match, version];
    let filter = '';
    if (scope === 'ot' || scope === 'nt') {
      filter = scope === 'ot' ? 'AND book_order <= ?' : 'AND book_order > ?';
      values.push(oldTestamentBooks);
    } else if (scope.startsWith('book:')) {
      filter = 'AND book_id=?';
      values.push(scope.slice(5));
    }
    const { results } = await DB.prepare(`SELECT book_id AS book, chapter, verse, text,
      snippet(bible_fts, 0, '[', ']', '…', 16) AS snippet FROM bible_fts
      WHERE bible_fts MATCH ? AND version_id=? ${filter}
      ORDER BY bm25(bible_fts), book_order, chapter, verse LIMIT ? OFFSET ?`)
      .bind(...values, limit + 1, cursor).all();
    const next = cursor + limit;
    return c.json({ query: q, reference, results: results.slice(0, limit),
      nextCursor: results.length > limit && next <= 500 ? String(next) : null });
  });

  app.get(path + '/annotations', async c => {
    const since = query(z.string().regex(/^\d{1,16}$/).transform(Number).pipe(epoch), c.req.query('since') ?? '0');
    const { results } = await c.env.DB.prepare(`SELECT ${annotationFields} FROM bible_annotations a
      WHERE user_id=? AND server_updated_at>? ORDER BY server_updated_at, id`)
      .bind(c.get('uid'), since).all<AnnotationRow>();
    return c.json(annotationPayload(results, since));
  });

  app.post(path + '/annotations/sync', async c => {
    const { items } = await body(c, z.object({ items: z.array(annotation).max(200) }).strict());
    const latest = new Map<string, typeof items[number]>();
    for (const item of items) {
      const prior = latest.get(item.id);
      if (!prior || item.updatedAt > prior.updatedAt) latest.set(item.id, item);
    }
    const entries = [...latest.values()];
    const chunks = [entries.slice(0, 70), entries.slice(70, 140), entries.slice(140)].map(part => JSON.stringify(part));
    const uid = c.get('uid');
    const { DB } = c.env;
    const [, cap, , rows, watermark] = await DB.batch([
      ensureUser(DB, uid),
      DB.prepare(annotationChanges + ' SELECT ok FROM allowed').bind(...chunks, uid),
      DB.prepare(annotationChanges + `
        INSERT INTO bible_annotations (id, user_id, kind, book_id, chapter, verse_start, verse_end,
          version_id, color, note, updated_at, deleted, server_updated_at)
        SELECT item->>'id', ?4, item->>'kind', item->>'book', item->>'chapter', item->>'verseStart',
          item->>'verseEnd', item->>'versionId', item->>'color', item->>'note', item->>'updatedAt', item->>'deleted',
          max(?5, COALESCE((SELECT max(server_updated_at) FROM bible_annotations WHERE user_id=?4), 0) + 1)
        FROM changes WHERE (SELECT ok FROM allowed)
        ON CONFLICT(id) DO UPDATE SET kind=excluded.kind, book_id=excluded.book_id, chapter=excluded.chapter,
          verse_start=excluded.verse_start, verse_end=excluded.verse_end, version_id=excluded.version_id,
          color=excluded.color, note=excluded.note, updated_at=excluded.updated_at, deleted=excluded.deleted,
          server_updated_at=excluded.server_updated_at`).bind(...chunks, uid, Date.now()),
      DB.prepare(`SELECT ${annotationFields} FROM json_each(?) j JOIN bible_annotations a ON a.id=j.value
        WHERE a.user_id=?`).bind(JSON.stringify([...latest.keys()]), uid),
      DB.prepare('SELECT max(server_updated_at) AS time FROM bible_annotations WHERE user_id=?').bind(uid),
    ]);
    if (!(cap.results[0] as { ok: number }).ok) return fail(409, 'bible_annotation_limit');
    return c.json(annotationPayload(rows.results as AnnotationRow[], (watermark.results[0] as { time: number | null }).time ?? 0));
  });

  app.get(path + '/state', async c => {
    const uid = c.get('uid');
    const { DB } = c.env;
    const [state, history] = await DB.batch([
      DB.prepare('SELECT last_read_json, settings_json FROM bible_reading_state WHERE user_id=?').bind(uid),
      DB.prepare(`SELECT version_id AS versionId, book_id AS book, chapter, read_at AS readAt
        FROM bible_history WHERE user_id=? ORDER BY read_at DESC LIMIT 50`).bind(uid),
    ]);
    const row = state.results[0] as { last_read_json: string | null; settings_json: string | null } | undefined;
    return c.json({
      lastRead: row?.last_read_json ? JSON.parse(row.last_read_json) : null,
      settings: row?.settings_json ? JSON.parse(row.settings_json) : null,
      history: history.results,
    });
  });

  app.put(path + '/state', async c => {
    const { lastRead, settings } = await body(c, stateSchema);
    const json = settings === null ? null : JSON.stringify(settings);
    if (json !== null && new TextEncoder().encode(json).length > 4096)
      throw new HTTPException(400, { message: 'Invalid request body' });
    const { DB } = c.env;
    const uid = c.get('uid');
    await DB.batch([
      ensureUser(DB, uid),
      DB.prepare(`INSERT INTO bible_reading_state (user_id, last_read_json, settings_json, updated_at)
        VALUES (?,?,?,?) ON CONFLICT(user_id) DO UPDATE SET last_read_json=excluded.last_read_json,
        settings_json=excluded.settings_json, updated_at=excluded.updated_at`)
        .bind(uid, lastRead === null ? null : JSON.stringify(lastRead), json, Date.now()),
    ]);
    return c.body(null, 204);
  });

  app.post(path + '/history', async c => {
    const { versionId: version, book, chapter } = await body(c, location);
    const { DB } = c.env;
    const uid = c.get('uid');
    await DB.batch([
      ensureUser(DB, uid),
      DB.prepare(`INSERT INTO bible_history (user_id, version_id, book_id, chapter, read_at)
        VALUES (?1,?2,?3,?4,max(?5, COALESCE((SELECT max(read_at) FROM bible_history WHERE user_id=?1), 0) + 1))
        ON CONFLICT(user_id, version_id, book_id, chapter) DO UPDATE SET read_at=excluded.read_at`)
        .bind(uid, version, book, chapter, Date.now()),
      DB.prepare(`DELETE FROM bible_history WHERE rowid IN
        (SELECT rowid FROM bible_history WHERE user_id=? ORDER BY read_at DESC LIMIT -1 OFFSET 50)`).bind(uid),
    ]);
    return c.body(null, 204);
  });

  app.get(path + '/plans', c => c.json({ plans: biblePlans }));
  app.get(path + '/plans/progress', async c => {
    const { results } = await c.env.DB.prepare(`SELECT plan_id AS planId, started_on AS startedOn,
      completed_days_json AS daysJson, updated_at AS updatedAt
      FROM bible_plan_progress WHERE user_id=? ORDER BY plan_id`)
      .bind(c.get('uid')).all<{ planId: string; startedOn: string; daysJson: string; updatedAt: number }>();
    return c.json({ progress: results.map(({ daysJson, ...p }) => ({ ...p, completedDays: JSON.parse(daysJson) })) });
  });

  app.put(path + '/plans/:planId/progress', async c => {
    const plan = biblePlans.find(p => p.id === c.req.param('planId'));
    if (!plan) return missing();
    const progress = await body(c, progressSchema.refine(p => p.completedDays.every(day => day <= plan.days) &&
      new Set(p.completedDays).size === p.completedDays.length));
    const { DB } = c.env;
    const uid = c.get('uid');
    await DB.batch([
      ensureUser(DB, uid),
      DB.prepare(`INSERT INTO bible_plan_progress (user_id, plan_id, started_on, completed_days_json, updated_at)
        VALUES (?,?,?,?,?) ON CONFLICT(user_id, plan_id) DO UPDATE SET started_on=excluded.started_on,
        completed_days_json=excluded.completed_days_json, updated_at=excluded.updated_at`)
        .bind(uid, plan.id, progress.startedOn, JSON.stringify(progress.completedDays), Date.now()),
    ]);
    return c.body(null, 204);
  });

  app.delete(path + '/plans/:planId/progress', async c => {
    const plan = biblePlans.find(p => p.id === c.req.param('planId'));
    if (!plan) return missing();
    const { DB } = c.env;
    const uid = c.get('uid');
    await DB.batch([ensureUser(DB, uid),
      DB.prepare('DELETE FROM bible_plan_progress WHERE user_id=? AND plan_id=?').bind(uid, plan.id)]);
    return c.body(null, 204);
  });

  app.get(path + '/' + versionParam + '/download', async c => {
    await rateLimit(c, c.env.BIBLE_READ_LIMITER);
    const { DB, BIBLE_BUCKET } = c.env;
    const uid = c.get('uid');
    const version = c.req.param('versionId');
    const v = await DB.prepare('SELECT * FROM bible_versions WHERE id=? AND enabled=1').bind(version).first<Version>();
    if (!v) return missing();
    if (!v.offline_allowed) return fail(403, 'bible_offline_not_allowed');
    if (!v.bundle_key || !v.bundle_bytes || !v.bundle_sha256) return missing();
    const rangeHeader = c.req.header('Range');
    const range = rangeHeader === undefined ? undefined : byteRange(rangeHeader, v.bundle_bytes);
    if (range === null) {
      c.header('Content-Range', `bytes */${v.bundle_bytes}`);
      throw new HTTPException(416, { message: 'Range not satisfiable' });
    }
    const object = await BIBLE_BUCKET.get(v.bundle_key, range ? { range } : undefined);
    if (!object) return missing();
    if (!range) {
      const now = new Date();
      const configured = Number(c.env.BIBLE_DAILY_DOWNLOADS);
      const cap = Number.isSafeInteger(configured) && configured > 0 ? configured : 6;
      const [, , allowed] = await DB.batch([
        ensureUser(DB, uid),
        DB.prepare(`INSERT INTO bible_downloads (user_id, day, version_id)
          SELECT ?1, ?2, ?3 WHERE (SELECT count(*) FROM bible_downloads
            WHERE user_id=?1 AND day=?2 AND version_id<>?3) < ?4
          ON CONFLICT DO NOTHING`).bind(uid, now.toISOString().slice(0, 10), version, cap),
        DB.prepare('SELECT 1 FROM bible_downloads WHERE user_id=? AND day=? AND version_id=?')
          .bind(uid, now.toISOString().slice(0, 10), version),
      ]);
      if (!allowed.results.length) {
        await object.body.cancel().catch(() => {});
        return fail(429, 'bible_download_limit');
      }
    }
    c.header('Content-Type', 'application/gzip');
    c.header('Content-Length', String(range?.length ?? object.size));
    c.header('ETag', `"${v.bundle_sha256}"`);
    c.header('Accept-Ranges', 'bytes');
    c.header('Cache-Control', 'private, no-store');
    if (range) c.header('Content-Range', `bytes ${range.offset}-${range.offset + range.length - 1}/${v.bundle_bytes}`);
    return c.body(object.body, range ? 206 : 200);
  });

  app.get(path + chapterPath, async (c, next) => {
    await next();
    if (c.res.status === 200 || c.res.status === 304) c.header('Cache-Control', 'private, max-age=604800');
  }, async c => {
    await rateLimit(c, c.env.BIBLE_READ_LIMITER);
    const params = z.object({ versionId, bookId, chapter: z.coerce.number().pipe(chapterNumber) }).safeParse(c.req.param());
    if (!params.success) return missing();
    const { versionId: version, bookId: book, chapter } = params.data;
    const { DB } = c.env;
    const edition = await DB.prepare('SELECT edition FROM bible_versions WHERE id=? AND enabled=1')
      .bind(version).first<string>('edition');
    if (!edition) return missing();
    const books = await getBooks(DB, version);
    if (!books.some(b => b.id === book && b.chapters >= chapter)) return missing();

    const cache = typeof caches === 'undefined' ? undefined : caches.default;
    const key = `https://bible-cache.invalid/${version}/${encodeURIComponent(edition)}/${book}/${chapter}`;
    let json = await cache?.match(key).then(hit => hit?.text()).catch(() => undefined);
    if (!json) {
      json = await DB.prepare(`SELECT json FROM bible_chapters
        WHERE version_id=? AND book_id=? AND chapter=? AND edition=?`)
        .bind(version, book, chapter, edition).first<string>('json') ?? undefined;
      if (!json) return missing();
      if (cache) c.executionCtx.waitUntil(cache.put(key, new Response(json, {
        headers: { 'Cache-Control': 'public, max-age=604800' },
      })).catch(() => {}));
    }
    const etag = `"${edition}"`;
    c.header('ETag', etag);
    if (c.req.header('If-None-Match') === etag) return c.body(null, 304);
    return c.json({ ...JSON.parse(json), ...neighbors(books, book, chapter) });
  });

  app.get(path + '/*', missing);
}
