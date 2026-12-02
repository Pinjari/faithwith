import 'bible_models.dart';

/// Offline Bible reference parser matching the backend's `parseReference`.
///
/// Supports forms like:
/// - "John 3:16", "jn 3", "1 Cor 13:4-7", "Ps 23", "salmos 23:1"
/// - En-dash or hyphen ranges ("3:16–18" or "3:16-18")
/// - Case- and accent-insensitive matching against book id, name, shortName,
///   and aliases.
BibleRef? parseBibleReference(
  String query,
  List<BibleBook> books, {
  String? versionId,
}) {
  final trimmed = query.trim();
  if (trimmed.isEmpty) return null;
  final match = RegExp(
    r'^(.+?)\s+(\d{1,3})(?::(\d{1,3})(?:\s*[-–]\s*(\d{1,3}))?)?$',
  ).firstMatch(trimmed);
  if (match == null) return null;

  final rawName = match.group(1)!;
  final ch = int.tryParse(match.group(2)!);
  final v = match.group(3) == null ? null : int.tryParse(match.group(3)!);
  final end = match.group(4) == null ? null : int.tryParse(match.group(4)!);
  if (ch == null || ch < 1) return null;
  if (v != null && v <= 0) return null;
  if (end != null && (v == null || end < v)) return null;

  final target = _normalizeKey(rawName);
  if (target.isEmpty) return null;

  BibleBook? matched;
  for (final book in books) {
    final candidates = [
      book.id,
      book.name,
      book.shortName,
      ...book.aliases,
    ];
    for (final alias in candidates) {
      if (_normalizeKey(alias) == target) {
        matched = book;
        break;
      }
    }
    if (matched != null) break;
  }

  if (matched == null || ch > matched.chapters) return null;
  return BibleRef(
    versionId: versionId,
    book: matched.id,
    chapter: ch,
    verse: v,
    verseEnd: end,
  );
}

String _normalizeKey(String input) =>
    stripBibleAccents(input).toLowerCase().replaceAll(RegExp(r'[.\s]+'), '');

/// Strips common Latin diacritics and combining marks so "salmos", "Génesis",
/// "1 Coríntios", etc. match ASCII or accented aliases uniformly.
String stripBibleAccents(String input) {
  const map = {
    'á': 'a', 'à': 'a', 'â': 'a', 'ä': 'a', 'ã': 'a', 'å': 'a',
    'Á': 'A', 'À': 'A', 'Â': 'A', 'Ä': 'A', 'Ã': 'A', 'Å': 'A',
    'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e',
    'É': 'E', 'È': 'E', 'Ê': 'E', 'Ë': 'E',
    'í': 'i', 'ì': 'i', 'î': 'i', 'ï': 'i',
    'Í': 'I', 'Ì': 'I', 'Î': 'I', 'Ï': 'I',
    'ó': 'o', 'ò': 'o', 'ô': 'o', 'ö': 'o', 'õ': 'o', 'ø': 'o',
    'Ó': 'O', 'Ò': 'O', 'Ô': 'O', 'Ö': 'O', 'Õ': 'O', 'Ø': 'O',
    'ú': 'u', 'ù': 'u', 'û': 'u', 'ü': 'u',
    'Ú': 'U', 'Ù': 'U', 'Û': 'U', 'Ü': 'U',
    'ñ': 'n', 'Ñ': 'N', 'ç': 'c', 'Ç': 'C',
    'ý': 'y', 'ÿ': 'y', 'Ý': 'Y',
  };
  final buffer = StringBuffer();
  for (final rune in input.runes) {
    // Skip Unicode combining diacritical marks (0300..036F).
    if (rune >= 0x0300 && rune <= 0x036F) continue;
    final ch = String.fromCharCode(rune);
    buffer.write(map[ch] ?? ch);
  }
  return buffer.toString();
}

