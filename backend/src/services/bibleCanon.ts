export const canon = [
  ['GEN', 50, 'Genesis|Gen|Ge|Gn'], ['EXO', 40, 'Exodus|Exod|Ex|Exo'],
  ['LEV', 27, 'Leviticus|Lev|Le|Lv'], ['NUM', 36, 'Numbers|Num|Nu|Nm|Nb'],
  ['DEU', 34, 'Deuteronomy|Deut|Deu|Dt'], ['JOS', 24, 'Joshua|Josh|Jos'],
  ['JDG', 21, 'Judges|Judg|Jdg|Jg'], ['RUT', 4, 'Ruth|Rut|Ru'],
  ['1SA', 31, '1 Samuel|1 Sam|1 Sa|1 Sm'], ['2SA', 24, '2 Samuel|2 Sam|2 Sa|2 Sm'],
  ['1KI', 22, '1 Kings|1 Kgs|1 Ki'], ['2KI', 25, '2 Kings|2 Kgs|2 Ki'],
  ['1CH', 29, '1 Chronicles|1 Chron|1 Chr|1 Ch'], ['2CH', 36, '2 Chronicles|2 Chron|2 Chr|2 Ch'],
  ['EZR', 10, 'Ezra|Ezr'], ['NEH', 13, 'Nehemiah|Neh|Ne'], ['EST', 10, 'Esther|Esth|Est'],
  ['JOB', 42, 'Job|Jb'], ['PSA', 150, 'Psalms|Psalm|Psa|Ps|Pss'],
  ['PRO', 31, 'Proverbs|Pro|Prov|Pr'], ['ECC', 12, 'Ecclesiastes|Eccles|Ecc|Ec'],
  ['SNG', 8, 'Song of Songs|Song of Solomon|Song|Sng|So|Canticles'],
  ['ISA', 66, 'Isaiah|Isa|Is'], ['JER', 52, 'Jeremiah|Jer|Je'],
  ['LAM', 5, 'Lamentations|Lam|La'], ['EZK', 48, 'Ezekiel|Ezek|Eze|Ezk'],
  ['DAN', 12, 'Daniel|Dan|Da|Dn'], ['HOS', 14, 'Hosea|Hos|Ho'],
  ['JOL', 3, 'Joel|Jol|Jl'], ['AMO', 9, 'Amos|Amo|Am'], ['OBA', 1, 'Obadiah|Obad|Oba|Ob'],
  ['JON', 4, 'Jonah|Jon'], ['MIC', 7, 'Micah|Mic|Mi'], ['NAM', 3, 'Nahum|Nah|Nam|Na'],
  ['HAB', 3, 'Habakkuk|Hab'], ['ZEP', 3, 'Zephaniah|Zeph|Zep'],
  ['HAG', 2, 'Haggai|Hag|Hg'], ['ZEC', 14, 'Zechariah|Zech|Zec'],
  ['MAL', 4, 'Malachi|Mal|Ml'], ['MAT', 28, 'Matthew|Matt|Mat|Mt'],
  ['MRK', 16, 'Mark|Mrk|Mk'], ['LUK', 24, 'Luke|Luk|Lk'],
  ['JHN', 21, 'John|Jhn|Jn'], ['ACT', 28, 'Acts|Act|Ac'],
  ['ROM', 16, 'Romans|Rom|Ro|Rm'], ['1CO', 16, '1 Corinthians|1 Cor|1 Co'],
  ['2CO', 13, '2 Corinthians|2 Cor|2 Co'], ['GAL', 6, 'Galatians|Gal|Ga'],
  ['EPH', 6, 'Ephesians|Eph|Ep'], ['PHP', 4, 'Philippians|Phil|Php|Pp'],
  ['COL', 4, 'Colossians|Col|Co'], ['1TH', 5, '1 Thessalonians|1 Thess|1 Th'],
  ['2TH', 3, '2 Thessalonians|2 Thess|2 Th'], ['1TI', 6, '1 Timothy|1 Tim|1 Ti'],
  ['2TI', 4, '2 Timothy|2 Tim|2 Ti'], ['TIT', 3, 'Titus|Tit'], ['PHM', 1, 'Philemon|Phlm|Phm'],
  ['HEB', 13, 'Hebrews|Heb'], ['JAS', 5, 'James|Jas|Jm'],
  ['1PE', 5, '1 Peter|1 Pet|1 Pe|1 Pt'], ['2PE', 3, '2 Peter|2 Pet|2 Pe|2 Pt'],
  ['1JN', 5, '1 John|1 Jhn|1 Jn'], ['2JN', 1, '2 John|2 Jhn|2 Jn'],
  ['3JN', 1, '3 John|3 Jhn|3 Jn'], ['JUD', 1, 'Jude|Jud'], ['REV', 22, 'Revelation|Rev|Re|Apocalypse'],
] as const;

export const bookIds = new Set<string>(canon.map(([id]) => id));
export const oldTestamentBooks = 39;

export function normalizeBibleName(name: string) {
  return name.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase().trim();
}
