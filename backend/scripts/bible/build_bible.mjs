import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdirSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { parseArgs } from 'node:util';
import { gzipSync } from 'node:zlib';
import { bookIds, canon, normalizeBibleName, oldTestamentBooks } from '../../src/services/bibleCanon.ts';

const versions = JSON.parse(readFileSync(new URL('./versions.json', import.meta.url), 'utf8'));
const usfmFile = /\.(?:usfm|sfm)$/i;
const sha256 = data => createHash('sha256').update(data).digest('hex');
const decode = new TextDecoder('utf-8', { fatal: true });
const sql = value => value === null ? 'NULL' : typeof value === 'number' ? String(value) :
  "'" + value.replaceAll("'", "''") + "'";

function readSources(input) {
  if (statSync(input).isDirectory()) {
    return readdirSync(input, { withFileTypes: true, recursive: true })
      .filter(entry => entry.isFile() && usfmFile.test(entry.name))
      .map(entry => join(entry.parentPath, entry.name)).sort()
      .map(filename => [filename, readFileSync(filename)]);
  }
  const archive = resolve(input);
  const files = execFileSync('unzip', ['-Z1', archive], { encoding: 'utf8' })
    .split(/\r?\n/).filter(name => usfmFile.test(name) && !name.startsWith('__MACOSX/')).sort();
  if (new Set(files).size !== files.length) throw new Error('Duplicate USFM zip entries');
  return files.map(filename => {
    if (/^[!-]|[\[\]*?\\]/.test(filename)) throw new Error('Unsupported USFM zip entry name');
    return [filename, execFileSync('unzip', ['-p', archive, filename], { maxBuffer: 16 * 1024 * 1024 })];
  });
}

function stripAttributes(source) {
  return source
    .replace(/\\(fe|ef|f|ex|x|fig|ca|va|vp)\s[\s\S]*?\\\1\*/g, '')
    .replace(/\\\+?(w|wa|wg|wh|lik|liv|rb|jmp)\s([^|\\]*)(?:\|[^\\]*)?\\\+?\1\*/g, '$2')
    .replace(/\\[\w-]+-[se]\b[\s\S]*?\\\*/g, '');
}

function textRuns(runs) {
  let text = '';
  let space = false;
  const wj = [];
  for (const [raw, red] of runs) {
    for (const part of raw.split(/(\s+)/u)) {
      if (!part) continue;
      if (/^\s/u.test(part)) {
        space = text.length > 0;
        continue;
      }
      const previous = wj.at(-1);
      if (space) {
        // Include a collapsed space between consecutive red-letter words.
        if (red && previous?.[1] === text.length) previous[1]++;
        text += ' ';
      }
      const start = text.length;
      text += part;
      if (red) {
        if (previous?.[1] === start) previous[1] = text.length;
        else wj.push([start, text.length]);
      }
      space = false;
    }
  }
  return { text, wj };
}

