import { canon, oldTestamentBooks } from './bibleCanon';

const chapters = new Map(canon.map(([book, count]) =>
  [book, Array.from({ length: count }, (_, i) => ({ book, chapter: i + 1 }))]));
const books = [...chapters.values()];

function plan(id: string, title: string, days: number, description: string, references: typeof books[number]) {
  const readings = Array.from({ length: days }, (_, i) =>
    references.slice(Math.floor(i * references.length / days), Math.floor((i + 1) * references.length / days)));
  return { id, title, days, description, readings };
}

export const biblePlans = [
  plan('john-21', 'Gospel of John in 21 days', 21, 'Read one chapter of John each day.', chapters.get('JHN')!),
  plan('psalms-30', 'Psalms in 30 days', 30, 'Read five psalms each day.', chapters.get('PSA')!),
  plan('proverbs-31', 'Proverbs in 31 days', 31, 'Read one chapter of Proverbs each day.', chapters.get('PRO')!),
  plan('nt-90', 'New Testament in 90 days', 90, 'Read the New Testament in canonical order.', books.slice(oldTestamentBooks).flat()),
  plan('bible-365', 'Bible in 365 days', 365, 'Read the Bible in canonical order.', books.flat()),
];
