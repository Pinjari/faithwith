import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { copyFileSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import { gunzipSync } from 'node:zlib';
import app from '../src/index.ts';
import { ftsMatch, parseReference } from '../src/services/bible.ts';
import { canon } from '../src/services/bibleCanon.ts';
import { localCredentials, localD1, localJwk, migrate } from './support/local-worker.mjs';

const project = 'bible-test-project';
const base = '/v1/bible';
const edition = '123456abcdef';
const chapter = { version: 'BSB', edition, book: 'GEN', bookName: 'Genesis', chapter: 1,
  blocks: [{ type: 'paragraph', items: [{ v: 1, text: 'A lantern in a café.' }] }],
  verses: { 1: 'A lantern in a café.' }, attribution: 'Invented sample text.' };

function fixture(t) {
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrate(sqlite);
  t.mock.method(globalThis, 'fetch', async input => {
    assert.equal(new URL(input).hostname, 'www.googleapis.com');
    return Response.json({ keys: [localJwk] }, { headers: { 'cache-control': 'max-age=3600' } });
  });
  const env = { DB: localD1(sqlite), FIREBASE_PROJECT_ID: project, BIBLE_ENABLED: 'true', BIBLE_DAILY_DOWNLOADS: '6' };
  const tokens = new Map();
  function request(method, path, { uid = 'reader', headers = {}, body, auth = true } = {}) {
    if (auth) {
      if (!tokens.has(uid)) tokens.set(uid, localCredentials(uid, project));
      headers = { ...headers, authorization: tokens.get(uid) };
    }
    if (body !== undefined) headers = { ...headers, 'content-type': 'application/json' };
    return app.fetch(new Request('https://api.test' + path, {
      method, headers, body: body === undefined ? undefined : JSON.stringify(body),
    }), env);
  }
  function version(id, { language = 'en', enabled = 1, offline = 1, sort = 100 } = {}) {
    sqlite.prepare(`INSERT INTO bible_versions (id, abbreviation, name, language, edition, license_kind,
      license_attribution, offline_allowed, bundle_key, bundle_bytes, bundle_sha256, enabled, sort_order, updated_at)
      VALUES (?,?,?,?,?, 'cc_by', ?, ?, ?, 10, ?, ?, ?, 1)`)
      .run(id, id, id + ' name', language, edition, 'Invented sample text.', offline, id + '/bundle', '0'.repeat(64), enabled, sort);
  }
  function content() {
    version('BSB');
    const add = sqlite.prepare('INSERT INTO bible_books VALUES (?,?,?,?,?,?,?,?)');
    add.run('BSB', 'GEN', 'Genesis', 'Gen', 'OT', 50, '["gen","ge"]', 1);
    add.run('BSB', 'EXO', 'Exodus', 'Exo', 'OT', 40, '[]', 2);
    add.run('BSB', 'REV', 'Revelation', 'Rev', 'NT', 22, '[]', 66);
    const insert = sqlite.prepare('INSERT INTO bible_chapters VALUES (?,?,?,?,?)');
    for (const [book, bookName, n] of [['GEN', 'Genesis', 1], ['GEN', 'Genesis', 50], ['EXO', 'Exodus', 1], ['REV', 'Revelation', 22]])
      insert.run('BSB', book, n, edition, JSON.stringify({ ...chapter, book, bookName, chapter: n }));
    sqlite.exec(`INSERT INTO bible_fts VALUES ('A lantern in a café.', 'BSB', 'GEN', 1, 1, 1),
      ('A lantern at noon.', 'BSB', 'EXO', 1, 1, 2),
      ('A lantern at midnight.', 'BSB', 'REV', 22, 1, 66),
      ('A lantern elsewhere.', 'WEB', 'GEN', 1, 1, 1)`);
  }
  return { sqlite, env, request, version, content };
}

test('all Bible endpoints require auth and return the gated response when disabled', async t => {
  const { env, request } = fixture(t);
  const routes = [
    ['GET', '/versions'], ['GET', '/search'], ['GET', '/BSB/GEN/1'], ['GET', '/BSB/download'],
    ['GET', '/annotations'], ['POST', '/annotations/sync'], ['GET', '/state'], ['PUT', '/state'],
    ['POST', '/history'], ['GET', '/plans'], ['GET', '/plans/progress'],
    ['PUT', '/plans/john-21/progress'], ['DELETE', '/plans/john-21/progress'],
  ];
  for (const [method, path] of routes) {
    assert.equal((await request(method, base + path, { auth: false })).status, 401, method + path);
    env.BIBLE_ENABLED = 'false';
    const response = await request(method, base + path);
    assert.equal(response.status, 404, method + path);
    assert.deepEqual(await response.json(), { error: 'Not found' });
    env.BIBLE_ENABLED = 'true';
  }
});

test('version catalog hides disabled entries, shapes metadata and selects enabled defaults', async t => {
  const { content, version, request, sqlite } = fixture(t);
  content();
  version('WEB', { sort: 1 });
  version('LSG', { language: 'fr', enabled: 0 });
  version('RV1909', { language: 'es' });
  const get = async () => (await request('GET', base + '/versions')).json();
  const catalog = await get();
  assert.equal(catalog.defaultVersionId, 'BSB');
  assert.deepEqual(catalog.defaultsByLanguage, { en: 'BSB', es: 'RV1909' });
  assert.deepEqual(catalog.versions.map(v => v.id), ['WEB', 'BSB', 'RV1909']);
  assert.deepEqual(catalog.versions[1].books[0],
    { id: 'GEN', name: 'Genesis', shortName: 'Gen', testament: 'OT', chapters: 50, aliases: ['gen', 'ge'] });
  assert.deepEqual(catalog.versions[1].license, { kind: 'cc_by', attribution: 'Invented sample text.', url: null });
  assert.deepEqual(catalog.versions[1].offline, { allowed: true, bytes: 10, sha256: '0'.repeat(64) });
  sqlite.exec("UPDATE bible_versions SET enabled=0 WHERE id='BSB'");
  assert.equal((await get()).defaultVersionId, 'WEB');
  assert.deepEqual((await get()).defaultsByLanguage, { en: 'WEB', es: 'RV1909' });
  sqlite.exec('UPDATE bible_versions SET enabled=0');
  assert.deepEqual(await get(), { defaultVersionId: null, defaultsByLanguage: {}, versions: [] });
});

test('chapter route navigates book boundaries, validates IDs and applies edition caching headers', async t => {
  const { content, version, request } = fixture(t);
  content();
  version('WEB', { enabled: 0 });
  const get = (path, options) => request('GET', base + path, options);
  const first = await get('/BSB/GEN/1');
  assert.equal(first.status, 200);
  assert.deepEqual(await first.json(), { ...chapter, prev: null, next: { book: 'GEN', chapter: 2 } });
  assert.deepEqual((await (await get('/BSB/GEN/50')).json()).next, { book: 'EXO', chapter: 1 });
  assert.deepEqual((await (await get('/BSB/EXO/1')).json()).prev, { book: 'GEN', chapter: 50 });
  assert.equal((await (await get('/BSB/REV/22')).json()).next, null);
  assert.equal(first.headers.get('etag'), '"' + edition + '"');
  assert.equal(first.headers.get('cache-control'), 'private, max-age=604800');
  const fresh = await get('/BSB/GEN/1', { headers: { 'if-none-match': first.headers.get('etag') } });
  assert.equal(fresh.status, 304);
  assert.equal(fresh.headers.get('cache-control'), 'private, max-age=604800');
  for (const path of ['/BSB/XXX/1', '/BSB/GEN/0', '/BSB/GEN/151', '/BSB/GEN/2', '/WEB/GEN/1', '/BSB/GEN/no']) {
    const missing = await get(path);
    assert.equal(missing.status, 404, path);
    assert.equal(missing.headers.get('cache-control'), 'no-store');
    assert.deepEqual(await missing.json(), { code: 'bible_not_found' });
  }
});

test('Bible rate limiters use the signed-in UID, match the contract and leave other reads alone', async t => {
  const { content, env, request } = fixture(t);
  content();
  const limiter = { async limit(input) {
    assert.deepEqual(input, { key: 'reader' });
    return { success: false };
  } };
  env.BIBLE_READ_LIMITER = env.BIBLE_SEARCH_LIMITER = limiter;
  for (const path of ['/versions', '/BSB/GEN/1', '/search?version=BSB&q=lantern']) {
    const response = await request('GET', base + path);
    assert.equal(response.status, 429);
    assert.equal(response.headers.get('retry-after'), '60');
    assert.deepEqual(await response.json(), { code: 'bible_rate_limited' });
  }
  assert.equal((await request('GET', base + '/plans')).status, 200);
});

test('reference parser recognizes canonical, abbreviated and localized names', () => {
  const books = canon.map(([id, chapters, names]) =>
    ({ id, chapters, name: names.split('|')[0], shortName: id, aliases: [...names.split('|'), ...(id === 'PSA' ? ['Sálmos'] : [])] }));
  for (const [q, book, ch, verse = null, verseEnd = null] of [
    ['John 3', 'JHN', 3], ['john 3:16', 'JHN', 3, 16], ['Jn 3:16-18', 'JHN', 3, 16, 18],
    ['1 Cor 13:4-7', '1CO', 13, 4, 7], ['1co 13', '1CO', 13], ['Ps 23', 'PSA', 23],
    ['Psalm 23', 'PSA', 23], ['salmos 23:1', 'PSA', 23, 1], ['Gn 1', 'GEN', 1],
    ['  EXO   40  ', 'EXO', 40], ['2 Tim 4:2', '2TI', 4, 2], ['1 Jn 1', '1JN', 1],
    ['2 Jn 1:2–5', '2JN', 1, 2, 5], ['Rev. 22', 'REV', 22], ['1 Pe 2:9', '1PE', 2, 9],
    ['Song of Solomon 8', 'SNG', 8],
  ]) assert.deepEqual(parseReference(q, books), { book, chapter: ch, verse, verseEnd }, q);
  for (const q of ['nonsense', 'nonsense 1', 'John 22', 'Gen 0', 'John 3:0', 'John 3:7-4'])
    assert.equal(parseReference(q, books), null, q);
});

test('FTS search sanitizes operators, scopes results, handles references and bounds pagination', async t => {
  const { content, request } = fixture(t);
  content();
  assert.equal(ftsMatch('("lantern"*) NEAR (cafÉ:*) OR NOT AND'), '"lantern" "cafÉ"');
  assert.equal(ftsMatch('धर्म'), '"धर्म"');
  const search = async (q, extra = '') => request('GET', base + '/search?version=BSB&q=' + encodeURIComponent(q) + extra);
  const first = await search('  lantern  ', '&limit=1&scope=ot');
  assert.equal(first.status, 200);
  const page = await first.json();
  assert.equal(page.query, 'lantern');
  assert.equal(page.reference, null);
  assert.equal(page.nextCursor, '1');
  assert.equal(page.results.length, 1);
  assert.match(page.results[0].snippet, /\[lantern\]/);
  const second = await (await search('lantern', '&limit=1&scope=ot&cursor=1')).json();
  assert.notEqual(second.results[0].book, page.results[0].book);
  assert.equal(second.nextCursor, null);
  assert.deepEqual((await (await search('lantern', '&scope=nt')).json()).results.map(row => row.book), ['REV']);
  assert.deepEqual((await (await search('lantern', '&scope=book:EXO')).json()).results.map(row => row.book), ['EXO']);
  assert.deepEqual((await (await search('Gen 1:1')).json()).reference, { book: 'GEN', chapter: 1, verse: 1, verseEnd: null });
  assert.equal((await (await search('Gen 2')).json()).reference, null);
  assert.deepEqual((await (await search('cafe')).json()).results.map(row => row.book), ['GEN']);
  assert.equal((await search('lantern', '&limit=50&cursor=500')).status, 200);
  for (const invalid of ['&limit=0', '&limit=51', '&cursor=501', '&cursor=-1', '&scope=book:XXX'])
    assert.equal((await search('lantern', invalid)).status, 400, invalid);
  assert.equal((await search('x')).status, 400);
  assert.equal((await search('x'.repeat(101))).status, 400);
});

test('download streams raw bytes, limits distinct versions and skips the cap for resumptions', async t => {
  const { env, request, version, sqlite } = fixture(t);
  const bytes = new Uint8Array([31, 139, 2, 3, 4, 5, 6, 7, 8, 9]);
  env.BIBLE_BUCKET = { async get(key, options) {
    assert.match(key, /\/bundle$/);
    const { offset = 0, length = bytes.length } = options?.range ?? {};
    return { size: bytes.length, body: new Response(bytes.slice(offset, offset + length)).body };
  } };
  version('LOCKED', { offline: 0 });
  for (let i = 1; i <= 8; i++) version('V' + i);
  const get = (id, headers) => request('GET', base + '/' + id + '/download', { headers });
  const locked = await get('LOCKED');
  assert.equal(locked.status, 403);
  assert.deepEqual(await locked.json(), { code: 'bible_offline_not_allowed' });
  for (let i = 1; i <= 6; i++) {
    const response = await get('V' + i);
    assert.equal(response.status, 200);
    assert.deepEqual(new Uint8Array(await response.arrayBuffer()), bytes);
    assert.equal(response.headers.get('content-encoding'), null);
    assert.equal(response.headers.get('content-type'), 'application/gzip');
    assert.equal(response.headers.get('content-length'), '10');
    assert.equal(response.headers.get('etag'), '"' + '0'.repeat(64) + '"');
    assert.equal(response.headers.get('accept-ranges'), 'bytes');
    assert.equal(response.headers.get('cache-control'), 'private, no-store');
  }
  assert.equal((await get('V1')).status, 200);
  for (const version of ['V7', 'V8']) {
    const limited = await get(version);
    assert.equal(limited.status, 429);
    assert.deepEqual(await limited.json(), { code: 'bible_download_limit' });
  }
  const range = await get('V7', { range: 'bytes=2-' });
  assert.equal(range.status, 206);
  assert.equal(range.headers.get('content-range'), 'bytes 2-9/10');
  assert.equal(range.headers.get('content-length'), '8');
  assert.equal(range.headers.get('content-encoding'), null);
  assert.deepEqual(new Uint8Array(await range.arrayBuffer()), bytes.slice(2));
  assert.equal((await get('V7', { range: 'bytes=10-' })).status, 416);
  assert.equal(sqlite.prepare('SELECT count(*) AS n FROM bible_downloads').get().n, 6);
});

const note = (overrides = {}) => ({
  id: randomUUID(), kind: 'note', book: 'JHN', chapter: 3, verseStart: 1, verseEnd: 2,
  versionId: 'BSB', color: null, note: 'Reader note.', updatedAt: 10, deleted: false, ...overrides,
});

test('annotation sync enforces strict validation, respects last-write-wins and returns tombstones by cursor', async t => {
  const { request } = fixture(t);
  const sync = (items, options) => request('POST', base + '/annotations/sync', { ...options, body: { items } });
  const original = note();
  const created = await sync([original]);
  assert.equal(created.status, 200);
  const before = await created.json();
  assert.deepEqual(before.items, [original]);
  const stale = await sync([{ ...original, note: 'Old note', updatedAt: 9 }]);
  assert.deepEqual(await stale.json(), before);
  const tombstone = { ...original, deleted: true, updatedAt: 11, note: null };
  const removed = await (await sync([tombstone])).json();
  assert.ok(removed.serverTime > before.serverTime);
  const changed = await request('GET', base + '/annotations?since=' + before.serverTime);
  assert.deepEqual(await changed.json(), { items: [tombstone], serverTime: removed.serverTime });
  assert.deepEqual((await (await sync([original], { uid: 'different-reader' })).json()).items, []);
  for (const invalid of [note({ color: 'yellow' }), note({ kind: 'highlight' }), note({ verseEnd: 0 }),
    note({ stray: '' }), note({ id: 'not-a-uuid' }), note({ note: 'a'.repeat(2001) })])
    assert.equal((await sync([invalid])).status, 400);
  assert.equal((await sync(Array.from({ length: 201 }, () => note()))).status, 400);
  const full = Array.from({ length: 200 }, () => note({ note: 'é'.repeat(2000) }));
  assert.deepEqual((await (await sync(full)).json()).items, full);
});

test('annotation cap is atomic and a tombstone frees a slot within the same batch', async t => {
  const { request, sqlite } = fixture(t);
  const sync = items => request('POST', base + '/annotations/sync', { body: { items } });
  sqlite.exec("INSERT INTO users(id) VALUES ('reader')");
  const insert = sqlite.prepare(`INSERT INTO bible_annotations VALUES
     (?, 'reader', 'note', 'GEN', 1, 1, 1, 'BSB', NULL, NULL, 10, 0, 500)`);
  const ids = Array.from({ length: 4999 }, () => randomUUID());
  for (const id of ids) insert.run(id);
  const refused = await sync([note(), note()]);
  assert.equal(refused.status, 409);
  assert.deepEqual(await refused.json(), { code: 'bible_annotation_limit' });
  assert.equal(sqlite.prepare('SELECT count(*) AS n FROM bible_annotations').get().n, 4999);
  assert.equal((await sync([note()])).status, 200);
  assert.equal((await sync([note(), note({ id: ids[0], deleted: true, updatedAt: 11 })])).status, 200);
  assert.equal(sqlite.prepare('SELECT count(*) AS n FROM bible_annotations WHERE deleted=0').get().n, 5000);
});

test('state keeps opaque settings and history trims to 50 while repeated chapters move to the top', async t => {
  const { request } = fixture(t);
  const lastRead = { versionId: 'BSB', book: 'GEN', chapter: 4, verse: 12 };
  const settings = { font: 'serif', nested: { values: [true, null, 1] } };
  const read = async () => (await request('GET', base + '/state')).json();
  assert.deepEqual(await read(), { lastRead: null, settings: null, history: [] });
  assert.equal((await request('PUT', base + '/state', { body: { lastRead, settings } })).status, 204);
  assert.equal((await request('PUT', base + '/state', { body: { lastRead, settings: { huge: 'é'.repeat(2200) } } })).status, 400);
  const history = chapter => request('POST', base + '/history', { body: { versionId: 'BSB', book: 'GEN', chapter } });
  for (let n = 1; n <= 51; n++) assert.equal((await history(n)).status, 204);
  assert.equal((await history(4)).status, 204);
  const state = await read();
  assert.deepEqual(state.lastRead, lastRead);
  assert.deepEqual(state.settings, settings);
  assert.equal(state.history.length, 50);
  assert.deepEqual(state.history.slice(0, 2).map(r => r.chapter), [4, 51]);
  assert.equal(state.history.filter(r => r.chapter === 4).length, 1);
  assert.ok(!state.history.some(r => r.chapter === 1));
});

test('plans cover the canon exactly once and progress paths stay separate from chapter reads', async t => {
  const { env, request } = fixture(t);
  env.BIBLE_READ_LIMITER = { limit: async () => { throw new Error('Progress hit the chapter handler'); } };
  const { plans } = await (await request('GET', base + '/plans')).json();
  assert.deepEqual(plans.map(p => [p.id, p.days, p.readings.length, p.readings.flat().length]), [
    ['john-21', 21, 21, 21], ['psalms-30', 30, 30, 150], ['proverbs-31', 31, 31, 31],
    ['nt-90', 90, 90, 260], ['bible-365', 365, 365, 1189],
  ]);
  assert.deepEqual(plans[4].readings.flat(), canon.flatMap(([book, count]) =>
    Array.from({ length: count }, (_, i) => ({ book, chapter: i + 1 }))));
  const body = { startedOn: '2026-12-02', completedDays: [1, 2] };
  const progress = base + '/plans/john-21/progress';
  const get = async () => (await request('GET', base + '/plans/progress')).json();
  assert.equal((await request('PUT', progress, { body })).status, 204);
  const saved = await get();
  assert.deepEqual(saved.progress, [{ ...body, planId: 'john-21', updatedAt: saved.progress[0].updatedAt }]);
  for (const invalid of [{ ...body, startedOn: '2026-02-30' }, { ...body, completedDays: [1, 1] }, { ...body, completedDays: [22] }])
    assert.equal((await request('PUT', progress, { body: invalid })).status, 400);
  assert.equal((await request('GET', progress)).status, 404);
  assert.equal((await request('DELETE', progress)).status, 204);
  assert.deepEqual(await get(), { progress: [] });
});

test('the existing account deletion route cascades all five Bible user tables', async t => {
  const { sqlite, request, content } = fixture(t);
  content();
  sqlite.exec(`INSERT INTO users (id) VALUES ('reader'), ('other');
    INSERT INTO bible_annotations VALUES ('a', 'reader', 'note', 'GEN', 1, 1, 1, 'BSB', NULL, NULL, 1, 1, 1);
    INSERT INTO bible_reading_state (user_id, updated_at) VALUES ('reader', 1), ('other', 1);
    INSERT INTO bible_history VALUES ('reader', 'BSB', 'GEN', 1, 1);
    INSERT INTO bible_plan_progress (user_id, plan_id, started_on, updated_at) VALUES ('reader', 'john-21', '2026-12-02', 1);
    INSERT INTO bible_downloads VALUES ('reader', '2026-12-02', 'BSB');`);
  assert.equal((await request('DELETE', '/v1/account')).status, 200);
  for (const table of ['bible_annotations', 'bible_reading_state', 'bible_history', 'bible_plan_progress', 'bible_downloads']) {
    assert.equal(sqlite.prepare(`SELECT count(*) AS n FROM ${table} WHERE user_id='reader'`).get().n, 0);
  }
  assert.equal(sqlite.prepare('SELECT count(*) AS n FROM bible_reading_state').get().n, 1);
  assert.equal(sqlite.prepare('SELECT count(*) AS n FROM bible_versions').get().n, 1);
});

test('daily cron purges old Bible tombstones and retains live rows and recent deletes', async t => {
  const { env, sqlite } = fixture(t);
  env.BIBLE_ENABLED = 'false';
  sqlite.exec("INSERT INTO users(id) VALUES ('reader')");
  const insert = sqlite.prepare(`INSERT INTO bible_annotations VALUES
    (?, 'reader', 'note', 'GEN', 1, 1, 1, 'BSB', NULL, NULL, 1, ?, ?)`);
  const now = Date.now();
  insert.run('old-tombstone', 1, now - 91 * 86_400_000);
  insert.run('recent-tombstone', 1, now - 89 * 86_400_000);
  insert.run('live-note', 0, now - 91 * 86_400_000);
  await app.scheduled({}, env);
  assert.deepEqual(sqlite.prepare('SELECT id FROM bible_annotations ORDER BY id').all().map(row => row.id),
    ['live-note', 'recent-tombstone']);
});

test('offline USFM importer emits deterministic bundles and escaped, importable SQL', t => {
  const dir = mkdtempSync(join(tmpdir(), 'bible-build-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const fixture = new URL('./fixtures/bible/', import.meta.url);
  const input = join(dir, 'input');
  mkdirSync(input);
  for (const filename of readdirSync(fixture).sort().reverse()) copyFileSync(new URL(filename, fixture), join(input, filename));
  writeFileSync(join(input, '99-TOB.usfm'), '\\id TOB Invented skipped book\n');
  const args = ['scripts/bible/build_bible.mjs', '--version', 'BSB', '--input', input, '--out', dir];
  assert.match(spawnSync(process.execPath, args, { encoding: 'utf8' }).stderr, /Missing canonical books/);
  const build = JSON.parse(execFileSync(process.execPath, [...args, '--allow-partial'], { encoding: 'utf8' }));
  const hash = createHash('sha256');
  for (const file of readdirSync(input).sort()) hash.update(readFileSync(join(input, file)));
  assert.equal(build.edition, hash.digest('hex').slice(0, 12));
  assert.deepEqual(build.skipped.map(f => f.id), ['TOB']);
  assert.deepEqual(build.missingVerses, ['GEN 2:2', 'PSA 1:2']);
  const out = join(dir, 'BSB');
  assert.equal(readFileSync(join(out, 'missing-verses.txt'), 'utf8'), 'GEN 2:2\nPSA 1:2\n');
  const bytes = readFileSync(join(out, 'bundle.json.gz'));
  assert.equal(build.bytes, bytes.length);
  assert.equal(build.sha256, createHash('sha256').update(bytes).digest('hex'));
  const second = JSON.parse(execFileSync(process.execPath, [...args, '--allow-partial'], { encoding: 'utf8' }));
  assert.equal(second.sha256, build.sha256);
  const bundle = JSON.parse(gunzipSync(bytes));
  assert.deepEqual(bundle.books.map(b => b.id), ['GEN', 'PSA']);
  const [gen, ps] = bundle.books.map(b => b.chapters[0]);
  const gen2 = bundle.books[0].chapters[1];
  assert.equal(gen.edition, build.edition);
  assert.ok(!Object.hasOwn(gen, 'prev') && !Object.hasOwn(gen, 'next'));
  assert.deepEqual(gen.blocks.map(b => b.type), ['heading', 'paragraph', 'poetry', 'poetry', 'break', 'paragraph', 'paragraph']);
  assert.equal(gen.blocks[0].text, 'A made-up heading');
  assert.equal(gen.blocks[2].indent, 1);
  assert.equal(gen.blocks[3].indent, 2);
  assert.equal(gen.blocks[3].items[0].cont, true);
  const red = item => item.wj.map(([start, end]) => item.text.slice(start, end));
  assert.deepEqual(red(gen.blocks[3].items[0]), ['sang softly']);
  assert.deepEqual(red(gen.blocks[5].items[0]), ['Bring the lantern.']);
  assert.equal(gen.verses[1], "Mina's lantern lit the café. The little compass hummed; then it sang softly in the dark.");
  assert.equal(gen.verses[2], 'The note says, “Bring the lantern.”');
  assert.deepEqual(ps.blocks[0], { type: 'heading', text: 'A tune for a paper kite' });
  assert.equal(ps.blocks[1].indent, 3);
  for (const [chapter, verses] of [[gen2, [1, 3]], [ps, [1, 3, 4, 6]]]) {
    assert.deepEqual(Object.keys(chapter.verses).map(Number), verses);
    assert.deepEqual(chapter.blocks.flatMap(block => block.items ?? []).map(item => item.v), verses);
  }
  const sqlite = new DatabaseSync(':memory:');
  t.after(() => sqlite.close());
  migrate(sqlite);
  const load = file => sqlite.exec(readFileSync(join(out, file), 'utf8'));
  load('catalog.sql');
  load('chapters-001.sql');
  load('fts-001.sql');
  assert.equal(sqlite.prepare('SELECT enabled FROM bible_versions').get().enabled, 0);
  assert.deepEqual(JSON.parse(sqlite.prepare("SELECT json FROM bible_chapters WHERE book_id='GEN' AND chapter=1").get().json), gen);
  assert.deepEqual(JSON.parse(sqlite.prepare("SELECT json FROM bible_chapters WHERE book_id='GEN' AND chapter=2").get().json), gen2);
  const ftsVerses = sqlite.prepare('SELECT verse FROM bible_fts WHERE book_id=? AND chapter=? ORDER BY verse');
  assert.deepEqual(ftsVerses.all('GEN', 2).map(row => row.verse), [1, 3]);
  assert.deepEqual(ftsVerses.all('PSA', 1).map(row => row.verse), [1, 3, 4, 6]);
  assert.equal(sqlite.prepare("SELECT text FROM bible_fts WHERE bible_fts MATCH 'cafe' ORDER BY book_order").get().text, gen.verses[1]);
  assert.ok(JSON.parse(sqlite.prepare("SELECT aliases_json FROM bible_books WHERE book_id='GEN'").get().aliases_json).includes('genesis'));
  load('enable.sql');
  assert.equal(sqlite.prepare('SELECT enabled FROM bible_versions').get().enabled, 1);
  writeFileSync(join(input, '01-GEN.usfm'), '\\id GEN\n\\c 1\n\\v 2 Example\n\\v 1 Another\n');
  assert.match(spawnSync(process.execPath, [...args, '--allow-partial'], { encoding: 'utf8' }).stderr, /invalid verse/);
  // The Psalms fixture contributes one missing verse toward the version-wide limit.
  writeFileSync(join(input, '01-GEN.usfm'), '\\id GEN\n\\c 1\n\\v 1 Example\n\\v 41 Another\n');
  assert.equal(JSON.parse(execFileSync(process.execPath, [...args, '--allow-partial'])).missingVerses.length, 40);
  writeFileSync(join(input, '01-GEN.usfm'), '\\id GEN\n\\c 1\n\\v 1 Example\n\\v 42 Another\n');
  const overflow = spawnSync(process.execPath, [...args, '--allow-partial'], { encoding: 'utf8' });
  assert.equal(overflow.status, 1);
  assert.match(overflow.stderr, /more than 40 missing verses/);
});
