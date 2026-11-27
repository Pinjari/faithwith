/**
 * Authoritative local BSB source for Bible Photo Study confirmation.
 *
 * The beta ships one clearly labelled translation: the public-domain Berean Standard Bible (BSB).
 * A reference is only "verified" when the exact verse text below is found; OCR output and model
 * suggestions are candidates and never become Scripture cards on their own. The seed covers a small,
 * high-confidence set of passages so the path is honest offline; references outside it return
 * `not_in_local_source` and the client shows an unverified state instead of quoting anything.
 *
 * Every bundled verse below was compared character by character with one pinned publisher release
 * (see `bsbEdition`). Two publisher formatting conventions are intentionally not carried into a
 * verse card, and nothing else is normalized:
 *   1. A psalm superscription that the publisher prints inside verse 1 (its `\d` line, e.g.
 *      "A Psalm of David." in Psalm 23:1 or "For the choirmaster… A song." in Psalm 46:1) is omitted
 *      so the card quotes the verse body only.
 *   2. A closing quotation mark that ends speech begun in an earlier verse (Matthew 11:30 ends `”`
 *      because the quoted speech starts in 11:28) is omitted, since a lone closing quote on a card
 *      would be meaningless.
 * Isaiah 41:10 previously carried a paraphrase ("do not be dismayed… and help you") and was corrected
 * to the published wording; `backend/test/bsb.test.mjs` pins that verse to an independent expected
 * value.
 */

export const bsbTranslation = 'BSB';
export const bsbSourceLabel = 'Berean Standard Bible (BSB)';

/**
 * Pinned publisher edition for the seed. Downloads index: https://berean.bible/downloads.htm
 * This is the public-domain BSB plain-text release downloaded on 2026-11-23 (4,331,393 bytes); the
 * SHA-256 of the downloaded file identifies the exact release if it is re-fetched.
 */
export const bsbEdition = {
  work: 'Berean Standard Bible',
  abbreviation: 'BSB',
  publisher: 'Berean Bible Translation Committee (Berean Bible), public domain',
  downloadsPage: 'https://berean.bible/downloads.htm',
  file: 'https://bereanbible.com/bsb.txt',
  lastModified: '2026-07-31T14:02:14Z',
  bytes: 4331393,
  sha256: '2ac3af1de52d4e68261cba91d85c320b7eadc6560e830d99e591767b8ff5ca96',
  retrieved: '2026-11-23',
} as const;

interface BsbBook {
  name: string;
  aliases: string[];
  chapters: Record<number, Record<number, string>>;
}

const books: BsbBook[] = [
  {
    name: 'Genesis',
    aliases: ['gen', 'génesis', 'genesis'],
    chapters: { 1: {
      1: 'In the beginning God created the heavens and the earth.',
    } },
  },
  {
    name: 'Psalm',
    aliases: ['psalms', 'psalm', 'psa', 'ps', 'salmos', 'salmo', 'sal'],
    chapters: { 23: {
      1: 'The LORD is my shepherd; I shall not want.',
      2: 'He makes me lie down in green pastures; He leads me beside quiet waters.',
      3: 'He restores my soul; He guides me in the paths of righteousness for the sake of His name.',
      4: 'Even though I walk through the valley of the shadow of death, I will fear no evil, for You are with me; Your rod and Your staff, they comfort me.',
      5: 'You prepare a table before me in the presence of my enemies. You anoint my head with oil; my cup overflows.',
      6: 'Surely goodness and mercy will follow me all the days of my life, and I will dwell in the house of the LORD forever.',
    }, 46: {
      1: 'God is our refuge and strength, an ever-present help in times of trouble.',
    }, 119: {
      105: 'Your word is a lamp to my feet and a light to my path.',
    } },
  },
  {
    name: 'Proverbs',
    aliases: ['proverb', 'prov', 'proverbios', 'provérbios'],
    chapters: { 3: {
      5: 'Trust in the LORD with all your heart, and lean not on your own understanding;',
      6: 'in all your ways acknowledge Him, and He will make your paths straight.',
    } },
  },
  {
    name: 'Isaiah',
    aliases: ['isa', 'isaías', 'isaias'],
    chapters: { 41: {
      10: 'Do not fear, for I am with you; do not be afraid, for I am your God. I will strengthen you; I will surely help you; I will uphold you with My righteous right hand.',
    } },
  },
  {
    name: 'Matthew',
    aliases: ['matt', 'mt', 'mateo', 'mateus', 'matthieu'],
    chapters: { 11: {
      28: 'Come to Me, all you who are weary and burdened, and I will give you rest.',
      29: 'Take My yoke upon you and learn from Me, for I am gentle and humble in heart, and you will find rest for your souls.',
      30: 'For My yoke is easy and My burden is light.',
    } },
  },
  {
    name: 'John',
    aliases: ['jn', 'jhn', 'juan', 'joão', 'joao', 'jean', 'यूहन्ना'],
    chapters: { 1: {
      1: 'In the beginning was the Word, and the Word was with God, and the Word was God.',
      2: 'He was with God in the beginning.',
      3: 'Through Him all things were made, and without Him nothing was made that has been made.',
      4: 'In Him was life, and that life was the light of men.',
      5: 'The Light shines in the darkness, and the darkness has not overcome it.',
    }, 3: {
      16: 'For God so loved the world that He gave His one and only Son, that everyone who believes in Him shall not perish but have eternal life.',
      17: 'For God did not send His Son into the world to condemn the world, but to save the world through Him.',
    } },
  },
  {
    name: 'Romans',
    aliases: ['rom', 'romanos', 'romains', 'रोमियों'],
    chapters: { 8: {
      28: 'And we know that God works all things together for the good of those who love Him, who are called according to His purpose.',
    } },
  },
  {
    name: 'Philippians',
    aliases: ['phil', 'php', 'filipenses', 'philippiens'],
    chapters: { 4: {
      6: 'Be anxious for nothing, but in everything, by prayer and petition, with thanksgiving, present your requests to God.',
      7: 'And the peace of God, which surpasses all understanding, will guard your hearts and your minds in Christ Jesus.',
    } },
  },
];

