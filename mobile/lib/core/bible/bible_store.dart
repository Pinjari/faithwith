import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'bible_models.dart';
import 'bible_reference_parser.dart';

class BiblePendingSync {
  const BiblePendingSync({
    this.annotations = const [],
    this.stateDirty = false,
    this.history = const [],
    this.planProgress = const [],
    this.deletedPlanIds = const [],
    this.annotationWatermark = 0,
  });

  final List<BibleAnnotation> annotations;
  final bool stateDirty;
  final List<BibleHistoryEntry> history;
  final List<BiblePlanProgress> planProgress;
  final List<String> deletedPlanIds;
  final int annotationWatermark;

  bool get isEmpty =>
      annotations.isEmpty &&
      !stateDirty &&
      history.isEmpty &&
      planProgress.isEmpty &&
      deletedPlanIds.isEmpty;

  BiblePendingSync copyWith({
    List<BibleAnnotation>? annotations,
    bool? stateDirty,
    List<BibleHistoryEntry>? history,
    List<BiblePlanProgress>? planProgress,
    List<String>? deletedPlanIds,
    int? annotationWatermark,
  }) => BiblePendingSync(
    annotations: annotations ?? this.annotations,
    stateDirty: stateDirty ?? this.stateDirty,
    history: history ?? this.history,
    planProgress: planProgress ?? this.planProgress,
    deletedPlanIds: deletedPlanIds ?? this.deletedPlanIds,
    annotationWatermark: annotationWatermark ?? this.annotationWatermark,
  );

