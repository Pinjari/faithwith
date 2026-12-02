import 'dart:convert';

typedef JsonMap = Map<String, dynamic>;

class BibleFormatException implements Exception {
  const BibleFormatException(this.message);
  final String message;

  @override
  String toString() => 'BibleFormatException: $message';
}

class BibleFeatureDisabledException implements Exception {
  const BibleFeatureDisabledException();
  @override
  String toString() => 'BibleFeatureDisabledException: Bible reader is disabled.';
}

class BibleNotFoundException implements Exception {
  const BibleNotFoundException([this.message = 'Passage not found.']);
  final String message;
  @override
  String toString() => 'BibleNotFoundException: $message';
}

class BibleRateLimitException implements Exception {
  const BibleRateLimitException({this.retryAfterSeconds = 60});
  final int retryAfterSeconds;
  @override
  String toString() =>
      'BibleRateLimitException: retry after ${retryAfterSeconds}s';
}

class BibleOfflineNotAllowedException implements Exception {
  const BibleOfflineNotAllowedException();
  @override
  String toString() =>
      'BibleOfflineNotAllowedException: Offline download is not allowed for this translation.';
}

class BibleDownloadLimitException implements Exception {
  const BibleDownloadLimitException();
  @override
  String toString() =>
      'BibleDownloadLimitException: Daily download limit reached.';
}

class BibleAnnotationLimitException implements Exception {
  const BibleAnnotationLimitException();
  @override
  String toString() =>
      'BibleAnnotationLimitException: Maximum annotation limit reached.';
}

String _reqString(JsonMap json, String key) {
  final value = json[key];
  if (value is String && value.isNotEmpty) return value;
  throw BibleFormatException('Missing or invalid string "$key"');
}

String _optString(JsonMap json, String key, [String fallback = '']) {
  final value = json[key];
  return value is String ? value : fallback;
}

int _reqInt(JsonMap json, String key) {
  final value = json[key];
  if (value is int) return value;
  if (value is num) return value.toInt();
  throw BibleFormatException('Missing or invalid int "$key"');
}

int? _optInt(JsonMap json, String key) {
  final value = json[key];
  if (value is int) return value;
  if (value is num) return value.toInt();
  return null;
}

JsonMap _asMap(Object? raw, String context) {
  if (raw is JsonMap) return raw;
  if (raw is Map) return Map<String, dynamic>.from(raw);
  throw BibleFormatException('Expected object for $context');
}

List<dynamic> _asList(Object? raw, String context) {
  if (raw is List) return raw;
  throw BibleFormatException('Expected list for $context');
}

class BibleLicense {
  const BibleLicense({
    required this.kind,
    required this.attribution,
    this.url,
  });

  final String kind;
  final String attribution;
  final String? url;

  bool get isLicensed => kind == 'licensed';

  bool get requiresAttributionOnShare =>
      kind == 'cc_by' || kind == 'cc_by_sa' || kind == 'licensed';

  String get displayLabel => isLicensed ? 'Licensed' : 'Public domain';

  factory BibleLicense.fromJson(JsonMap json) => BibleLicense(
    kind: _reqString(json, 'kind'),
    attribution: _optString(json, 'attribution'),
    url: json['url'] is String ? json['url'] as String : null,
  );

  JsonMap toJson() => {
    'kind': kind,
    'attribution': attribution,
    if (url != null) 'url': url,
  };
}

class BibleOffline {
  const BibleOffline({
    required this.allowed,
    this.bytes,
    this.sha256,
  });

  final bool allowed;
  final int? bytes;
  final String? sha256;

  factory BibleOffline.fromJson(JsonMap json) {
    final allowed = json['allowed'];
    if (allowed is! bool) {
      throw const BibleFormatException('Missing or invalid bool "allowed"');
    }
    return BibleOffline(
      allowed: allowed,
      bytes: _optInt(json, 'bytes'),
      sha256: json['sha256'] is String ? json['sha256'] as String : null,
    );
  }