function normalize(value: string) {
  return value.normalize('NFKC').toLowerCase().replace(/\./g, '').replace(/\s+/g, ' ').trim();
}

const bookIndex = new Map<string, BsbBook>();
for (const book of books) {
  bookIndex.set(normalize(book.name), book);
  for (const alias of book.aliases) bookIndex.set(normalize(alias), book);
}
const escapedAliases = [...bookIndex.keys()]
  .sort((a, b) => b.length - a.length)
  .map(alias => alias.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'))
  .join('|');
const candidatePattern = new RegExp(
  `(?<![\\p{L}\\p{N}])((?:[1-3]\\s+)?(?:${escapedAliases}))\\.?\\s*(\\p{Nd}{1,3})\\s*[:.,]\\s*(\\p{Nd}{1,3})(?:\\s*[-–—]\\s*(\\p{Nd}{1,3}))?`,
  'giu');
const referencePattern = /^\s*(.+?)\s+(\d{1,3})\s*:\s*(\d{1,3})(?:\s*[-–—]\s*(\d{1,3}))?\s*$/u;

interface ParsedReference {
  book: BsbBook;
  chapter: number;
  verse: number;
  endVerse: number;
}

function parseReference(reference: string): ParsedReference | null {
  const match = normalize(reference).match(referencePattern);
  if (!match) return null;
  const book = bookIndex.get(normalize(match[1]));
  if (!book) return null;
  const chapter = Number(match[2]);
  const verse = Number(match[3]);
  const endVerse = match[4] === undefined ? verse : Number(match[4]);
  if (chapter < 1 || verse < 1 || endVerse < verse) return null;
  return { book, chapter, verse, endVerse };
}

function formatReference(parsed: ParsedReference) {
  const { book, chapter, verse, endVerse } = parsed;
  return `${book.name} ${chapter}:${verse}${endVerse === verse ? '' : `-${endVerse}`}`;
}

export type ResolveResult =
  | { verified: true; translation: 'BSB'; source: string; reference: string;
      verses: { verse: number; text: string }[]; text: string }
  | { verified: false; reference: string; reason: 'invalid_reference' | 'unknown_book' | 'not_in_local_source' };

/**
 * Resolves a user-confirmed reference against the local BSB verses. Never returns text for a
 * partially known range: one missing verse makes the whole passage unverified.
 */
export function resolvePassage(reference: string): ResolveResult {
  const cleaned = reference.trim().slice(0, 120);
  const parsed = parseReference(cleaned);
  if (!parsed) {
    // Distinguish "we know this book but the shape is wrong" from a truly unknown book.
    const bookPart = cleaned.match(/^(.+?)\s+\d/u)?.[1];
    return { verified: false, reference: cleaned, reason: bookPart && bookIndex.has(normalize(bookPart))
      ? 'invalid_reference' : 'unknown_book' };
  }
  if (parsed.endVerse - parsed.verse > 50)
    return { verified: false, reference: formatReference(parsed), reason: 'invalid_reference' };
  const chapter = parsed.book.chapters[parsed.chapter];
  const verses: { verse: number; text: string }[] = [];
  for (let verse = parsed.verse; verse <= parsed.endVerse; verse++) {
    const text = chapter?.[verse];
    if (!text) return { verified: false, reference: formatReference(parsed), reason: 'not_in_local_source' };
    verses.push({ verse, text });
  }
  return { verified: true, translation: bsbTranslation, source: bsbSourceLabel,
    reference: formatReference(parsed), verses, text: verses.map(v => v.text).join(' ') };
}

/**
 * Best-effort references found in OCR text plus an optional model-copied reference. These are only
 * suggestions for the user to confirm or correct; none of them is verified here.
 */
export function passageCandidates(extractedText: string, suggested?: string | null): string[] {
  const found: string[] = [];
  const add = (value: string) => {
    const parsed = parseReference(value);
    if (!parsed) return;
    const formatted = formatReference(parsed);
    if (!found.includes(formatted)) found.push(formatted);
  };
  if (suggested) add(suggested);
  for (const match of extractedText.matchAll(candidatePattern)) {
    add(`${match[1]} ${match[2]}:${match[3]}${match[4] ? '-' + match[4] : ''}`);
  }
  return found.slice(0, 4);
}