  factory BiblePendingSync.fromJson(JsonMap json) => BiblePendingSync(
    annotations: (json['annotations'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => BibleAnnotation.fromJson(Map<String, dynamic>.from(e)))
        .toList(growable: false),
    stateDirty: json['stateDirty'] == true,
    history: (json['history'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => BibleHistoryEntry.fromJson(Map<String, dynamic>.from(e)))
        .toList(growable: false),
    planProgress: (json['planProgress'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => BiblePlanProgress.fromJson(Map<String, dynamic>.from(e)))
        .toList(growable: false),
    deletedPlanIds: (json['deletedPlanIds'] as List? ?? const [])
        .whereType<String>()
        .toList(growable: false),
    annotationWatermark: (json['annotationWatermark'] as num?)?.toInt() ?? 0,
  );

  JsonMap toJson() => {
    'annotations': [for (final a in annotations) a.toJson()],
    'stateDirty': stateDirty,
    'history': [for (final h in history) h.toJson()],
    'planProgress': [for (final p in planProgress) p.toJson()],
    'deletedPlanIds': deletedPlanIds,
    'annotationWatermark': annotationWatermark,
  };
}

class BiblePlansCache {
  const BiblePlansCache({
    this.plans = const [],
    this.progress = const [],
  });

  final List<BiblePlan> plans;
  final List<BiblePlanProgress> progress;

  factory BiblePlansCache.fromJson(JsonMap json) => BiblePlansCache(
    plans: (json['plans'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => BiblePlan.fromJson(Map<String, dynamic>.from(e)))
        .toList(growable: false),
    progress: (json['progress'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => BiblePlanProgress.fromJson(Map<String, dynamic>.from(e)))
        .toList(growable: false),
  );

  JsonMap toJson() => {
    'plans': [for (final p in plans) p.toJson()],
    'progress': [for (final p in progress) p.toJson()],
  };
}

abstract class BibleStore {
  Future<BibleVersionsCatalog?> readCatalog();
  Future<void> writeCatalog(BibleVersionsCatalog catalog);

  Future<BibleChapter?> readOfflineChapter(
    String versionId,
    String edition,
    String book,
    int chapter,
  );

  Future<BibleChapter?> readCachedChapter(
    String versionId,
    String edition,
    String book,
    int chapter,
  );

  Future<void> writeCachedChapter(BibleChapter chapter);

  Future<BibleInstalledInfo?> readInstalledInfo(String versionId);
  Future<Map<String, BibleInstalledInfo>> listInstalled();
  Future<File?> partFileForDownload(String versionId);
  Future<int> partFileSize(String versionId);
  Future<void> deletePartFile(String versionId);

  /// Verifies [partFile] length & sha256, gunzips and writes per-chapter files,
  /// writes `installed.json` last, and cleans up old editions and `.part`.
  Future<BibleInstalledInfo> installDownloadedBundle({
    required String versionId,
    required String edition,
    required int? expectedBytes,
    required String? expectedSha256,
  });

  Future<void> removeInstalledVersion(String versionId);
  Future<int> totalOfflineStorageBytes();

  Future<BibleSearchPage> searchOffline(
    BibleVersion version,
    String edition,
    String query, {
    String scope = 'all',
    int limit = 200,
  });

  Future<List<BibleAnnotation>> readAnnotations();
  Future<void> writeAnnotations(List<BibleAnnotation> items);

  Future<BibleReadingState> readState();
  Future<void> writeState(BibleReadingState state);

  Future<BiblePlansCache> readPlans();
  Future<void> writePlans(BiblePlansCache cache);

  Future<List<String>> readRecentSearches();
  Future<void> writeRecentSearches(List<String> queries);

  Future<BiblePendingSync> readPendingSync();
  Future<void> writePendingSync(BiblePendingSync pending);

  /// Sign-out: deletes personal Bible data, KEEPING `offline/` and `catalog.json`.
  Future<void> clearPersonalData();

  /// Account deletion: deletes the entire `<appSupport>/bible/` directory.
  Future<void> clearAllData();
}

class FileBibleStore implements BibleStore {
  FileBibleStore({
    Directory? directoryOverride,
    this.maxCachedChapters = 300,
    this.inMemoryOnly = false,
  }) : _directoryOverride = directoryOverride;

  final Directory? _directoryOverride;
  final int maxCachedChapters;
  final bool inMemoryOnly;

  // In-memory fallback when path_provider fails (e.g. widget tests).
  BibleVersionsCatalog? _memCatalog;
  final Map<String, BibleChapter> _memCache = {};
  final List<String> _memCacheOrder = [];
  final Map<String, BibleInstalledInfo> _memInstalled = {};
  final Map<String, BibleChapter> _memOfflineChapters = {};
  List<BibleAnnotation> _memAnnotations = const [];
  BibleReadingState _memState = const BibleReadingState();
  BiblePlansCache _memPlans = const BiblePlansCache();
  List<String> _memRecentSearches = const [];
  BiblePendingSync _memPendingSync = const BiblePendingSync();

  Future<Directory?> _rootDir() async {
    if (inMemoryOnly) return null;
    if (_directoryOverride != null) {
      if (!_directoryOverride.existsSync()) {
        _directoryOverride.createSync(recursive: true);
      }
      return _directoryOverride;
    }
    try {
      final support = await getApplicationSupportDirectory();
      final dir = Directory('${support.path}/bible');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      return dir;
    } catch (_) {
      return null;
    }
  }

  Future<JsonMap?> _readJsonFile(String relativePath) async {
    final root = await _rootDir();
    if (root == null) return null;
    final file = File('${root.path}/$relativePath');
    if (!file.existsSync()) return null;
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return null;
  }

  Future<void> _writeJsonFile(String relativePath, Object data) async {
    final root = await _rootDir();
    if (root == null) return;
    final file = File('${root.path}/$relativePath');
    if (!file.parent.existsSync()) file.parent.createSync(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(data), flush: true);
    if (file.existsSync()) {
      await tmp.rename(file.path);
    } else {
      await tmp.rename(file.path);
    }
  }

  @override
  Future<BibleVersionsCatalog?> readCatalog() async {
    final json = await _readJsonFile('catalog.json');
    if (json != null) {
      try {
        _memCatalog = BibleVersionsCatalog.fromJson(json);
      } catch (_) {}
    }
    return _memCatalog;
  }

  @override
  Future<void> writeCatalog(BibleVersionsCatalog catalog) async {
    _memCatalog = catalog;
    await _writeJsonFile('catalog.json', catalog.toJson());
  }

  String _chapterKey(String v, String e, String b, int ch) => '$v/$e/$b/$ch';

  @override
  Future<BibleChapter?> readOfflineChapter(
    String versionId,
    String edition,
    String book,
    int chapter,
  ) async {
    final mem = _memOfflineChapters[_chapterKey(versionId, edition, book, chapter)];
    if (mem != null) return mem;
    final root = await _rootDir();
    if (root == null) return null;
    final file = File(
      '${root.path}/offline/$versionId/$edition/$book/$chapter.json',
    );
    if (!file.existsSync()) return null;
    try {
      final raw = await file.readAsString();
      if (raw.length > 50000) {
        return await compute(_parseChapterRaw, raw);
      }
      return parseChapterJsonString(raw);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<BibleChapter?> readCachedChapter(
    String versionId,
    String edition,
    String book,
    int chapter,
  ) async {
    final key = _chapterKey(versionId, edition, book, chapter);
    final mem = _memCache[key];
    if (mem != null) {
      _memCacheOrder.remove(key);
      _memCacheOrder.add(key);
      return mem;
    }
    final root = await _rootDir();
    if (root == null) return null;
    final file = File(
      '${root.path}/cache/$versionId/$edition/$book/$chapter.json',
    );
    if (!file.existsSync()) return null;
    try {
      final raw = await file.readAsString();
      final parsed = raw.length > 50000
          ? await compute(_parseChapterRaw, raw)
          : parseChapterJsonString(raw);
      // Touch modified time for LRU ordering.
      try {
        await file.setLastModified(DateTime.now());
      } catch (_) {}
      _memCache[key] = parsed;
      _memCacheOrder.remove(key);
      _memCacheOrder.add(key);
      return parsed;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> writeCachedChapter(BibleChapter chapter) async {
    final key = _chapterKey(
      chapter.version,
      chapter.edition,
      chapter.book,
      chapter.chapter,
    );
    _memCache[key] = chapter;
    _memCacheOrder.remove(key);
    _memCacheOrder.add(key);
    while (_memCacheOrder.length > maxCachedChapters) {
      final oldest = _memCacheOrder.removeAt(0);
      _memCache.remove(oldest);
    }

    final root = await _rootDir();
    if (root == null) return;
    final file = File(
      '${root.path}/cache/${chapter.version}/${chapter.edition}/${chapter.book}/${chapter.chapter}.json',
    );
    if (!file.parent.existsSync()) file.parent.createSync(recursive: true);
    await file.writeAsString(jsonEncode(chapter.toJson()), flush: true);
    await _evictCacheIfNeeded(Directory('${root.path}/cache'));
  }

  Future<void> _evictCacheIfNeeded(Directory cacheRoot) async {
    if (!cacheRoot.existsSync()) return;
    final files = <File>[];
    await for (final entity in cacheRoot.list(recursive: true)) {
      if (entity is File && entity.path.endsWith('.json')) {
        files.add(entity);
      }
    }
    if (files.length <= maxCachedChapters) return;
    final withStats = <({File file, DateTime modified})>[];
    for (final f in files) {
      try {
        final stat = await f.stat();
        withStats.add((file: f, modified: stat.modified));
      } catch (_) {}
    }
    withStats.sort((a, b) => a.modified.compareTo(b.modified));
    final toDelete = withStats.length - maxCachedChapters;
    for (var i = 0; i < toDelete; i++) {
      try {
        await withStats[i].file.delete();
      } catch (_) {}
    }
  }

  @override
  Future<BibleInstalledInfo?> readInstalledInfo(String versionId) async {
    final json = await _readJsonFile('offline/$versionId/installed.json');
    if (json != null) {
      try {
        final info = BibleInstalledInfo.fromJson(json);
        _memInstalled[versionId] = info;
        return info;
      } catch (_) {}
    }
    return _memInstalled[versionId];
  }

  @override
  Future<Map<String, BibleInstalledInfo>> listInstalled() async {
    final root = await _rootDir();
    if (root == null) return Map.unmodifiable(_memInstalled);
    final offlineDir = Directory('${root.path}/offline');
    if (!offlineDir.existsSync()) return Map.unmodifiable(_memInstalled);
    final result = <String, BibleInstalledInfo>{};
    await for (final entity in offlineDir.list()) {
      if (entity is Directory) {
        final file = File('${entity.path}/installed.json');
        if (file.existsSync()) {
          try {
            final decoded = jsonDecode(await file.readAsString());
            if (decoded is Map) {
              final info = BibleInstalledInfo.fromJson(
                Map<String, dynamic>.from(decoded),
              );
              result[info.versionId] = info;
              _memInstalled[info.versionId] = info;
            }
          } catch (_) {}
        }
      }
    }
    return result;
  }

  @override
  Future<File?> partFileForDownload(String versionId) async {
    final root = await _rootDir();
    if (root == null) return null;
    final file = File('${root.path}/offline/$versionId/download.part');
    if (!file.parent.existsSync()) file.parent.createSync(recursive: true);
    return file;
  }

  @override
  Future<int> partFileSize(String versionId) async {
    final file = await partFileForDownload(versionId);
    if (file == null || !file.existsSync()) return 0;
    return file.length();
  }

  @override
  Future<void> deletePartFile(String versionId) async {
    final file = await partFileForDownload(versionId);
    if (file != null && file.existsSync()) {
      await file.delete();
    }
  }

  @override
  Future<BibleInstalledInfo> installDownloadedBundle({
    required String versionId,
    required String edition,
    required int? expectedBytes,
    required String? expectedSha256,
  }) async {
    final root = await _rootDir();
    if (root == null) {
      throw const BibleFormatException('Local storage is unavailable.');
    }
    final partPath = '${root.path}/offline/$versionId/download.part';
    final partFile = File(partPath);
    if (!partFile.existsSync()) {
      throw const BibleFormatException('Downloaded file is missing.');
    }
    try {
      final info = await compute(
        _verifyAndUnpackBundle,
        (
          rootPath: root.path,
          versionId: versionId,
          edition: edition,
          expectedBytes: expectedBytes,
          expectedSha256: expectedSha256,
        ),
      );
      _memInstalled[versionId] = info;
      return info;
    } catch (e) {
      // On verification/unpack failure, remove corrupted .part file.
      if (partFile.existsSync()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  @override
  Future<void> removeInstalledVersion(String versionId) async {
    _memInstalled.remove(versionId);
    _memOfflineChapters.removeWhere((k, _) => k.startsWith('$versionId/'));
    final root = await _rootDir();
    if (root == null) return;
    final dir = Directory('${root.path}/offline/$versionId');
    if (dir.existsSync()) {
      await dir.delete(recursive: true);
    }
  }

  @override
  Future<int> totalOfflineStorageBytes() async {
    final installed = await listInstalled();
    var total = 0;
    for (final info in installed.values) {
      total += info.bytes;
    }
    return total;
  }

  @override
  Future<BibleSearchPage> searchOffline(
    BibleVersion version,
    String edition,
    String query, {
    String scope = 'all',
    int limit = 200,
  }) async {
    final parsedRef = parseBibleReference(
      query,
      version.books,
      versionId: version.id,
    );
    final root = await _rootDir();
    if (root == null) {
      return BibleSearchPage(query: query, reference: parsedRef, results: const []);
    }
    final editionDir = Directory('${root.path}/offline/${version.id}/$edition');
    if (!editionDir.existsSync()) {
      return BibleSearchPage(query: query, reference: parsedRef, results: const []);
    }
    final allowedBooks = <String>[];
    for (final b in version.books) {
      if (scope == 'ot' && !b.isOldTestament) continue;
      if (scope == 'nt' && b.isOldTestament) continue;
      if (scope.startsWith('book:') && b.id != scope.substring(5)) continue;
      allowedBooks.add(b.id);
    }
    final hits = await compute(
      _searchOfflineInIsolate,
      (
        editionDirPath: editionDir.path,
        bookIds: allowedBooks,
        query: query,
        limit: limit,
      ),
    );
    return BibleSearchPage(
      query: query,
      reference: parsedRef,
      results: hits,
      nextCursor: null,
    );
  }

  @override
  Future<List<BibleAnnotation>> readAnnotations() async {
    final json = await _readJsonFile('annotations.json');
    if (json != null && json['items'] is List) {
      try {
        _memAnnotations = (json['items'] as List)
            .whereType<Map>()
            .map((e) => BibleAnnotation.fromJson(Map<String, dynamic>.from(e)))
            .toList(growable: false);
      } catch (_) {}
    }
    return _memAnnotations;
  }

  @override
  Future<void> writeAnnotations(List<BibleAnnotation> items) async {
    _memAnnotations = List<BibleAnnotation>.unmodifiable(items);
    await _writeJsonFile('annotations.json', {
      'items': [for (final i in items) i.toJson()],
    });
  }

  @override
  Future<BibleReadingState> readState() async {
    final json = await _readJsonFile('state.json');
    if (json != null) {
      try {
        _memState = BibleReadingState.fromJson(json);
      } catch (_) {}
    }
    return _memState;
  }

  @override
  Future<void> writeState(BibleReadingState state) async {
    _memState = state;
    await _writeJsonFile('state.json', state.toJson());
  }

  @override
  Future<BiblePlansCache> readPlans() async {
    final json = await _readJsonFile('plans.json');
    if (json != null) {
      try {
        _memPlans = BiblePlansCache.fromJson(json);
      } catch (_) {}
    }
    return _memPlans;
  }

  @override
  Future<void> writePlans(BiblePlansCache cache) async {
    _memPlans = cache;
    await _writeJsonFile('plans.json', cache.toJson());
  }

  @override
  Future<List<String>> readRecentSearches() async {
    final json = await _readJsonFile('recent_searches.json');
    if (json != null && json['queries'] is List) {
      _memRecentSearches = (json['queries'] as List)
          .whereType<String>()
          .toList(growable: false);
    }
    return _memRecentSearches;
  }

  @override
  Future<void> writeRecentSearches(List<String> queries) async {
    final capped = queries.take(10).toList(growable: false);
    _memRecentSearches = capped;
    await _writeJsonFile('recent_searches.json', {'queries': capped});
  }

  @override
  Future<BiblePendingSync> readPendingSync() async {
    final json = await _readJsonFile('pending_sync.json');
    if (json != null) {
      try {
        _memPendingSync = BiblePendingSync.fromJson(json);
      } catch (_) {}
    }
    return _memPendingSync;
  }

  @override
  Future<void> writePendingSync(BiblePendingSync pending) async {
    _memPendingSync = pending;
    await _writeJsonFile('pending_sync.json', pending.toJson());
  }

  @override
  Future<void> clearPersonalData() async {
    _memAnnotations = const [];
    _memState = const BibleReadingState();
    _memPlans = const BiblePlansCache();
    _memRecentSearches = const [];
    _memPendingSync = const BiblePendingSync();

    final root = await _rootDir();
    if (root == null) return;
    const personalFiles = [
      'annotations.json',
      'state.json',
      'plans.json',
      'recent_searches.json',
      'pending_sync.json',
    ];
    for (final name in personalFiles) {
      final file = File('${root.path}/$name');
      if (file.existsSync()) {
        try {
          await file.delete();
        } catch (_) {}
      }
    }
  }

  @override
  Future<void> clearAllData() async {
    await clearPersonalData();
    _memCatalog = null;
    _memCache.clear();
    _memCacheOrder.clear();
    _memInstalled.clear();
    _memOfflineChapters.clear();

    final root = await _rootDir();
    if (root == null) return;
    if (root.existsSync()) {
      try {
        await root.delete(recursive: true);
      } catch (_) {}
    }
  }
}

BibleChapter _parseChapterRaw(String raw) => parseChapterJsonString(raw);

BibleInstalledInfo _verifyAndUnpackBundle(
  ({
    String rootPath,
    String versionId,
    String edition,
    int? expectedBytes,
    String? expectedSha256,
  }) args,
) {
  final versionDir = Directory('${args.rootPath}/offline/${args.versionId}');
  final partFile = File('${versionDir.path}/download.part');
  final bytes = partFile.readAsBytesSync();

  if (args.expectedBytes != null && bytes.length != args.expectedBytes) {
    throw BibleFormatException(
      'Download size mismatch (expected ${args.expectedBytes}, got ${bytes.length}).',
    );
  }
  if (args.expectedSha256 != null && args.expectedSha256!.isNotEmpty) {
    final actualSha = sha256.convert(bytes).toString().toLowerCase();
    if (actualSha != args.expectedSha256!.toLowerCase()) {
      throw const BibleFormatException('Download verification failed (checksum mismatch).');
    }
  }

  final decodedBytes = GZipCodec().decode(bytes);
  final decodedJson = jsonDecode(utf8.decode(decodedBytes));
  if (decodedJson is! Map) {
    throw const BibleFormatException('Invalid bundle JSON.');
  }
  final rawBooks = decodedJson['books'];
  if (rawBooks is! List) {
    throw const BibleFormatException('Bundle missing books list.');
  }

  final editionDir = Directory('${versionDir.path}/${args.edition}');
  if (!editionDir.existsSync()) editionDir.createSync(recursive: true);

  for (final rawBook in rawBooks) {
    if (rawBook is! Map) continue;
    final bookId = rawBook['id'] as String?;
    final rawChapters = rawBook['chapters'];
    if (bookId == null || rawChapters is! List) continue;
    final bookDir = Directory('${editionDir.path}/$bookId');
    if (!bookDir.existsSync()) bookDir.createSync(recursive: true);
    for (final rawChapter in rawChapters) {
      if (rawChapter is! Map) continue;
      final chNum = (rawChapter['chapter'] as num?)?.toInt();
      if (chNum == null) continue;
      final chFile = File('${bookDir.path}/$chNum.json');
      chFile.writeAsStringSync(jsonEncode(rawChapter), flush: true);
    }
  }

  final info = BibleInstalledInfo(
    versionId: args.versionId,
    edition: args.edition,
    sha256: args.expectedSha256 ?? sha256.convert(bytes).toString(),
    bytes: bytes.length,
    installedAt: DateTime.now().millisecondsSinceEpoch,
  );
  // Write installed.json last so a crash before this point means not installed.
  final installedFile = File('${versionDir.path}/installed.json');
  final tmp = File('${installedFile.path}.tmp');
  tmp.writeAsStringSync(jsonEncode(info.toJson()), flush: true);
  tmp.renameSync(installedFile.path);

  // Clean up .part and any older editions.
  if (partFile.existsSync()) partFile.deleteSync();
  for (final entity in versionDir.listSync()) {
    if (entity is Directory &&
        entity.uri.pathSegments.where((s) => s.isNotEmpty).last != args.edition) {
      try {
        entity.deleteSync(recursive: true);
      } catch (_) {}
    }
  }
  return info;
}

List<BibleSearchHit> _searchOfflineInIsolate(
  ({
    String editionDirPath,
    List<String> bookIds,
    String query,
    int limit,
  }) args,
) {
  final words = stripBibleAccents(args.query)
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .toList(growable: false);
  if (words.isEmpty) return const [];

  final hits = <BibleSearchHit>[];
  for (final bookId in args.bookIds) {
    final bookDir = Directory('${args.editionDirPath}/$bookId');
    if (!bookDir.existsSync()) continue;
    final files = bookDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.json'))
        .toList();
    files.sort((a, b) {
      final na = int.tryParse(a.uri.pathSegments.last.split('.').first) ?? 0;
      final nb = int.tryParse(b.uri.pathSegments.last.split('.').first) ?? 0;
      return na.compareTo(nb);
    });
    for (final file in files) {
      try {
        final chapter = parseChapterJsonString(file.readAsStringSync());
        final verseNums = chapter.verses.keys.toList()..sort();
        for (final v in verseNums) {
          final text = chapter.verses[v]!;
          final norm = stripBibleAccents(text).toLowerCase();
          var allMatch = true;
          for (final w in words) {
            if (!norm.contains(w)) {
              allMatch = false;
              break;
            }
          }
          if (allMatch) {
            hits.add(
              BibleSearchHit(
                book: bookId,
                chapter: chapter.chapter,
                verse: v,
                text: text,
                snippet: _highlightSnippet(text, words),
              ),
            );
            if (hits.length >= args.limit) return hits;
          }
        }
      } catch (_) {}
    }
  }
  return hits;
}

String _highlightSnippet(String text, List<String> words) {
  var out = text;
  for (final w in words) {
    final escaped = RegExp.escape(w);
    out = out.replaceAllMapped(
      RegExp(escaped, caseSensitive: false),
      (m) => '[${m.group(0)}]',
    );
  }
  return out;
}

final bibleStoreProvider = Provider<BibleStore>(
  (ref) => FileBibleStore(),
  dependencies: [],
);