  JsonMap toJson() => {
    'allowed': allowed,
    if (bytes != null) 'bytes': bytes,
    if (sha256 != null) 'sha256': sha256,
  };
}

class BibleBook {
  const BibleBook({
    required this.id,
    required this.name,
    required this.shortName,
    required this.testament,
    required this.chapters,
    this.aliases = const [],
  });

  final String id;
  final String name;
  final String shortName;
  final String testament;
  final int chapters;
  final List<String> aliases;

  bool get isOldTestament => testament == 'OT';

  factory BibleBook.fromJson(JsonMap json) {
    final rawAliases = json['aliases'];
    final aliases = rawAliases is List
        ? rawAliases.whereType<String>().toList(growable: false)
        : const <String>[];
    return BibleBook(
      id: _reqString(json, 'id'),
      name: _reqString(json, 'name'),
      shortName: _optString(json, 'shortName', _reqString(json, 'name')),
      testament: _optString(json, 'testament', 'OT'),
      chapters: _reqInt(json, 'chapters'),
      aliases: aliases,
    );
  }

  JsonMap toJson() => {
    'id': id,
    'name': name,
    'shortName': shortName,
    'testament': testament,
    'chapters': chapters,
    'aliases': aliases,
  };
}

class BibleVersion {
  const BibleVersion({
    required this.id,
    required this.abbreviation,
    required this.name,
    required this.language,
    required this.direction,
    required this.edition,
    required this.license,
    required this.offline,
    required this.books,
  });

  final String id;
  final String abbreviation;
  final String name;
  final String language;
  final String direction;
  final String edition;
  final BibleLicense license;
  final BibleOffline offline;
  final List<BibleBook> books;

  bool get isRtl => direction.toLowerCase() == 'rtl';

  BibleBook? bookById(String bookId) {
    for (final book in books) {
      if (book.id == bookId) return book;
    }
    return null;
  }

  factory BibleVersion.fromJson(JsonMap json) {
    final rawBooks = _asList(json['books'], 'version.books');
    return BibleVersion(
      id: _reqString(json, 'id'),
      abbreviation: _reqString(json, 'abbreviation'),
      name: _reqString(json, 'name'),
      language: _optString(json, 'language', 'en'),
      direction: _optString(json, 'direction', 'ltr'),
      edition: _reqString(json, 'edition'),
      license: BibleLicense.fromJson(_asMap(json['license'], 'version.license')),
      offline: BibleOffline.fromJson(_asMap(json['offline'], 'version.offline')),
      books: rawBooks
          .map((e) => BibleBook.fromJson(_asMap(e, 'book')))
          .toList(growable: false),
    );
  }

  JsonMap toJson() => {
    'id': id,
    'abbreviation': abbreviation,
    'name': name,
    'language': language,
    'direction': direction,
    'edition': edition,
    'license': license.toJson(),
    'offline': offline.toJson(),
    'books': [for (final b in books) b.toJson()],
  };
}

class BibleVersionsCatalog {
  const BibleVersionsCatalog({
    this.defaultVersionId,
    this.defaultsByLanguage = const {},
    required this.versions,
  });

  final String? defaultVersionId;
  final Map<String, String> defaultsByLanguage;
  final List<BibleVersion> versions;

  BibleVersion? versionById(String? id) {
    if (id == null) return null;
    for (final v in versions) {
      if (v.id == id) return v;
    }
    return null;
  }

  String? defaultForLanguage(String? language) {
    if (language != null) {
      final exact = defaultsByLanguage[language];
      if (exact != null && versionById(exact) != null) return exact;
      final base = language.split(RegExp(r'[-_]')).first.toLowerCase();
      final byBase = defaultsByLanguage[base];
      if (byBase != null && versionById(byBase) != null) return byBase;
    }
    if (defaultVersionId != null && versionById(defaultVersionId) != null) {
      return defaultVersionId;
    }
    return versions.isNotEmpty ? versions.first.id : null;
  }