/// Formats a compact human-readable Bible reference like "John 3:16-18" or
/// "John 3:16, 18".
String formatBibleVerseReference({
  required String bookName,
  required int chapter,
  required List<int> verses,
  String? versionAbbreviation,
}) {
  final sorted = verses.toSet().toList()..sort();
  final buf = StringBuffer('$bookName $chapter');
  if (sorted.isNotEmpty) {
    buf.write(':');
    final ranges = <String>[];
    var start = sorted.first;
    var prev = sorted.first;
    for (var i = 1; i < sorted.length; i++) {
      final cur = sorted[i];
      if (cur == prev + 1) {
        prev = cur;
      } else {
        ranges.add(start == prev ? '$start' : '$start-$prev');
        start = prev = cur;
      }
    }
    ranges.add(start == prev ? '$start' : '$start-$prev');
    buf.write(ranges.join(', '));
  }
  if (versionAbbreviation != null && versionAbbreviation.isNotEmpty) {
    buf.write(' ($versionAbbreviation)');
  }
  return buf.toString();
}

/// Canonical 66-book fallback list for offline/pre-catalog reference parsing
/// (e.g., "Read in context" from chat before the Bible catalog loads).
const List<BibleBook> defaultBibleCanonBooks = [
  BibleBook(id: 'GEN', name: 'Genesis', shortName: 'Gen', testament: 'OT', chapters: 50, aliases: ['Ge', 'Gn']),
  BibleBook(id: 'EXO', name: 'Exodus', shortName: 'Exod', testament: 'OT', chapters: 40, aliases: ['Ex', 'Exo']),
  BibleBook(id: 'LEV', name: 'Leviticus', shortName: 'Lev', testament: 'OT', chapters: 27, aliases: ['Le', 'Lv']),
  BibleBook(id: 'NUM', name: 'Numbers', shortName: 'Num', testament: 'OT', chapters: 36, aliases: ['Nu', 'Nm', 'Nb']),
  BibleBook(id: 'DEU', name: 'Deuteronomy', shortName: 'Deut', testament: 'OT', chapters: 34, aliases: ['Deu', 'Dt']),
  BibleBook(id: 'JOS', name: 'Joshua', shortName: 'Josh', testament: 'OT', chapters: 24, aliases: ['Jos']),
  BibleBook(id: 'JDG', name: 'Judges', shortName: 'Judg', testament: 'OT', chapters: 21, aliases: ['Jdg', 'Jg']),
  BibleBook(id: 'RUT', name: 'Ruth', shortName: 'Ruth', testament: 'OT', chapters: 4, aliases: ['Rut', 'Ru']),
  BibleBook(id: '1SA', name: '1 Samuel', shortName: '1 Sam', testament: 'OT', chapters: 31, aliases: ['1 Sa', '1 Sm']),
  BibleBook(id: '2SA', name: '2 Samuel', shortName: '2 Sam', testament: 'OT', chapters: 24, aliases: ['2 Sa', '2 Sm']),
  BibleBook(id: '1KI', name: '1 Kings', shortName: '1 Kgs', testament: 'OT', chapters: 22, aliases: ['1 Ki']),
  BibleBook(id: '2KI', name: '2 Kings', shortName: '2 Kgs', testament: 'OT', chapters: 25, aliases: ['2 Ki']),
  BibleBook(id: '1CH', name: '1 Chronicles', shortName: '1 Chron', testament: 'OT', chapters: 29, aliases: ['1 Chr', '1 Ch']),
  BibleBook(id: '2CH', name: '2 Chronicles', shortName: '2 Chron', testament: 'OT', chapters: 36, aliases: ['2 Chr', '2 Ch']),
  BibleBook(id: 'EZR', name: 'Ezra', shortName: 'Ezra', testament: 'OT', chapters: 10, aliases: ['Ezr']),
  BibleBook(id: 'NEH', name: 'Nehemiah', shortName: 'Neh', testament: 'OT', chapters: 13, aliases: ['Ne']),
  BibleBook(id: 'EST', name: 'Esther', shortName: 'Esth', testament: 'OT', chapters: 10, aliases: ['Est']),
  BibleBook(id: 'JOB', name: 'Job', shortName: 'Job', testament: 'OT', chapters: 42, aliases: ['Jb']),
  BibleBook(id: 'PSA', name: 'Psalms', shortName: 'Ps', testament: 'OT', chapters: 150, aliases: ['Psalm', 'Psa', 'Pss']),
  BibleBook(id: 'PRO', name: 'Proverbs', shortName: 'Prov', testament: 'OT', chapters: 31, aliases: ['Pro', 'Pr']),
  BibleBook(id: 'ECC', name: 'Ecclesiastes', shortName: 'Eccles', testament: 'OT', chapters: 12, aliases: ['Ecc', 'Ec']),
  BibleBook(id: 'SNG', name: 'Song of Songs', shortName: 'Song', testament: 'OT', chapters: 8, aliases: ['Song of Solomon', 'Sng', 'So', 'Canticles']),
  BibleBook(id: 'ISA', name: 'Isaiah', shortName: 'Isa', testament: 'OT', chapters: 66, aliases: ['Is']),
  BibleBook(id: 'JER', name: 'Jeremiah', shortName: 'Jer', testament: 'OT', chapters: 52, aliases: ['Je']),
  BibleBook(id: 'LAM', name: 'Lamentations', shortName: 'Lam', testament: 'OT', chapters: 5, aliases: ['La']),
  BibleBook(id: 'EZK', name: 'Ezekiel', shortName: 'Ezek', testament: 'OT', chapters: 48, aliases: ['Eze', 'Ezk']),
  BibleBook(id: 'DAN', name: 'Daniel', shortName: 'Dan', testament: 'OT', chapters: 12, aliases: ['Da', 'Dn']),
  BibleBook(id: 'HOS', name: 'Hosea', shortName: 'Hos', testament: 'OT', chapters: 14, aliases: ['Ho']),
  BibleBook(id: 'JOL', name: 'Joel', shortName: 'Joel', testament: 'OT', chapters: 3, aliases: ['Jol', 'Jl']),
  BibleBook(id: 'AMO', name: 'Amos', shortName: 'Amos', testament: 'OT', chapters: 9, aliases: ['Amo', 'Am']),
  BibleBook(id: 'OBA', name: 'Obadiah', shortName: 'Obad', testament: 'OT', chapters: 1, aliases: ['Oba', 'Ob']),
  BibleBook(id: 'JON', name: 'Jonah', shortName: 'Jonah', testament: 'OT', chapters: 4, aliases: ['Jon']),
  BibleBook(id: 'MIC', name: 'Micah', shortName: 'Mic', testament: 'OT', chapters: 7, aliases: ['Mi']),
  BibleBook(id: 'NAM', name: 'Nahum', shortName: 'Nah', testament: 'OT', chapters: 3, aliases: ['Nam', 'Na']),
  BibleBook(id: 'HAB', name: 'Habakkuk', shortName: 'Hab', testament: 'OT', chapters: 3, aliases: []),
  BibleBook(id: 'ZEP', name: 'Zephaniah', shortName: 'Zeph', testament: 'OT', chapters: 3, aliases: ['Zep']),
  BibleBook(id: 'HAG', name: 'Haggai', shortName: 'Hag', testament: 'OT', chapters: 2, aliases: ['Hg']),
  BibleBook(id: 'ZEC', name: 'Zechariah', shortName: 'Zech', testament: 'OT', chapters: 14, aliases: ['Zec']),
  BibleBook(id: 'MAL', name: 'Malachi', shortName: 'Mal', testament: 'OT', chapters: 4, aliases: ['Ml']),
  BibleBook(id: 'MAT', name: 'Matthew', shortName: 'Matt', testament: 'NT', chapters: 28, aliases: ['Mat', 'Mt']),
  BibleBook(id: 'MRK', name: 'Mark', shortName: 'Mark', testament: 'NT', chapters: 16, aliases: ['Mrk', 'Mk']),
  BibleBook(id: 'LUK', name: 'Luke', shortName: 'Luke', testament: 'NT', chapters: 24, aliases: ['Luk', 'Lk']),
  BibleBook(id: 'JHN', name: 'John', shortName: 'John', testament: 'NT', chapters: 21, aliases: ['Jhn', 'Jn']),
  BibleBook(id: 'ACT', name: 'Acts', shortName: 'Acts', testament: 'NT', chapters: 28, aliases: ['Act', 'Ac']),
  BibleBook(id: 'ROM', name: 'Romans', shortName: 'Rom', testament: 'NT', chapters: 16, aliases: ['Ro', 'Rm']),
  BibleBook(id: '1CO', name: '1 Corinthians', shortName: '1 Cor', testament: 'NT', chapters: 16, aliases: ['1 Co']),
  BibleBook(id: '2CO', name: '2 Corinthians', shortName: '2 Cor', testament: 'NT', chapters: 13, aliases: ['2 Co']),
  BibleBook(id: 'GAL', name: 'Galatians', shortName: 'Gal', testament: 'NT', chapters: 6, aliases: ['Ga']),
  BibleBook(id: 'EPH', name: 'Ephesians', shortName: 'Eph', testament: 'NT', chapters: 6, aliases: ['Ep']),
  BibleBook(id: 'PHP', name: 'Philippians', shortName: 'Phil', testament: 'NT', chapters: 4, aliases: ['Php', 'Pp']),
  BibleBook(id: 'COL', name: 'Colossians', shortName: 'Col', testament: 'NT', chapters: 4, aliases: ['Co']),
  BibleBook(id: '1TH', name: '1 Thessalonians', shortName: '1 Thess', testament: 'NT', chapters: 5, aliases: ['1 Th']),
  BibleBook(id: '2TH', name: '2 Thessalonians', shortName: '2 Thess', testament: 'NT', chapters: 3, aliases: ['2 Th']),
  BibleBook(id: '1TI', name: '1 Timothy', shortName: '1 Tim', testament: 'NT', chapters: 6, aliases: ['1 Ti']),
  BibleBook(id: '2TI', name: '2 Timothy', shortName: '2 Tim', testament: 'NT', chapters: 4, aliases: ['2 Ti']),
  BibleBook(id: 'TIT', name: 'Titus', shortName: 'Titus', testament: 'NT', chapters: 3, aliases: ['Tit']),
  BibleBook(id: 'PHM', name: 'Philemon', shortName: 'Phlm', testament: 'NT', chapters: 1, aliases: ['Phm']),
  BibleBook(id: 'HEB', name: 'Hebrews', shortName: 'Heb', testament: 'NT', chapters: 13, aliases: []),
  BibleBook(id: 'JAS', name: 'James', shortName: 'Jas', testament: 'NT', chapters: 5, aliases: ['Jm']),
  BibleBook(id: '1PE', name: '1 Peter', shortName: '1 Pet', testament: 'NT', chapters: 5, aliases: ['1 Pe', '1 Pt']),
  BibleBook(id: '2PE', name: '2 Peter', shortName: '2 Pet', testament: 'NT', chapters: 3, aliases: ['2 Pe', '2 Pt']),
  BibleBook(id: '1JN', name: '1 John', shortName: '1 John', testament: 'NT', chapters: 5, aliases: ['1 Jhn', '1 Jn']),
  BibleBook(id: '2JN', name: '2 John', shortName: '2 John', testament: 'NT', chapters: 1, aliases: ['2 Jhn', '2 Jn']),
  BibleBook(id: '3JN', name: '3 John', shortName: '3 John', testament: 'NT', chapters: 1, aliases: ['3 Jhn', '3 Jn']),
  BibleBook(id: 'JUD', name: 'Jude', shortName: 'Jude', testament: 'NT', chapters: 1, aliases: ['Jud']),
  BibleBook(id: 'REV', name: 'Revelation', shortName: 'Rev', testament: 'NT', chapters: 22, aliases: ['Re', 'Apocalypse']),
];