function parseBook(source, filename, version, edition, skipped, missingVerses) {
  const id = /^\\id\s+([A-Z0-9]{3})(?=\s|$)/m.exec(source)?.[1];
  if (!id) throw new Error(`${filename}: missing USFM book ID`);
  if (!bookIds.has(id)) {
    skipped.push({ filename, id });
    return null;
  }
  const field = marker => new RegExp('^\\\\' + marker + '[ \\t]+([^\\r\\n]+)', 'm').exec(source)?.[1].trim();
  const [, expected, english] = canon.find(([code]) => code === id);
  const [englishName, englishShort] = english.split('|');
  const toc2 = field('toc2');
  const toc3 = field('toc3');
  const name = field('h') ?? toc2 ?? englishName;
  const shortName = toc3 ?? toc2 ?? englishShort;
  const aliases = [...new Set([...english.split('|'), id, toc2, toc3].filter(Boolean).map(normalizeBibleName))];
  const chapters = [];
  const markers = /\\(\+?[a-z][\w-]*)(\*)?(?:[ \t]|(?=\r?\n)|(?=\\)|$)?/gi;
  const scripture = stripAttributes(source).replace(/^\\(?:rem|cl|cp|cd|lit|periph)\b[^\r\n]*/gm, '');
  const tokens = [...scripture.matchAll(markers)];

  let chapter;
  let verse = 0;
  let lastVerse = 0;
  let red = false;
  let block;
  let runs = [];
  const beforeChapter = [];

  function flush() {
    const { text, wj } = textRuns(runs);
    runs = [];
    if (!text) return;
    const prior = chapter.verses[verse];
    const item = { v: verse, text };
    if (prior) item.cont = true;
    if (wj.length) item.wj = wj;
    if (!chapter.blocks.includes(block)) chapter.blocks.push(block);
    block.items.push(item);
    chapter.verses[verse] = prior ? prior + ' ' + text : text;
  }

  function recordMissing(first, last) {
    if (missingVerses.length + last - first + 1 > 40)
      throw new Error(`${version.id}: more than 40 missing verses (at ${id} ${chapter.chapter}:${first})`);
    for (let n = first; n <= last; n++) missingVerses.push(`${id} ${chapter.chapter}:${n}`);
  }

  function checkVerse() {
    if (verse > 0 && !chapter.verses[verse]) recordMissing(verse, lastVerse);
  }

  for (let i = 0; i < tokens.length; i++) {
    const token = tokens[i];
    const [, marker, close] = token;
    const tag = marker.toLowerCase().replace(/^\+/, '');
    // Closing markers have no delimiter. Preserve any following space as text.
    const start = token.index + token[0].length - (close && /[ \t]$/.test(token[0]) ? 1 : 0);
    let chunk = scripture.slice(start, tokens[i + 1]?.index);
    if (tag === 'c') {
      flush();
      checkVerse();
      const number = /^\s*(\d+)\s*$/.exec(chunk)?.[1];
      if (!number || Number(number) !== chapters.length + 1 || Number(number) > 150)
        throw new Error(`${id}: invalid chapter after ${chapters.length}`);
      chapter = { version: version.id, edition, book: id, bookName: name,
        chapter: Number(number), blocks: beforeChapter.splice(0), verses: {}, attribution: version.attribution };
      chapters.push(chapter);
      block = { type: 'paragraph', items: [] };
      verse = lastVerse = 0;
      red = false;
      continue;
    }
    if (!close && /^(?:s[1-9]?|ms[1-9]?|d|b)$/.test(tag)) {
      flush();
      const blocks = chapter?.blocks ?? beforeChapter;
      if (tag === 'b') blocks.push({ type: 'break' });
      else {
        const lineEnd = start + scripture.slice(start).search(/\r?\n|$/);
        const heading = textRuns([[scripture.slice(start, lineEnd).replace(markers, (match, _marker, close) =>
          close && /[ \t]$/.test(match) ? ' ' : ''), false]]).text;
        while (tokens[i + 1]?.index < lineEnd) i++;
        if (heading) blocks.push({ type: 'heading', text: heading });
      }
      block = { type: 'paragraph', items: [] };
      continue;
    }
    if (!chapter) continue;
    if (tag === 'v') {
      flush();
      checkVerse();
      const number = /^\s*(\d+)(?:-(\d+))?(?:\s+|$)/.exec(chunk);
      const first = Number(number?.[1]);
      const last = Number(number?.[2] ?? first);
      if (!number || !Number.isSafeInteger(last) || first <= lastVerse || last < first)
        throw new Error(`${id} ${chapter.chapter}: invalid verse after ${lastVerse}`);
      recordMissing(lastVerse + 1, first - 1);
      // shortcut: a USFM verse bridge renders once at its first verse, extend the app contract if separate labels are needed.
      verse = first;
      lastVerse = last;
      chunk = chunk.slice(number[0].length);
    } else if (/^(?:p|m|pi[1-9]?|nb|pc|pr|pm[cor]?|q[1-9]?|qr|qc|qm[1-9]?|li[1-9]?)$/.test(tag)) {
      flush();
      const poetry = tag.startsWith('q');
      block = poetry ? { type: 'poetry', indent: Math.min(3, Number(tag.at(-1)) || 1), items: [] } :
        { type: 'paragraph', items: [] };
    } else if (tag === 'wj') {
      red = !close;
    } else if (!close && ['r', 'sr', 'sp'].includes(tag)) {
      continue;
    }
    if (verse && chunk) runs.push([chunk, red]);
  }
  flush();
  checkVerse();
  if (!chapters.length || chapters.some(ch => !Object.keys(ch.verses).length))
    throw new Error(`${id}: missing chapter or verse text`);
  return { id, name, shortName, aliases, expected, chapters };
}

function writeBatches(directory, prefix, rows, fileSize, statementSize, insert, first = '') {
  for (let i = 0; i < rows.length; i += fileSize) {
    const fileRows = rows.slice(i, i + fileSize);
    let content = i === 0 ? first : '';
    for (let j = 0; j < fileRows.length; j += statementSize) {
      const statement = insert + fileRows.slice(j, j + statementSize).join(',\n') + ';\n';
      if (Buffer.byteLength(statement) > 100_000) throw new Error(`${prefix}: SQL statement exceeds 100 KB`);
      content += statement;
    }
    writeFileSync(join(directory, `${prefix}-${String(i / fileSize + 1).padStart(3, '0')}.sql`), content);
  }
}