  factory BibleVersionsCatalog.fromJson(JsonMap json) {
    final rawVersions = _asList(json['versions'], 'versions');
    final rawDefaults = json['defaultsByLanguage'];
    final defaults = <String, String>{};
    if (rawDefaults is Map) {
      for (final entry in rawDefaults.entries) {
        if (entry.key is String && entry.value is String) {
          defaults[entry.key as String] = entry.value as String;
        }
      }
    }
    return BibleVersionsCatalog(
      defaultVersionId: json['defaultVersionId'] is String
          ? json['defaultVersionId'] as String
          : null,
      defaultsByLanguage: defaults,
      versions: rawVersions
          .map((e) => BibleVersion.fromJson(_asMap(e, 'version')))
          .toList(growable: false),
    );
  }

  JsonMap toJson() => {
    'defaultVersionId': defaultVersionId,
    'defaultsByLanguage': defaultsByLanguage,
    'versions': [for (final v in versions) v.toJson()],
  };
}

class BibleWjRange {
  const BibleWjRange(this.start, this.end);
  final int start;
  final int end;

  factory BibleWjRange.fromJson(Object? raw) {
    final list = _asList(raw, 'wj');
    if (list.length < 2 || list[0] is! num || list[1] is! num) {
      throw const BibleFormatException('Invalid wj range');
    }
    return BibleWjRange((list[0] as num).toInt(), (list[1] as num).toInt());
  }

  List<int> toJson() => [start, end];
}

class BibleVerseItem {
  const BibleVerseItem({
    required this.v,
    required this.text,
    this.cont = false,
    this.wj = const [],
  });

  final int v;
  final String text;
  final bool cont;
  final List<BibleWjRange> wj;

  factory BibleVerseItem.fromJson(JsonMap json) {
    final rawWj = json['wj'];
    return BibleVerseItem(
      v: _reqInt(json, 'v'),
      text: _optString(json, 'text'),
      cont: json['cont'] == true,
      wj: rawWj is List
          ? rawWj.map(BibleWjRange.fromJson).toList(growable: false)
          : const [],
    );
  }

  JsonMap toJson() => {
    'v': v,
    'text': text,
    if (cont) 'cont': true,
    if (wj.isNotEmpty) 'wj': [for (final r in wj) r.toJson()],
  };
}

enum BibleBlockType { heading, paragraph, poetry, breakBlock }

class BibleBlock {
  const BibleBlock._({
    required this.type,
    this.text,
    this.indent = 1,
    this.items = const [],
  });

  const BibleBlock.heading(String text)
    : this._(type: BibleBlockType.heading, text: text);

  const BibleBlock.paragraph(List<BibleVerseItem> items)
    : this._(type: BibleBlockType.paragraph, items: items);

  const BibleBlock.poetry({
    required int indent,
    required List<BibleVerseItem> items,
  }) : this._(type: BibleBlockType.poetry, indent: indent, items: items);

  const BibleBlock.breakBlock() : this._(type: BibleBlockType.breakBlock);

  final BibleBlockType type;
  final String? text;
  final int indent;
  final List<BibleVerseItem> items;

  factory BibleBlock.fromJson(JsonMap json) {
    final type = _reqString(json, 'type');
    switch (type) {
      case 'heading':
        return BibleBlock.heading(_optString(json, 'text'));
      case 'break':
        return const BibleBlock.breakBlock();
      case 'paragraph':
        final rawItems = _asList(json['items'], 'paragraph.items');
        return BibleBlock.paragraph(
          rawItems
              .map((e) => BibleVerseItem.fromJson(_asMap(e, 'verseItem')))
              .toList(growable: false),
        );
      case 'poetry':
        final rawItems = _asList(json['items'], 'poetry.items');
        return BibleBlock.poetry(
          indent: (_optInt(json, 'indent') ?? 1).clamp(1, 3),
          items: rawItems
              .map((e) => BibleVerseItem.fromJson(_asMap(e, 'verseItem')))
              .toList(growable: false),
        );
      default:
        throw BibleFormatException('Unknown block type "$type"');
    }
  }

