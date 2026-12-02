import { z } from 'zod';
import { bookIds, normalizeBibleName } from './bibleCanon';

// A licensed publisher or API.Bible would use a separate adapter with its key in a Worker secret.
export const versionId = z.string().regex(/^[A-Z0-9-]{2,16}$/);
export const bookId = z.string().refine(id => bookIds.has(id));
export const chapterNumber = z.number().int().min(1).max(150);
export const verseNumber = z.number().int().min(1).max(Number.MAX_SAFE_INTEGER);
export const location = z.object({ versionId, book: bookId, chapter: chapterNumber }).strict();
export const epoch = z.number().int().min(0).max(Number.MAX_SAFE_INTEGER);

export const annotation = location.extend({
  id: z.string().uuid().transform(id => id.toLowerCase()),
  kind: z.enum(['highlight', 'bookmark', 'note']),
  verseStart: verseNumber,
  verseEnd: verseNumber,
  color: z.enum(['yellow', 'green', 'blue', 'pink', 'purple']).nullable(),
  note: z.string().max(2000).nullable(),
  updatedAt: epoch,
  deleted: z.boolean(),
}).strict().refine(a => a.verseEnd >= a.verseStart &&
  (a.color === null || a.kind === 'highlight') && (a.note === null || a.kind === 'note'));

export const searchQuery = z.object({
  version: versionId,
  q: z.string().trim().min(2).max(100),
  scope: z.string().refine(s => ['all', 'ot', 'nt'].includes(s) ||
    (s.startsWith('book:') && bookIds.has(s.slice(5)))).default('all'),
  limit: z.string().regex(/^\d{1,2}$/).transform(Number).pipe(z.number().min(1).max(50)).default('25'),
  cursor: z.string().regex(/^\d{1,3}$/).transform(Number).pipe(z.number().max(500)).default('0'),
});

export type BibleBook = { id: string; name: string; shortName: string; testament: 'OT' | 'NT'; chapters: number; aliases: string[] };
type ReferenceBook = Pick<BibleBook, 'id' | 'name' | 'shortName' | 'aliases' | 'chapters'>;

export function parseReference(query: string, books: ReferenceBook[]) {
  const match = /^(.+?)\s+(\d{1,3})(?::(\d{1,3})(?:\s*[-–]\s*(\d{1,3}))?)?$/.exec(query.trim());
  if (!match) return null;
  const [, rawName, ch, v, end] = match;
  const key = (name: string) => normalizeBibleName(name).replace(/[.\s]/g, '');
  const name = key(rawName);
  const book = books.find(b => [b.id, b.name, b.shortName, ...b.aliases].some(alias => key(alias) === name));
  const chapter = Number(ch);
  const verse = v === undefined ? null : Number(v);
  const verseEnd = end === undefined ? null : Number(end);
  if (!book || chapter < 1 || chapter > book.chapters || verse === 0 ||
      (verseEnd !== null && verseEnd < verse!)) return null;
  return { book: book.id, chapter, verse, verseEnd };
}

export function ftsMatch(query: string) {
  return query.split(/\s+/u)
    .flatMap(term => term.match(/[\p{L}\p{N}\p{M}]+/gu) ?? [])
    .filter(term => !/^(?:AND|OR|NOT|NEAR)$/i.test(term))
    .map(term => `"${term}"`).join(' ');
}

export function neighbors(books: BibleBook[], book: string, chapter: number) {
  const index = books.findIndex(b => b.id === book);
  const before = books[index - 1];
  const after = books[index + 1];
  return {
    prev: chapter > 1 ? { book, chapter: chapter - 1 } :
      before ? { book: before.id, chapter: before.chapters } : null,
    next: chapter < books[index].chapters ? { book, chapter: chapter + 1 } :
      after ? { book: after.id, chapter: 1 } : null,
  };
}

export function byteRange(header: string, size: number) {
  const parts = /^bytes=(\d*)-(\d*)$/i.exec(header.trim());
  if (!parts || (!parts[1] && !parts[2])) return null;
  const start = parts[1] ? Number(parts[1]) : Math.max(0, size - Number(parts[2]));
  const end = parts[1] && parts[2] ? Math.min(size - 1, Number(parts[2])) : size - 1;
  if (!(start <= end)) return null;
  return { offset: start, length: end - start + 1 };
}