function build() {
  const { values: args } = parseArgs({ options: {
    version: { type: 'string' }, input: { type: 'string' }, out: { type: 'string' },
    'allow-partial': { type: 'boolean' },
  } });
  const version = versions.find(v => v.id === args.version);
  if (!version || !args.input || !args.out)
    throw new Error('Usage: node scripts/bible/build_bible.mjs --version <id> --input <directory or zip> --out <directory> [--allow-partial]');
  const inputs = readSources(args.input);
  if (!inputs.length) throw new Error('No USFM input files');
  const hash = createHash('sha256');
  for (const [, bytes] of inputs) hash.update(bytes);
  const edition = hash.digest('hex').slice(0, 12);
  const skipped = [];
  const missingVerses = [];
  const books = new Map();
  for (const [filename, bytes] of inputs) {
    const book = parseBook(decode.decode(bytes), filename, version, edition, skipped, missingVerses);
    if (!book) continue;
    if (books.has(book.id)) throw new Error(`Duplicate book ${book.id}`);
    books.set(book.id, book);
  }
  if (!books.size) throw new Error('No canonical books found');
  if (!args['allow-partial']) {
    const missing = canon.filter(([id]) => !books.has(id)).map(([id]) => id);
    if (missing.length) throw new Error('Missing canonical books: ' + missing.join(', '));
    for (const book of books.values())
      if (book.chapters.length !== book.expected)
        throw new Error(`${book.id}: expected ${book.expected} chapters, found ${book.chapters.length}`);
  }

  const now = Date.now();
  const id = sql(version.id);
  const values = [version.id, version.abbreviation, version.name, version.language, version.direction,
    edition, version.licenseKind, version.attribution, version.licenseUrl, Number(version.offlineAllowed),
    0, version.sortOrder, now];
  const columns = ['id', 'abbreviation', 'name', 'language', 'direction', 'edition', 'license_kind',
    'license_attribution', 'license_url', 'offline_allowed', 'enabled', 'sort_order', 'updated_at'];
  const assignments = columns.slice(1).map(column => `${column}=excluded.${column}`);
  const catalog = [`INSERT INTO bible_versions (${columns.join(', ')}) VALUES (${values.map(sql).join(', ')})
ON CONFLICT(id) DO UPDATE SET ${assignments.join(', ')}, bundle_key=NULL, bundle_bytes=NULL, bundle_sha256=NULL;\n`];
  const bundle = { version: version.id, edition, books: [] };
  const chapters = [];
  const verses = [];

  for (const [index, [bookId]] of canon.entries()) {
    const book = books.get(bookId);
    if (!book) continue;
    const testament = index < oldTestamentBooks ? 'OT' : 'NT';
    const fields = [version.id, bookId, book.name, book.shortName, testament, book.chapters.length,
      JSON.stringify(book.aliases), index + 1];
    catalog.push(`INSERT INTO bible_books (version_id, book_id, name, short_name, testament, chapters, aliases_json, sort_order)
VALUES (${fields.map(sql).join(', ')}) ON CONFLICT(version_id, book_id) DO UPDATE SET name=excluded.name,
short_name=excluded.short_name, testament=excluded.testament, chapters=excluded.chapters,
aliases_json=excluded.aliases_json, sort_order=excluded.sort_order;\n`);
    bundle.books.push({ id: bookId, name: book.name, chapters: book.chapters });
    for (const chapter of book.chapters) {
      chapters.push(`(${[version.id, bookId, chapter.chapter, edition, JSON.stringify(chapter)].map(sql).join(', ')})`);
      for (const [verse, text] of Object.entries(chapter.verses))
        verses.push(`(${[text, version.id, bookId, chapter.chapter, Number(verse), index + 1].map(sql).join(', ')})`);
    }
  }
  if (!args['allow-partial'] && verses.length !== 31_102) {
    if (Math.abs(verses.length - 31_102) > 300) throw new Error(`Unexpected verse count: ${verses.length}`);
    console.warn(`Verse count differs from 31,102: ${verses.length}`);
  }
  const gzip = gzipSync(JSON.stringify(bundle));
  const checksum = sha256(gzip);
  const key = `v1/${version.id}/${edition}/bundle.json.gz`;
  const out = join(args.out, version.id);
  mkdirSync(out, { recursive: true });
  // Remove the previous enable script first so a failed rebuild cannot publish partial output.
  for (const file of readdirSync(out).filter(name => /^(enable|(?:chapters|fts)-\d+)\.sql$/.test(name)))
    rmSync(join(out, file));
  writeFileSync(join(out, 'bundle.json.gz'), gzip);
  writeFileSync(join(out, 'missing-verses.txt'), missingVerses.map(reference => reference + '\n').join(''));
  writeFileSync(join(out, 'catalog.sql'), catalog.join(''));
  writeBatches(out, 'chapters', chapters, 100, 1,
    'INSERT OR REPLACE INTO bible_chapters (version_id, book_id, chapter, edition, json) VALUES ');
  writeBatches(out, 'fts', verses, 2000, 100,
    'INSERT INTO bible_fts (text, version_id, book_id, chapter, verse, book_order) VALUES ',
    `DELETE FROM bible_fts WHERE version_id = ${id};\n`);
  writeFileSync(join(out, 'enable.sql'), `UPDATE bible_versions SET enabled=1, bundle_key=${sql(key)},
  bundle_bytes=${gzip.length}, bundle_sha256=${sql(checksum)}, updated_at=${now}
  WHERE id=${id} AND edition=${sql(edition)};\n`);
  console.log(JSON.stringify({ version: version.id, edition, books: books.size, chapters: chapters.length,
    verses: verses.length, skipped, missingVerses, bytes: gzip.length, sha256: checksum }));
}

try {
  build();
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}