  JsonMap toJson() => switch (type) {
    BibleBlockType.heading => {'type': 'heading', 'text': text ?? ''},
    BibleBlockType.breakBlock => {'type': 'break'},
    BibleBlockType.paragraph => {
      'type': 'paragraph',
      'items': [for (final i in items) i.toJson()],
    },
    BibleBlockType.poetry => {
      'type': 'poetry',
      'indent': indent,
      'items': [for (final i in items) i.toJson()],
    },
  };
}

class BibleChapterRef {
  const BibleChapterRef({required this.book, required this.chapter});
  final String book;
  final int chapter;

  factory BibleChapterRef.fromJson(JsonMap json) => BibleChapterRef(
    book: _reqString(json, 'book'),
    chapter: _reqInt(json, 'chapter'),
  );

  JsonMap toJson() => {'book': book, 'chapter': chapter};

  @override
  bool operator ==(Object other) =>
      other is BibleChapterRef && other.book == book && other.chapter == chapter;

  @override
  int get hashCode => Object.hash(book, chapter);
}

class BibleChapter {
  const BibleChapter({
    required this.version,
    required this.edition,
    required this.book,
    required this.bookName,
    required this.chapter,
    required this.blocks,
    required this.verses,
    required this.attribution,
    this.prev,
    this.next,
    this.etag,
    this.isStale = false,
  });

  final String version;
  final String edition;
  final String book;
  final String bookName;
  final int chapter;
  final List<BibleBlock> blocks;
  final Map<int, String> verses;
  final String attribution;
  final BibleChapterRef? prev;
  final BibleChapterRef? next;
  final String? etag;
  final bool isStale;

  BibleChapter copyWith({
    BibleChapterRef? prev,
    BibleChapterRef? next,
    String? etag,
    bool? isStale,
  }) => BibleChapter(
    version: version,
    edition: edition,
    book: book,
    bookName: bookName,
    chapter: chapter,
    blocks: blocks,
    verses: verses,
    attribution: attribution,
    prev: prev ?? this.prev,
    next: next ?? this.next,
    etag: etag ?? this.etag,
    isStale: isStale ?? this.isStale,
  );

  factory BibleChapter.fromJson(JsonMap json, {String? etag, bool isStale = false}) {
    final rawBlocks = _asList(json['blocks'], 'chapter.blocks');
    final rawVerses = _asMap(json['verses'], 'chapter.verses');
    final verses = <int, String>{};
    for (final entry in rawVerses.entries) {
      final verseNum = int.tryParse(entry.key);
      if (verseNum == null || verseNum < 1 || entry.value is! String) {
        throw const BibleFormatException('Invalid verse entry in chapter.verses');
      }
      verses[verseNum] = entry.value as String;
    }
    return BibleChapter(
      version: _reqString(json, 'version'),
      edition: _reqString(json, 'edition'),
      book: _reqString(json, 'book'),
      bookName: _reqString(json, 'bookName'),
      chapter: _reqInt(json, 'chapter'),
      blocks: rawBlocks
          .map((e) => BibleBlock.fromJson(_asMap(e, 'block')))
          .toList(growable: false),
      verses: verses,
      attribution: _optString(json, 'attribution'),
      prev: json['prev'] == null
          ? null
          : BibleChapterRef.fromJson(_asMap(json['prev'], 'chapter.prev')),
      next: json['next'] == null
          ? null
          : BibleChapterRef.fromJson(_asMap(json['next'], 'chapter.next')),
      etag: etag ?? (json['etag'] is String ? json['etag'] as String : null),
      isStale: isStale,
    );
  }

  JsonMap toJson() => {
    'version': version,
    'edition': edition,
    'book': book,
    'bookName': bookName,
    'chapter': chapter,
    'blocks': [for (final b in blocks) b.toJson()],
    'verses': {for (final e in verses.entries) e.key.toString(): e.value},
    'attribution': attribution,
    'prev': prev?.toJson(),
    'next': next?.toJson(),
    if (etag != null) 'etag': etag,
  };
}

