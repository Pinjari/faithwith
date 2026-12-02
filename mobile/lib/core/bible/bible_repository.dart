import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../worker_api.dart';
import 'bible_models.dart';
import 'bible_store.dart';

class BibleDownloadState {
  const BibleDownloadState({
    this.active = false,
    this.verifying = false,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.error,
    this.canResume = false,
  });

  final bool active;
  final bool verifying;
  final int receivedBytes;
  final int totalBytes;
  final String? error;
  final bool canResume;

  double? get progress =>
      totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : null;
}

class BibleRepository extends ChangeNotifier {
  BibleRepository({
    required BibleStore store,
    WorkerApi? api,
  }) : _store = store,
       _api = api;

  final BibleStore _store;
  final WorkerApi? _api;

  BibleVersionsCatalog? _catalog;
  bool _serverFeatureOff = false;
  bool _catalogLoaded = false;
  Map<String, BibleInstalledInfo> _installed = const {};
  final Map<String, BibleDownloadState> _downloads = {};
  final Map<String, CancelToken> _cancelTokens = {};
  final Map<String, BibleChapter> _memoryChapters = {};
  final List<String> _memoryOrder = [];
  String? _lastPrefetchedKey;
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    for (final token in _cancelTokens.values) {
      token.cancel('Disposed');
    }
    _cancelTokens.clear();
    super.dispose();
  }

  void _notify() {
    if (!_disposed) super.notifyListeners();
  }

  BibleVersionsCatalog? get catalog => _catalog;
  bool get catalogLoaded => _catalogLoaded;
  bool get serverFeatureOff => _serverFeatureOff;
  Map<String, BibleInstalledInfo> get installed => _installed;

  /// Visible if at least one translation is installed OR the server has not
  /// explicitly disabled the feature (404).
  bool get isFeatureVisible => _installed.isNotEmpty || !_serverFeatureOff;

  BibleDownloadState downloadState(String versionId) =>
      _downloads[versionId] ?? const BibleDownloadState();

  bool isInstalled(String versionId) => _installed.containsKey(versionId);

  bool hasUpdate(BibleVersion version) {
    final info = _installed[version.id];
    if (info == null) return false;
    return info.edition != version.edition;
  }

  Future<void> init({bool refreshFromNetwork = true}) async {
    _installed = await _store.listInstalled();
    _catalog = await _store.readCatalog();
    // Check for resumable .part files.
    if (_catalog != null) {
      for (final v in _catalog!.versions) {
        final partSize = await _store.partFileSize(v.id);
        if (partSize > 0 && !_downloads.containsKey(v.id)) {
          _downloads[v.id] = BibleDownloadState(
            receivedBytes: partSize,
            totalBytes: v.offline.bytes ?? 0,
            canResume: true,
          );
        }
      }
    }
    _catalogLoaded = true;
    _notify();

    if (refreshFromNetwork && _api != null) {
      await refreshCatalog();
    }
  }

  Future<void> refreshCatalog() async {
    final api = _api;
    if (api == null) return;
    try {
      final fresh = await api.bibleVersions();
      _catalog = fresh;
      _serverFeatureOff = false;
      await _store.writeCatalog(fresh);
      _notify();
    } on BibleFeatureDisabledException {
      _serverFeatureOff = true;
      _notify();
    } catch (_) {
      // Offline or transient error: keep cached catalog.
    }
  }

  String _memKey(String v, String b, int ch) => '$v/$b/$ch';

  void _rememberInMemory(BibleChapter chapter) {
    final key = _memKey(chapter.version, chapter.book, chapter.chapter);
    _memoryChapters[key] = chapter;
    _memoryOrder.remove(key);
    _memoryOrder.add(key);
    while (_memoryOrder.length > 10) {
      final oldest = _memoryOrder.removeAt(0);
      _memoryChapters.remove(oldest);
    }
  }

  BibleChapter _withComputedNeighbors(BibleChapter chapter) {
    if (chapter.prev != null || chapter.next != null) return chapter;
    final version = _catalog?.versionById(chapter.version);
    if (version == null || version.books.isEmpty) return chapter;
    final idx = version.books.indexWhere((b) => b.id == chapter.book);
    if (idx < 0) return chapter;
    final curBook = version.books[idx];
    final prev = chapter.chapter > 1
        ? BibleChapterRef(book: curBook.id, chapter: chapter.chapter - 1)
        : idx > 0
        ? BibleChapterRef(
            book: version.books[idx - 1].id,
            chapter: version.books[idx - 1].chapters,
          )
        : null;
    final next = chapter.chapter < curBook.chapters
        ? BibleChapterRef(book: curBook.id, chapter: chapter.chapter + 1)
        : idx + 1 < version.books.length
        ? BibleChapterRef(book: version.books[idx + 1].id, chapter: 1)
        : null;
    return chapter.copyWith(prev: prev, next: next);
  }

  /// Order:
  /// 1. Offline install (of installed edition; kept until user updates)
  /// 2. Fresh cache (matching current catalog edition)
  /// 3. Network (store in cache unless licensed)
  /// 4. Stale cache (with `isStale: true`)
  /// 5. Typed error
  Future<BibleChapter> getChapter(
    String versionId,
    String book,
    int chapter,
  ) async {
    final mem = _memoryChapters[_memKey(versionId, book, chapter)];
    if (mem != null && !mem.isStale) {
      return mem;
    }

    // 1. Offline install
    final installedInfo =
        _installed[versionId] ?? await _store.readInstalledInfo(versionId);
    if (installedInfo != null) {
      final offline = await _store.readOfflineChapter(
        versionId,
        installedInfo.edition,
        book,
        chapter,
      );
      if (offline != null) {
        final enriched = _withComputedNeighbors(offline);
        _rememberInMemory(enriched);
        return enriched;
      }
    }

    final versionMeta = _catalog?.versionById(versionId);
    final edition = versionMeta?.edition;
    final allowCache = versionMeta?.license.isLicensed != true;

    // 2. Fresh cache
    BibleChapter? cached;
    if (edition != null && allowCache) {
      cached = await _store.readCachedChapter(versionId, edition, book, chapter);
      if (cached != null) {
        final enriched = _withComputedNeighbors(cached);
        _rememberInMemory(enriched);
        return enriched;
      }
    }

    // 3. Network
    final api = _api;
    if (api != null) {
      try {
        final fetched = await api.bibleChapter(
          versionId,
          book,
          chapter,
          etag: cached?.etag,
        );
        if (fetched != null) {
          final enriched = _withComputedNeighbors(fetched);
          if (allowCache) {
            await _store.writeCachedChapter(enriched);
          }
          _rememberInMemory(enriched);
          return enriched;
        } else if (cached != null) {
          final enriched = _withComputedNeighbors(cached);
          _rememberInMemory(enriched);
          return enriched;
        }
      } on BibleRateLimitException {
        if (cached != null) {
          return _withComputedNeighbors(cached.copyWith(isStale: true));
        }
        rethrow;
      } on BibleNotFoundException {
        rethrow;
      } on BibleFormatException {
        rethrow;
      } catch (e) {
        // 4. Stale cache fallback
        if (cached != null) {
          return _withComputedNeighbors(cached.copyWith(isStale: true));
        }
        rethrow;
      }
    }

    if (cached != null) {
      return _withComputedNeighbors(cached.copyWith(isStale: true));
    }
    throw const BibleNotFoundException('Offline and chapter is not cached.');
  }

  /// Prefetch only the NEXT chapter after a chapter is shown (one request).
  Future<void> prefetchNextChapter(BibleChapter current) async {
    final next = current.next;
    if (next == null || _api == null) return;
    final key = _memKey(current.version, next.book, next.chapter);
    if (_lastPrefetchedKey == key) return;
    _lastPrefetchedKey = key;

    final versionMeta = _catalog?.versionById(current.version);
    if (versionMeta?.license.isLicensed == true) return;
    if (isInstalled(current.version)) return;

    final edition = versionMeta?.edition ?? current.edition;
    final existing = await _store.readCachedChapter(
      current.version,
      edition,
      next.book,
      next.chapter,
    );
    if (existing != null) return;

    try {
      final fetched = await _api.bibleChapter(
        current.version,
        next.book,
        next.chapter,
      );
      if (fetched != null) {
        await _store.writeCachedChapter(_withComputedNeighbors(fetched));
      }
    } catch (_) {
      // Prefetch is best-effort and silent.
    }
  }

  Future<void> downloadVersion(BibleVersion version) async {
    final api = _api;
    if (api == null) return;
    if (!version.offline.allowed) {
      _downloads[version.id] = const BibleDownloadState(
        error: 'Offline download is not available for this translation.',
      );
      _notify();
      return;
    }

    final partFile = await _store.partFileForDownload(version.id);
    if (partFile == null) {
      _downloads[version.id] = const BibleDownloadState(
        error: 'Local storage is unavailable.',
      );
      _notify();
      return;
    }

    final resumeFrom = await _store.partFileSize(version.id);
    final cancelToken = CancelToken();
    _cancelTokens[version.id] = cancelToken;
    _downloads[version.id] = BibleDownloadState(
      active: true,
      receivedBytes: resumeFrom,
      totalBytes: version.offline.bytes ?? 0,
    );
    _notify();

    try {
      await api.bibleDownload(
        version.id,
        partFile,
        resumeFrom: resumeFrom,
        cancelToken: cancelToken,
        onProgress: (received, total) {
          _downloads[version.id] = BibleDownloadState(
            active: true,
            receivedBytes: received,
            totalBytes: total > 0 ? total : (version.offline.bytes ?? 0),
          );
          _notify();
        },
      );

      _downloads[version.id] = BibleDownloadState(
        active: true,
        verifying: true,
        receivedBytes: version.offline.bytes ?? 0,
        totalBytes: version.offline.bytes ?? 0,
      );
      _notify();

      final info = await _store.installDownloadedBundle(
        versionId: version.id,
        edition: version.edition,
        expectedBytes: version.offline.bytes,
        expectedSha256: version.offline.sha256,
      );
      _installed = {..._installed, version.id: info};
      _downloads.remove(version.id);
      _cancelTokens.remove(version.id);
      // Clear in-memory chapter cache for this version so offline copy is used.
      _memoryChapters.removeWhere((k, _) => k.startsWith('${version.id}/'));
      _notify();
    } on DioException catch (e) {
      _cancelTokens.remove(version.id);
      if (e.type == DioExceptionType.cancel) {
        final partial = await _store.partFileSize(version.id);
        _downloads[version.id] = BibleDownloadState(
          receivedBytes: partial,
          totalBytes: version.offline.bytes ?? 0,
          canResume: partial > 0,
        );
      } else {
        final partial = await _store.partFileSize(version.id);
        _downloads[version.id] = BibleDownloadState(
          receivedBytes: partial,
          totalBytes: version.offline.bytes ?? 0,
          canResume: partial > 0,
          error: 'Download interrupted. Tap Resume to continue.',
        );
      }
      _notify();
    } on BibleDownloadLimitException {
      _cancelTokens.remove(version.id);
      _downloads[version.id] = const BibleDownloadState(
        error: "You've reached today's download limit. Try again tomorrow.",
      );
      _notify();
    } on BibleOfflineNotAllowedException {
      _cancelTokens.remove(version.id);
      _downloads[version.id] = const BibleDownloadState(
        error: 'Offline download is not allowed for this translation.',
      );
      _notify();
    } catch (e) {
      _cancelTokens.remove(version.id);
      _downloads[version.id] = BibleDownloadState(
        error: e is BibleFormatException
            ? e.message
            : 'Could not install translation.',
      );
      _notify();
    }
  }

  void cancelDownload(String versionId) {
    _cancelTokens[versionId]?.cancel('User cancelled');
  }

  Future<void> removeDownload(String versionId) async {
    _cancelTokens[versionId]?.cancel('Removed');
    _cancelTokens.remove(versionId);
    _downloads.remove(versionId);
    await _store.removeInstalledVersion(versionId);
    final updated = Map<String, BibleInstalledInfo>.from(_installed);
    updated.remove(versionId);
    _installed = updated;
    _memoryChapters.removeWhere((k, _) => k.startsWith('$versionId/'));
    _notify();
  }

  Future<int> totalOfflineBytes() => _store.totalOfflineStorageBytes();

  Future<BibleSearchPage> search(
    String versionId,
    String query, {
    String scope = 'all',
    String? cursor,
  }) async {
    final version = _catalog?.versionById(versionId);
    final installedInfo = _installed[versionId];
    if (_api != null) {
      try {
        return await _api.bibleSearch(
          versionId,
          query,
          scope: scope,
          cursor: cursor,
        );
      } on BibleRateLimitException {
        rethrow;
      } catch (_) {
        if (installedInfo != null && version != null) {
          return _store.searchOffline(
            version,
            installedInfo.edition,
            query,
            scope: scope,
          );
        }
        rethrow;
      }
    }
    if (installedInfo != null && version != null) {
      return _store.searchOffline(
        version,
        installedInfo.edition,
        query,
        scope: scope,
      );
    }
    throw const BibleNotFoundException(
      'Search needs an internet connection or a downloaded translation.',
    );
  }
}

final bibleRepositoryProvider = ChangeNotifierProvider<BibleRepository>((ref) {
  final store = ref.watch(bibleStoreProvider);
  final api = ref.watch(workerApiProvider);
  final repo = BibleRepository(store: store, api: api);
  unawaited(repo.init());
  return repo;
}, dependencies: [bibleStoreProvider, workerApiProvider]);