class BibleRef {
  const BibleRef({
    this.versionId,
    required this.book,
    required this.chapter,
    this.verse,
    this.verseEnd,
  });

  final String? versionId;
  final String book;
  final int chapter;
  final int? verse;
  final int? verseEnd;

  factory BibleRef.fromJson(JsonMap json) => BibleRef(
    versionId: json['versionId'] is String ? json['versionId'] as String : null,
    book: _reqString(json, 'book'),
    chapter: _reqInt(json, 'chapter'),
    verse: _optInt(json, 'verse'),
    verseEnd: _optInt(json, 'verseEnd'),
  );

  JsonMap toJson() => {
    if (versionId != null) 'versionId': versionId,
    'book': book,
    'chapter': chapter,
    if (verse != null) 'verse': verse,
    if (verseEnd != null) 'verseEnd': verseEnd,
  };

  @override
  bool operator ==(Object other) =>
      other is BibleRef &&
      other.versionId == versionId &&
      other.book == book &&
      other.chapter == chapter &&
      other.verse == verse &&
      other.verseEnd == verseEnd;

  @override
  int get hashCode => Object.hash(versionId, book, chapter, verse, verseEnd);
}

class BibleSearchHit {
  const BibleSearchHit({
    required this.book,
    required this.chapter,
    required this.verse,
    required this.text,
    required this.snippet,
  });

  final String book;
  final int chapter;
  final int verse;
  final String text;
  final String snippet;

  factory BibleSearchHit.fromJson(JsonMap json) => BibleSearchHit(
    book: _reqString(json, 'book'),
    chapter: _reqInt(json, 'chapter'),
    verse: _reqInt(json, 'verse'),
    text: _optString(json, 'text'),
    snippet: _optString(json, 'snippet', _optString(json, 'text')),
  );
}

class BibleSearchPage {
  const BibleSearchPage({
    required this.query,
    this.reference,
    required this.results,
    this.nextCursor,
  });

  final String query;
  final BibleRef? reference;
  final List<BibleSearchHit> results;
  final String? nextCursor;

  factory BibleSearchPage.fromJson(JsonMap json) {
    final rawResults = _asList(json['results'], 'search.results');
    return BibleSearchPage(
      query: _optString(json, 'query'),
      reference: json['reference'] == null
          ? null
          : BibleRef.fromJson(_asMap(json['reference'], 'search.reference')),
      results: rawResults
          .map((e) => BibleSearchHit.fromJson(_asMap(e, 'searchHit')))
          .toList(growable: false),
      nextCursor: json['nextCursor'] is String
          ? json['nextCursor'] as String
          : null,
    );
  }
}

enum BibleAnnotationKind { highlight, bookmark, note }

enum BibleHighlightColor { yellow, green, blue, pink, purple }

class BibleAnnotation {
  const BibleAnnotation({
    required this.id,
    required this.kind,
    required this.book,
    required this.chapter,
    required this.verseStart,
    required this.verseEnd,
    required this.versionId,
    this.color,
    this.note,
    required this.updatedAt,
    this.deleted = false,
  });

  final String id;
  final BibleAnnotationKind kind;
  final String book;
  final int chapter;
  final int verseStart;
  final int verseEnd;
  final String versionId;
  final BibleHighlightColor? color;
  final String? note;
  final int updatedAt;
  final bool deleted;

  BibleAnnotation copyWith({
    BibleHighlightColor? color,
    bool clearColor = false,
    String? note,
    bool clearNote = false,
    int? updatedAt,
    bool? deleted,
  }) => BibleAnnotation(
    id: id,
    kind: kind,
    book: book,
    chapter: chapter,
    verseStart: verseStart,
    verseEnd: verseEnd,
    versionId: versionId,
    color: clearColor ? null : (color ?? this.color),
    note: clearNote ? null : (note ?? this.note),
    updatedAt: updatedAt ?? this.updatedAt,
    deleted: deleted ?? this.deleted,
  );

  bool coversVerse(int verse) => verse >= verseStart && verse <= verseEnd;

  factory BibleAnnotation.fromJson(JsonMap json) {
    final kindStr = _reqString(json, 'kind');
    final kind = BibleAnnotationKind.values.firstWhere(
      (k) => k.name == kindStr,
      orElse: () => throw BibleFormatException('Invalid annotation kind "$kindStr"'),
    );
    final colorStr = json['color'];
    BibleHighlightColor? color;
    if (colorStr is String) {
      color = BibleHighlightColor.values.firstWhere(
        (c) => c.name == colorStr,
        orElse: () => BibleHighlightColor.yellow,
      );
    }
    return BibleAnnotation(
      id: _reqString(json, 'id').toLowerCase(),
      kind: kind,
      book: _reqString(json, 'book'),
      chapter: _reqInt(json, 'chapter'),
      verseStart: _reqInt(json, 'verseStart'),
      verseEnd: _reqInt(json, 'verseEnd'),
      versionId: _reqString(json, 'versionId'),
      color: color,
      note: json['note'] is String ? json['note'] as String : null,
      updatedAt: _reqInt(json, 'updatedAt'),
      deleted: json['deleted'] == true,
    );
  }

  JsonMap toJson() => {
    'id': id,
    'kind': kind.name,
    'book': book,
    'chapter': chapter,
    'verseStart': verseStart,
    'verseEnd': verseEnd,
    'versionId': versionId,
    'color': color?.name,
    'note': note,
    'updatedAt': updatedAt,
    'deleted': deleted,
  };
}

enum BibleLineSpacing { compact, normal, relaxed }

enum BibleReadingTheme { system, light, sepia, dark }

class BibleReaderSettings {
  const BibleReaderSettings({
    this.versionId,
    this.fontSize = 18.0,
    this.lineSpacing = BibleLineSpacing.normal,
    this.serif = true,
    this.theme = BibleReadingTheme.system,
    this.showVerseNumbers = true,
    this.showRedLetters = true,
    this.showHeadings = true,
    this.versePerLine = false,
    this.parallelVersionId,
  });

  final String? versionId;
  final double fontSize;
  final BibleLineSpacing lineSpacing;
  final bool serif;
  final BibleReadingTheme theme;
  final bool showVerseNumbers;
  final bool showRedLetters;
  final bool showHeadings;
  final bool versePerLine;
  final String? parallelVersionId;

  double get lineHeight => switch (lineSpacing) {
    BibleLineSpacing.compact => 1.38,
    BibleLineSpacing.normal => 1.56,
    BibleLineSpacing.relaxed => 1.78,
  };

  BibleReaderSettings copyWith({
    String? versionId,
    bool clearVersionId = false,
    double? fontSize,
    BibleLineSpacing? lineSpacing,
    bool? serif,
    BibleReadingTheme? theme,
    bool? showVerseNumbers,
    bool? showRedLetters,
    bool? showHeadings,
    bool? versePerLine,
    String? parallelVersionId,
    bool clearParallelVersionId = false,
  }) => BibleReaderSettings(
    versionId: clearVersionId ? null : (versionId ?? this.versionId),
    fontSize: (fontSize ?? this.fontSize).clamp(14.0, 32.0),
    lineSpacing: lineSpacing ?? this.lineSpacing,
    serif: serif ?? this.serif,
    theme: theme ?? this.theme,
    showVerseNumbers: showVerseNumbers ?? this.showVerseNumbers,
    showRedLetters: showRedLetters ?? this.showRedLetters,
    showHeadings: showHeadings ?? this.showHeadings,
    versePerLine: versePerLine ?? this.versePerLine,
    parallelVersionId: clearParallelVersionId
        ? null
        : (parallelVersionId ?? this.parallelVersionId),
  );

  factory BibleReaderSettings.fromJson(JsonMap json) {
    final spacingStr = json['lineSpacing'] as String?;
    final themeStr = json['theme'] as String?;
    return BibleReaderSettings(
      versionId: json['versionId'] is String ? json['versionId'] as String : null,
      fontSize: ((json['fontSize'] as num?)?.toDouble() ?? 18.0).clamp(14.0, 32.0),
      lineSpacing: BibleLineSpacing.values.firstWhere(
        (e) => e.name == spacingStr,
        orElse: () => BibleLineSpacing.normal,
      ),
      serif: json['serif'] is bool ? json['serif'] as bool : true,
      theme: BibleReadingTheme.values.firstWhere(
        (e) => e.name == themeStr,
        orElse: () => BibleReadingTheme.system,
      ),
      showVerseNumbers: json['showVerseNumbers'] is bool
          ? json['showVerseNumbers'] as bool
          : true,
      showRedLetters: json['showRedLetters'] is bool
          ? json['showRedLetters'] as bool
          : true,
      showHeadings: json['showHeadings'] is bool
          ? json['showHeadings'] as bool
          : true,
      versePerLine: json['versePerLine'] == true,
      parallelVersionId: json['parallelVersionId'] is String
          ? json['parallelVersionId'] as String
          : null,
    );
  }

  JsonMap toJson() => {
    if (versionId != null) 'versionId': versionId,
    'fontSize': fontSize,
    'lineSpacing': lineSpacing.name,
    'serif': serif,
    'theme': theme.name,
    'showVerseNumbers': showVerseNumbers,
    'showRedLetters': showRedLetters,
    'showHeadings': showHeadings,
    'versePerLine': versePerLine,
    if (parallelVersionId != null) 'parallelVersionId': parallelVersionId,
  };
}

class BibleHistoryEntry {
  const BibleHistoryEntry({
    required this.versionId,
    required this.book,
    required this.chapter,
    required this.readAt,
  });

  final String versionId;
  final String book;
  final int chapter;
  final int readAt;

  factory BibleHistoryEntry.fromJson(JsonMap json) => BibleHistoryEntry(
    versionId: _reqString(json, 'versionId'),
    book: _reqString(json, 'book'),
    chapter: _reqInt(json, 'chapter'),
    readAt: _optInt(json, 'readAt') ?? 0,
  );

  JsonMap toJson() => {
    'versionId': versionId,
    'book': book,
    'chapter': chapter,
    'readAt': readAt,
  };
}

class BibleReadingState {
  const BibleReadingState({
    this.lastRead,
    this.settings = const BibleReaderSettings(),
    this.history = const [],
    this.offlineOfferSeen = false,
  });

  final BibleRef? lastRead;
  final BibleReaderSettings settings;
  final List<BibleHistoryEntry> history;
  final bool offlineOfferSeen;

  BibleReadingState copyWith({
    BibleRef? lastRead,
    bool clearLastRead = false,
    BibleReaderSettings? settings,
    List<BibleHistoryEntry>? history,
    bool? offlineOfferSeen,
  }) => BibleReadingState(
    lastRead: clearLastRead ? null : (lastRead ?? this.lastRead),
    settings: settings ?? this.settings,
    history: history ?? this.history,
    offlineOfferSeen: offlineOfferSeen ?? this.offlineOfferSeen,
  );

  factory BibleReadingState.fromJson(JsonMap json) {
    final rawHistory = json['history'];
    return BibleReadingState(
      lastRead: json['lastRead'] is Map
          ? BibleRef.fromJson(_asMap(json['lastRead'], 'state.lastRead'))
          : null,
      settings: json['settings'] is Map
          ? BibleReaderSettings.fromJson(
              _asMap(json['settings'], 'state.settings'),
            )
          : const BibleReaderSettings(),
      history: rawHistory is List
          ? rawHistory
                .whereType<Map>()
                .map((e) => BibleHistoryEntry.fromJson(Map<String, dynamic>.from(e)))
                .toList(growable: false)
          : const [],
      offlineOfferSeen: json['offlineOfferSeen'] == true,
    );
  }

  JsonMap toJson() => {
    'lastRead': lastRead?.toJson(),
    'settings': settings.toJson(),
    'history': [for (final h in history) h.toJson()],
    'offlineOfferSeen': offlineOfferSeen,
  };

  JsonMap toServerJson() => {
    'lastRead': lastRead == null
        ? null
        : {
            'versionId': lastRead!.versionId ?? 'BSB',
            'book': lastRead!.book,
            'chapter': lastRead!.chapter,
            'verse': lastRead!.verse ?? 1,
          },
    'settings': settings.toJson(),
  };
}

class BiblePlan {
  const BiblePlan({
    required this.id,
    required this.title,
    required this.days,
    required this.description,
    required this.readings,
  });

  final String id;
  final String title;
  final int days;
  final String description;
  final List<List<BibleChapterRef>> readings;

  factory BiblePlan.fromJson(JsonMap json) {
    final rawReadings = _asList(json['readings'], 'plan.readings');
    return BiblePlan(
      id: _reqString(json, 'id'),
      title: _reqString(json, 'title'),
      days: _reqInt(json, 'days'),
      description: _optString(json, 'description'),
      readings: rawReadings
          .map(
            (day) => _asList(day, 'plan.day')
                .map((r) => BibleChapterRef.fromJson(_asMap(r, 'plan.reading')))
                .toList(growable: false),
          )
          .toList(growable: false),
    );
  }

  JsonMap toJson() => {
    'id': id,
    'title': title,
    'days': days,
    'description': description,
    'readings': [
      for (final day in readings) [for (final r in day) r.toJson()],
    ],
  };
}

class BiblePlanProgress {
  const BiblePlanProgress({
    required this.planId,
    required this.startedOn,
    required this.completedDays,
    required this.updatedAt,
  });

  final String planId;
  final String startedOn;
  final List<int> completedDays;
  final int updatedAt;

  BiblePlanProgress copyWith({
    String? startedOn,
    List<int>? completedDays,
    int? updatedAt,
  }) => BiblePlanProgress(
    planId: planId,
    startedOn: startedOn ?? this.startedOn,
    completedDays: completedDays ?? this.completedDays,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  factory BiblePlanProgress.fromJson(JsonMap json) {
    final rawDays = _asList(json['completedDays'], 'progress.completedDays');
    return BiblePlanProgress(
      planId: _reqString(json, 'planId'),
      startedOn: _reqString(json, 'startedOn'),
      completedDays: rawDays
          .map((e) => (e as num).toInt())
          .toList(growable: false),
      updatedAt: _optInt(json, 'updatedAt') ?? 0,
    );
  }

  JsonMap toJson() => {
    'planId': planId,
    'startedOn': startedOn,
    'completedDays': completedDays,
    'updatedAt': updatedAt,
  };
}

class BibleInstalledInfo {
  const BibleInstalledInfo({
    required this.versionId,
    required this.edition,
    required this.sha256,
    required this.bytes,
    required this.installedAt,
  });

  final String versionId;
  final String edition;
  final String sha256;
  final int bytes;
  final int installedAt;

  factory BibleInstalledInfo.fromJson(JsonMap json) => BibleInstalledInfo(
    versionId: _reqString(json, 'versionId'),
    edition: _reqString(json, 'edition'),
    sha256: _reqString(json, 'sha256'),
    bytes: _reqInt(json, 'bytes'),
    installedAt: _reqInt(json, 'installedAt'),
  );

  JsonMap toJson() => {
    'versionId': versionId,
    'edition': edition,
    'sha256': sha256,
    'bytes': bytes,
    'installedAt': installedAt,
  };
}

BibleChapter parseChapterJsonString(String raw, {String? etag, bool isStale = false}) {
  final decoded = jsonDecode(raw);
  return BibleChapter.fromJson(
    _asMap(decoded, 'chapter'),
    etag: etag,
    isStale: isStale,
  );
}
