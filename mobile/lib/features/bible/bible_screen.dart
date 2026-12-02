import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/bible/bible_models.dart';
import '../../core/bible/bible_reference_parser.dart';
import '../../core/bible/bible_repository.dart';
import '../../core/bible/bible_sync.dart';
import '../../core/navigation.dart';
import '../../core/read_aloud.dart';
import '../../core/reply_language.dart';
import '../../core/theme.dart';
import '../../core/worker_api.dart';
import 'bible_chapter_view.dart';
import 'bible_display_settings_sheet.dart';
import 'bible_library_screen.dart';
import 'bible_passage_picker.dart';
import 'bible_search_screen.dart';
import 'bible_theme.dart';
import 'bible_versions_sheet.dart';

class BibleScreen extends ConsumerStatefulWidget {
  const BibleScreen({super.key});

  @override
  ConsumerState<BibleScreen> createState() => _BibleScreenState();
}

class _BibleScreenState extends ConsumerState<BibleScreen> {
  PageController? _pageController;
  String _versionId = 'BSB';
  String _bookId = 'JHN';
  int _chapter = 1;
  int? _targetVerse;
  bool _highlightTarget = false;
  bool _initializedPosition = false;
  bool _offlineOfferChecked = false;
  bool _navButtonsVisible = true;
  Timer? _navIdleTimer;
  Timer? _readTimer;
  Timer? _highlightTimer;
  Timer? _rateLimitTimer;

  final Set<int> _selectedVerses = {};
  final Map<String, double> _scrollOffsets = {};
  final Map<String, Future<BibleChapter>> _chapterFutures = {};
  final Map<String, Future<BibleChapter?>> _parallelFutures = {};

  @override
  void dispose() {
    _pageController?.dispose();
    _navIdleTimer?.cancel();
    _readTimer?.cancel();
    _highlightTimer?.cancel();
    _rateLimitTimer?.cancel();
    super.dispose();
  }

  List<BibleChapterRef> _linearChapters(BibleVersion version) {
    final list = <BibleChapterRef>[];
    for (final b in version.books) {
      for (var c = 1; c <= b.chapters; c++) {
        list.add(BibleChapterRef(book: b.id, chapter: c));
      }
    }
    return list;
  }

  int _indexFor(List<BibleChapterRef> chapters, String book, int chapter) {
    final idx = chapters.indexWhere(
      (c) => c.book == book && c.chapter == chapter,
    );
    return idx >= 0 ? idx : 0;
  }

  void _ensurePosition(
    BibleVersionsCatalog catalog,
    BibleSyncController sync,
  ) {
    if (_initializedPosition) return;
    _initializedPosition = true;

    final replyLang = ref.read(replyLanguageProvider);
    final savedVer = sync.settings.versionId;
    final defaultVer =
        (savedVer != null && catalog.versionById(savedVer) != null)
        ? savedVer
        : catalog.defaultForLanguage(replyLang) ?? 'BSB';

    final last = sync.lastRead;
    if (last != null) {
      _versionId =
          (last.versionId != null &&
              catalog.versionById(last.versionId) != null)
          ? last.versionId!
          : defaultVer;
      _bookId = last.book;
      _chapter = last.chapter;
      _targetVerse = last.verse;
    } else {
      _versionId = defaultVer;
      final version = catalog.versionById(_versionId);
      if (version != null && version.bookById('JHN') != null) {
        _bookId = 'JHN';
        _chapter = 1;
      } else if (version != null && version.books.isNotEmpty) {
        _bookId = version.books.first.id;
        _chapter = 1;
      }
    }
  }

  void _jumpToRef(
    BibleRef target,
    BibleVersionsCatalog catalog, {
    bool highlightVerse = false,
  }) {
    final nextVersion =
        (target.versionId != null &&
            catalog.versionById(target.versionId) != null)
        ? target.versionId!
        : _versionId;
    final version = catalog.versionById(nextVersion);
    if (version == null) return;
    final chapters = _linearChapters(version);
    final idx = _indexFor(chapters, target.book, target.chapter);
    final resolved = chapters.isNotEmpty
        ? chapters[idx]
        : BibleChapterRef(book: target.book, chapter: target.chapter);

    setState(() {
      _versionId = nextVersion;
      _bookId = resolved.book;
      _chapter = resolved.chapter;
      _targetVerse = target.verse;
      _highlightTarget = highlightVerse && target.verse != null;
      _selectedVerses.clear();
    });

    _highlightTimer?.cancel();
    if (_highlightTarget) {
      _highlightTimer = Timer(const Duration(milliseconds: 1400), () {
        if (mounted) setState(() => _highlightTarget = false);
      });
    }

    if (_pageController != null && _pageController!.hasClients) {
      _pageController!.jumpToPage(idx);
    } else {
      _pageController?.dispose();
      _pageController = PageController(initialPage: idx);
    }
    _scheduleReadTimer();
  }

  void _scheduleReadTimer() {
    _readTimer?.cancel();
    final v = _versionId;
    final b = _bookId;
    final c = _chapter;
    _readTimer = Timer(const Duration(seconds: 20), () {
      if (!mounted) return;
      if (ref.read(selectedTabProvider) != AppTab.bible) return;
      unawaited(ref.read(bibleSyncProvider).markChapterRead(v, b, c));
    });
  }

  void _maybeShowOfflineOffer(
    BibleVersionsCatalog catalog,
    BibleRepository repo,
    BibleSyncController sync,
  ) {
    if (_offlineOfferChecked) return;
    if (ref.read(selectedTabProvider) != AppTab.bible) return;
    if (!repo.catalogLoaded || !sync.loaded) return;
    if (sync.offlineOfferSeen || repo.installed.isNotEmpty) {
      _offlineOfferChecked = true;
      return;
    }
    if (ref.read(workerApiProvider) == null) return;
    final version = catalog.versionById(_versionId);
    if (version == null || !version.offline.allowed) {
      _offlineOfferChecked = true;
      return;
    }
    _offlineOfferChecked = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        showOneTimeOfflineOffer(
          context,
          version: version,
          repo: repo,
          sync: sync,
        ),
      );
    });
  }

  Future<BibleChapter> _loadChapter(
    BibleRepository repo,
    String versionId,
    String book,
    int chapter,
  ) {
    final key = '$versionId/$book/$chapter';
    return _chapterFutures.putIfAbsent(key, () async {
      final ch = await repo.getChapter(versionId, book, chapter);
      unawaited(repo.prefetchNextChapter(ch));
      return ch;
    });
  }

  Future<BibleChapter?> _loadParallelChapter(
    BibleRepository repo,
    String? parallelVersionId,
    String book,
    int chapter,
  ) {
    if (parallelVersionId == null || parallelVersionId == _versionId) {
      return Future<BibleChapter?>.value(null);
    }
    final key = '$parallelVersionId/$book/$chapter';
    return _parallelFutures.putIfAbsent(key, () async {
      try {
        return await repo.getChapter(parallelVersionId, book, chapter);
      } catch (_) {
        return null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(bibleRepositoryProvider);
    final sync = ref.watch(bibleSyncProvider);
    final readAloud = ref.watch(readAloudProvider);

    ref.listen<int>(selectedTabProvider, (prev, next) {
      if (next == AppTab.bible) {
        unawaited(ref.read(bibleSyncProvider).syncNow());
        _scheduleReadTimer();
      } else {
        _readTimer?.cancel();
        if (readAloud.playingId?.startsWith('bible-') == true) {
          unawaited(readAloud.stop());
        }
      }
    });

    ref.listen<BibleRef?>(bibleTargetRefProvider, (prev, next) {
      if (next == null) return;
      final catalog = repo.catalog;
      if (catalog != null) {
        _jumpToRef(next, catalog, highlightVerse: true);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            ref.read(bibleTargetRefProvider.notifier).state = null;
          }
        });
      }
    });

    final catalog = repo.catalog;
    if (catalog == null || catalog.versions.isEmpty) {
      return _buildNoCatalogState(context, repo);
    }

    _ensurePosition(catalog, sync);

    final pendingTarget = ref.read(bibleTargetRefProvider);
    if (pendingTarget != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final t = ref.read(bibleTargetRefProvider);
        if (t != null) {
          _jumpToRef(t, catalog, highlightVerse: true);
          ref.read(bibleTargetRefProvider.notifier).state = null;
        }
      });
    }

    _maybeShowOfflineOffer(catalog, repo, sync);

    final version =
        catalog.versionById(_versionId) ?? catalog.versions.first;
    final chapters = _linearChapters(version);
    final currentIndex = _indexFor(chapters, _bookId, _chapter);
    _pageController ??= PageController(initialPage: currentIndex);

    final palette = BibleReadingPalette.resolve(context, sync.settings.theme);
    final bookName = version.bookById(_bookId)?.name ?? _bookId;
    final parallelVersionId = sync.settings.parallelVersionId;

    return PopScope(
      canPop: _selectedVerses.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selectedVerses.isNotEmpty) {
          setState(() => _selectedVerses.clear());
        }
      },
      child: ColoredBox(
        color: palette.background,
        child: Column(
          children: [
            _buildToolbar(context, catalog, version, bookName, repo, sync),
            _buildActivePlanBanner(context, catalog, sync),
            Expanded(
              child: Stack(
                children: [
                  PageView.builder(
                    key: Key('bible-pageview-${version.id}'),
                    controller: _pageController,
                    itemCount: chapters.length,
                    onPageChanged: (idx) {
                      final refCh = chapters[idx];
                      setState(() {
                        _bookId = refCh.book;
                        _chapter = refCh.chapter;
                        _targetVerse = null;
                        _highlightTarget = false;
                        _selectedVerses.clear();
                      });
                      _scheduleReadTimer();
                    },
                    itemBuilder: (context, idx) {
                      final chRef = chapters[idx];
                      return _buildChapterPage(
                        context,
                        repo: repo,
                        sync: sync,
                        version: version,
                        book: chRef.book,
                        chapterNum: chRef.chapter,
                        palette: palette,
                        parallelVersionId: parallelVersionId,
                      );
                    },
                  ),
                  _buildPrevNextButtons(
                    context,
                    chapters: chapters,
                    currentIndex: currentIndex,
                    palette: palette,
                  ),
                  if (readAloud.playingId?.startsWith('bible-') == true)
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: _selectedVerses.isNotEmpty ? 128 : 16,
                      child: _ReadAloudMiniPlayer(
                        label: '$bookName $_chapter (${version.abbreviation})',
                        onStop: () => unawaited(readAloud.stop()),
                      ),
                    ),
                  if (_selectedVerses.isNotEmpty)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: _buildSelectionBar(
                        context,
                        catalog: catalog,
                        version: version,
                        bookName: bookName,
                        repo: repo,
                        sync: sync,
                        readAloud: readAloud,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNoCatalogState(BuildContext context, BibleRepository repo) {
    if (!repo.catalogLoaded) {
      return const _ReaderSkeleton();
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.menu_book_outlined, size: 42),
            const SizedBox(height: 12),
            const Text(
              'Could not load Bible translations right now.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            FilledButton.tonal(
              onPressed: () => unawaited(repo.refreshCatalog()),
              child: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildToolbar(
    BuildContext context,
    BibleVersionsCatalog catalog,
    BibleVersion version,
    String bookName,
    BibleRepository repo,
    BibleSyncController sync,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: colors.surface,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 4, 6, 6),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: colors.outlineVariant.withValues(alpha: 0.5),
            ),
          ),
        ),
        child: Row(
          children: [
            Flexible(
              child: TextButton.icon(
                key: const Key('bible-passage-button'),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(44, 44),
                ),
                onPressed: () async {
                  final picked = await showBiblePassagePicker(
                    context,
                    version: version,
                    currentBook: _bookId,
                    currentChapter: _chapter,
                    history: sync.history,
                  );
                  if (picked != null && mounted) {
                    _jumpToRef(picked, catalog, highlightVerse: picked.verse != null);
                  }
                },
                icon: const Icon(Icons.keyboard_arrow_down, size: 18),
                iconAlignment: IconAlignment.end,
                label: Text(
                  '$bookName $_chapter',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            const SizedBox(width: 2),
            TextButton.icon(
              key: const Key('bible-version-button'),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(44, 44),
              ),
              onPressed: () async {
                final replyLang = ref.read(replyLanguageProvider);
                final pickedId = await showBibleVersionPicker(
                  context,
                  catalog: catalog,
                  currentVersionId: version.id,
                  replyLanguage: replyLang,
                );
                if (pickedId != null && pickedId != _versionId && mounted) {
                  await sync.updateSettings(
                    sync.settings.copyWith(versionId: pickedId),
                  );
                  _jumpToRef(
                    BibleRef(
                      versionId: pickedId,
                      book: _bookId,
                      chapter: _chapter,
                    ),
                    catalog,
                  );
                }
              },
              icon: const Icon(Icons.keyboard_arrow_down, size: 18),
              iconAlignment: IconAlignment.end,
              label: Text(version.abbreviation),
            ),
            const Spacer(),
            IconButton(
              key: const Key('bible-search-button'),
              tooltip: 'Search Scripture',
              icon: const Icon(Icons.search),
              onPressed: () async {
                final target = await Navigator.of(context).push<BibleRef>(
                  MaterialPageRoute(
                    builder: (_) => BibleSearchScreen(
                      version: version,
                      currentBook: _bookId,
                    ),
                  ),
                );
                if (target != null && mounted) {
                  _jumpToRef(target, catalog, highlightVerse: target.verse != null);
                }
              },
            ),
            IconButton(
              key: const Key('bible-display-button'),
              tooltip: 'Display settings',
              icon: const Text(
                'Aa',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
              ),
              onPressed: () => showBibleDisplaySettingsSheet(
                context,
                initial: sync.settings,
                onChanged: (next) => unawaited(sync.updateSettings(next)),
              ),
            ),
            PopupMenuButton<String>(
              key: const Key('bible-more-button'),
              tooltip: 'More Bible options',
              onSelected: (action) =>
                  _handleMoreMenu(action, catalog, version, sync),
              itemBuilder: (context) => [
                const PopupMenuItem(value: 'library', child: Text('Library')),
                const PopupMenuItem(value: 'history', child: Text('History')),
                const PopupMenuItem(value: 'plans', child: Text('Reading plans')),
                const PopupMenuItem(value: 'downloads', child: Text('Downloads')),
                PopupMenuItem(
                  value: 'parallel',
                  child: Text(
                    sync.settings.parallelVersionId != null
                        ? 'Turn off parallel reading'
                        : 'Parallel reading',
                  ),
                ),
                const PopupMenuItem(
                  value: 'about',
                  child: Text('About this translation'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _handleMoreMenu(
    String action,
    BibleVersionsCatalog catalog,
    BibleVersion version,
    BibleSyncController sync,
  ) async {
    switch (action) {
      case 'library':
        final target = await Navigator.of(context).push<BibleRef>(
          MaterialPageRoute(builder: (_) => const BibleLibraryScreen()),
        );
        if (target != null && mounted) {
          _jumpToRef(target, catalog, highlightVerse: target.verse != null);
        }
      case 'history':
        final target = await Navigator.of(context).push<BibleRef>(
          MaterialPageRoute(builder: (_) => const BibleHistoryScreen()),
        );
        if (target != null && mounted) {
          _jumpToRef(target, catalog);
        }
      case 'plans':
        final target = await Navigator.of(context).push<BibleRef>(
          MaterialPageRoute(builder: (_) => const BiblePlansScreen()),
        );
        if (target != null && mounted) {
          _jumpToRef(target, catalog);
        }
      case 'downloads':
        await Navigator.of(context).push<void>(
          MaterialPageRoute(builder: (_) => const BibleDownloadsScreen()),
        );
      case 'parallel':
        if (sync.settings.parallelVersionId != null) {
          await sync.updateSettings(
            sync.settings.copyWith(clearParallelVersionId: true),
          );
        } else {
          final replyLang = ref.read(replyLanguageProvider);
          final picked = await showBibleVersionPicker(
            context,
            catalog: catalog,
            currentVersionId: version.id,
            replyLanguage: replyLang,
          );
          if (picked != null && picked != version.id) {
            await sync.updateSettings(
              sync.settings.copyWith(parallelVersionId: picked),
            );
          }
        }
      case 'about':
        await showAboutTranslationSheet(context, version);
    }
  }

  Widget _buildActivePlanBanner(
    BuildContext context,
    BibleVersionsCatalog catalog,
    BibleSyncController sync,
  ) {
    final plan = sync.activePlan;
    final prog = sync.activePlanProgress;
    if (plan == null || prog == null) return const SizedBox.shrink();
    final nextDay = sync.nextPlanDay(plan, prog);
    if (nextDay == null || nextDay > plan.readings.length) {
      return const SizedBox.shrink();
    }
    final readings = plan.readings[nextDay - 1];
    if (readings.isEmpty) return const SizedBox.shrink();
    final first = readings.first;
    final version = catalog.versionById(_versionId);
    final bookName = version?.bookById(first.book)?.name ?? first.book;
    final accent = CompanionTheme.scriptureAccent(context);

    return Container(
      key: const Key('bible-plan-banner'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: Row(
        children: [
          Icon(Icons.event_note_outlined, size: 16, color: accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Day $nextDay of ${plan.days} · $bookName ${first.chapter}',
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              minimumSize: const Size(44, 36),
            ),
            onPressed: () => _jumpToRef(
              BibleRef(book: first.book, chapter: first.chapter),
              catalog,
            ),
            child: const Text('Read'),
          ),
        ],
      ),
    );
  }

  Widget _buildChapterPage(
    BuildContext context, {
    required BibleRepository repo,
    required BibleSyncController sync,
    required BibleVersion version,
    required String book,
    required int chapterNum,
    required BibleReadingPalette palette,
    required String? parallelVersionId,
  }) {
    final future = _loadChapter(repo, version.id, book, chapterNum);
    final parallelFuture = _loadParallelChapter(
      repo,
      parallelVersionId,
      book,
      chapterNum,
    );
    final scrollKey = '${version.id}/$book/$chapterNum';
    final annotations = sync.annotationsForChapter(book, chapterNum);

    return FutureBuilder<BibleChapter>(
      future: future,
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const _ReaderSkeleton();
        }
        if (snap.hasError || !snap.hasData) {
          return _buildChapterError(
            context,
            error: snap.error,
            version: version,
            book: book,
            chapterNum: chapterNum,
            repo: repo,
          );
        }
        final chapter = snap.data!;
        return FutureBuilder<BibleChapter?>(
          future: parallelFuture,
          builder: (context, pSnap) {
            final parallelError =
                parallelVersionId != null &&
                    parallelVersionId != version.id &&
                    pSnap.connectionState == ConnectionState.done &&
                    pSnap.data == null
                ? 'Parallel translation ($parallelVersionId) is unavailable offline.'
                : null;
            return BibleChapterView(
              chapter: chapter,
              parallelChapter: pSnap.data,
              parallelAbbreviation: parallelVersionId,
              parallelError: parallelError,
              settings: sync.settings,
              palette: palette,
              annotations: annotations,
              selectedVerses: _selectedVerses,
              isRtl: version.isRtl,
              initialScrollOffset: _scrollOffsets[scrollKey] ?? 0,
              targetVerse: _bookId == book && _chapter == chapterNum
                  ? _targetVerse
                  : null,
              highlightTarget: _bookId == book && _chapter == chapterNum
                  ? _highlightTarget
                  : false,
              onToggleVerse: (v) {
                setState(() {
                  if (_selectedVerses.contains(v)) {
                    _selectedVerses.remove(v);
                  } else {
                    _selectedVerses.add(v);
                  }
                });
              },
              onOpenNote: (note) {
                final bookName = version.bookById(book)?.name ?? book;
                final refLabel = '$bookName $chapterNum:${note.verseStart}';
                unawaited(
                  showBibleNoteEditorSheet(
                    context,
                    refLabel: refLabel,
                    initialText: note.note ?? '',
                    onSave: (text) => sync.upsertNote(
                      existingId: note.id,
                      versionId: version.id,
                      book: book,
                      chapter: chapterNum,
                      verseStart: note.verseStart,
                      verseEnd: note.verseEnd,
                      note: text,
                    ),
                    onDelete: () => sync.deleteAnnotation(note.id),
                  ),
                );
              },
              onScrollOffsetChanged: (offset) {
                _scrollOffsets[scrollKey] = offset;
                if (_navButtonsVisible) {
                  setState(() => _navButtonsVisible = false);
                }
                _navIdleTimer?.cancel();
                _navIdleTimer = Timer(const Duration(milliseconds: 500), () {
                  if (mounted) setState(() => _navButtonsVisible = true);
                });
              },
              onReachedEnd: () {
                unawaited(
                  sync.markChapterRead(version.id, book, chapterNum),
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildChapterError(
    BuildContext context, {
    required Object? error,
    required BibleVersion version,
    required String book,
    required int chapterNum,
    required BibleRepository repo,
  }) {
    if (error is BibleRateLimitException) {
      _rateLimitTimer?.cancel();
      _rateLimitTimer = Timer(
        Duration(seconds: error.retryAfterSeconds),
        () {
          if (mounted) {
            setState(() {
              _chapterFutures.remove('${version.id}/$book/$chapterNum');
            });
          }
        },
      );
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'Please slow down a little. Retrying automatically…',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    final isOffline = !repo.isInstalled(version.id);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Card(
          key: const Key('bible-offline-card'),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.cloud_off_outlined, size: 36),
                const SizedBox(height: 12),
                Text(
                  isOffline
                      ? "You're offline. Download ${version.abbreviation} to read without internet."
                      : 'Could not load this chapter.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isOffline && version.offline.allowed)
                      FilledButton(
                        key: const Key('bible-offline-download-button'),
                        onPressed: () =>
                            unawaited(repo.downloadVersion(version)),
                        child: Text('Download ${version.abbreviation}'),
                      ),
                    if (isOffline && version.offline.allowed)
                      const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: () {
                        setState(() {
                          _chapterFutures.remove(
                            '${version.id}/$book/$chapterNum',
                          );
                        });
                      },
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPrevNextButtons(
    BuildContext context, {
    required List<BibleChapterRef> chapters,
    required int currentIndex,
    required BibleReadingPalette palette,
  }) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final visible = _navButtonsVisible && _selectedVerses.isEmpty;
    return Positioned(
      left: 14,
      right: 14,
      bottom: 16,
      child: IgnorePointer(
        ignoring: !visible,
        child: AnimatedOpacity(
          opacity: visible ? 1.0 : 0.0,
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 180),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              if (currentIndex > 0)
                FloatingActionButton.small(
                  heroTag: 'bible-prev',
                  key: const Key('bible-prev-chapter'),
                  tooltip: 'Previous chapter',
                  onPressed: () => _pageController?.previousPage(
                    duration: reduceMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 240),
                    curve: Curves.easeOutCubic,
                  ),
                  child: const Icon(Icons.chevron_left),
                )
              else
                const SizedBox(width: 40),
              if (currentIndex + 1 < chapters.length)
                FloatingActionButton.small(
                  heroTag: 'bible-next',
                  key: const Key('bible-next-chapter'),
                  tooltip: 'Next chapter',
                  onPressed: () => _pageController?.nextPage(
                    duration: reduceMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 240),
                    curve: Curves.easeOutCubic,
                  ),
                  child: const Icon(Icons.chevron_right),
                )
              else
                const SizedBox(width: 40),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSelectionBar(
    BuildContext context, {
    required BibleVersionsCatalog catalog,
    required BibleVersion version,
    required String bookName,
    required BibleRepository repo,
    required BibleSyncController sync,
    required ReadAloudController readAloud,
  }) {
    final sorted = _selectedVerses.toList()..sort();
    final firstV = sorted.first;
    final lastV = sorted.last;
    final refLabel = formatBibleVerseReference(
      bookName: bookName,
      chapter: _chapter,
      verses: sorted,
      versionAbbreviation: version.abbreviation,
    );
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Material(
      key: const Key('bible-selection-bar'),
      elevation: 6,
      color: colors.surfaceContainerHigh,
      borderRadius: const BorderRadius.vertical(
        top: Radius.circular(CompanionTheme.radiusLg),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      refLabel,
                      style: theme.textTheme.titleSmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  for (final c in BibleHighlightColor.values)
                    IconButton(
                      key: Key('highlight-dot-${c.name}'),
                      tooltip: 'Highlight ${c.name}',
                      constraints: const BoxConstraints(
                        minWidth: 36,
                        minHeight: 36,
                      ),
                      padding: EdgeInsets.zero,
                      onPressed: () => unawaited(
                        sync.upsertHighlight(
                          versionId: version.id,
                          book: _bookId,
                          chapter: _chapter,
                          verseStart: firstV,
                          verseEnd: lastV,
                          color: c,
                        ),
                      ),
                      icon: CircleAvatar(
                        radius: 11,
                        backgroundColor: BibleReadingPalette.swatchColor(c),
                      ),
                    ),
                  IconButton(
                    key: const Key('highlight-remove'),
                    tooltip: 'Remove highlight',
                    icon: const Icon(Icons.format_color_reset_outlined, size: 20),
                    onPressed: () {
                      for (final a in sync.annotationsForChapter(_bookId, _chapter)) {
                        if (a.kind == BibleAnnotationKind.highlight &&
                            sorted.any((v) => a.coversVerse(v))) {
                          unawaited(sync.deleteAnnotation(a.id));
                        }
                      }
                    },
                  ),
                  IconButton(
                    key: const Key('bible-selection-clear'),
                    tooltip: 'Clear selection',
                    icon: const Icon(Icons.close),
                    onPressed: () => setState(() => _selectedVerses.clear()),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _ActionChipBtn(
                      key: const Key('sel-bookmark'),
                      icon: Icons.bookmark_outline,
                      label: 'Bookmark',
                      onTap: () => unawaited(
                        sync.toggleBookmark(
                          versionId: version.id,
                          book: _bookId,
                          chapter: _chapter,
                          verseStart: firstV,
                          verseEnd: lastV,
                        ),
                      ),
                    ),
                    _ActionChipBtn(
                      key: const Key('sel-note'),
                      icon: Icons.sticky_note_2_outlined,
                      label: 'Note',
                      onTap: () => unawaited(
                        showBibleNoteEditorSheet(
                          context,
                          refLabel: refLabel,
                          initialText: '',
                          onSave: (text) => sync.upsertNote(
                            versionId: version.id,
                            book: _bookId,
                            chapter: _chapter,
                            verseStart: firstV,
                            verseEnd: lastV,
                            note: text,
                          ),
                        ),
                      ),
                    ),
                    _ActionChipBtn(
                      key: const Key('sel-copy'),
                      icon: Icons.copy,
                      label: 'Copy',
                      onTap: () async {
                        final text = await _formatShareText(
                          repo,
                          version,
                          bookName,
                          sorted,
                        );
                        await Clipboard.setData(ClipboardData(text: text));
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Copied')),
                          );
                        }
                      },
                    ),
                    _ActionChipBtn(
                      key: const Key('sel-share'),
                      icon: Icons.share_outlined,
                      label: 'Share',
                      onTap: () async {
                        final text = await _formatShareText(
                          repo,
                          version,
                          bookName,
                          sorted,
                        );
                        if (!context.mounted) return;
                        final box = context.findRenderObject() as RenderBox?;
                        final origin = box != null
                            ? box.localToGlobal(Offset.zero) & box.size
                            : const Rect.fromLTWH(0, 0, 100, 100);
                        await SharePlus.instance.share(
                          ShareParams(
                            text: text,
                            sharePositionOrigin: origin,
                          ),
                        );
                      },
                    ),
                    _ActionChipBtn(
                      key: const Key('sel-compare'),
                      icon: Icons.compare_arrows,
                      label: 'Compare',
                      onTap: () => unawaited(
                        showCompareVersesSheet(
                          context,
                          catalog: catalog,
                          book: _bookId,
                          bookName: bookName,
                          chapter: _chapter,
                          verses: sorted,
                          repo: repo,
                        ),
                      ),
                    ),
                    _ActionChipBtn(
                      key: const Key('sel-read-aloud'),
                      icon: Icons.volume_up_outlined,
                      label: 'Read aloud',
                      onTap: () async {
                        final ch = await _loadChapter(
                          repo,
                          version.id,
                          _bookId,
                          _chapter,
                        );
                        final spoken = sorted
                            .map((v) => ch.verses[v] ?? '')
                            .where((t) => t.isNotEmpty)
                            .join(' ');
                        await readAloud.toggle(
                          'bible-${version.id}-$_bookId-$_chapter',
                          spoken,
                          language: version.language,
                        );
                      },
                    ),
                    _ActionChipBtn(
                      key: const Key('sel-ask-noah'),
                      icon: Icons.chat_bubble_outline,
                      label: 'Ask Noah',
                      onTap: () async {
                        final ch = await _loadChapter(
                          repo,
                          version.id,
                          _bookId,
                          _chapter,
                        );
                        final excerpt = sorted
                            .map((v) => ch.verses[v] ?? '')
                            .where((t) => t.isNotEmpty)
                            .join(' ');
                        final refOnly = formatBibleVerseReference(
                          bookName: bookName,
                          chapter: _chapter,
                          verses: sorted,
                          versionAbbreviation: version.abbreviation,
                        );
                        ref.read(chatDraftPrefillProvider.notifier).state =
                            'Help me understand $refOnly: "$excerpt"';
                        ref.read(chatFocusedProvider.notifier).state = true;
                        ref.read(selectedTabProvider.notifier).state =
                            AppTab.chat;
                        setState(() => _selectedVerses.clear());
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<String> _formatShareText(
    BibleRepository repo,
    BibleVersion version,
    String bookName,
    List<int> sortedVerses,
  ) async {
    final ch = await _loadChapter(repo, version.id, _bookId, _chapter);
    return formatBibleShareText(
      chapter: ch,
      version: version,
      bookName: bookName,
      verses: sortedVerses,
    );
  }
}

/// Pure helper exposed for unit/widget testing of the exact Share/Copy format.
String formatBibleShareText({
  required BibleChapter chapter,
  required BibleVersion version,
  required String bookName,
  required List<int> verses,
}) {
  final sorted = verses.toSet().toList()..sort();
  final body = sorted.length == 1
      ? (chapter.verses[sorted.first] ?? '')
      : sorted
            .map((v) => '$v ${chapter.verses[v] ?? ''}'.trim())
            .where((s) => s.isNotEmpty)
            .join(' ');
  final refLine = formatBibleVerseReference(
    bookName: bookName,
    chapter: chapter.chapter,
    verses: sorted,
    versionAbbreviation: version.abbreviation,
  );
  final buf = StringBuffer('“$body”\n— $refLine');
  if (version.license.requiresAttributionOnShare &&
      version.license.attribution.isNotEmpty) {
    buf.write('\n${version.license.attribution}');
  }
  return buf.toString();
}

class _ActionChipBtn extends StatelessWidget {
  const _ActionChipBtn({
    required this.icon,
    required this.label,
    required this.onTap,
    super.key,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ActionChip(
        avatar: Icon(icon, size: 16),
        label: Text(label),
        onPressed: onTap,
      ),
    );
  }
}

class _ReadAloudMiniPlayer extends StatelessWidget {
  const _ReadAloudMiniPlayer({
    required this.label,
    required this.onStop,
  });

  final String label;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      elevation: 3,
      color: colors.primaryContainer,
      borderRadius: BorderRadius.circular(CompanionTheme.radiusMd),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Row(
          children: [
            Icon(Icons.volume_up, size: 18, color: colors.onPrimaryContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Reading $label',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.onPrimaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            IconButton(
              tooltip: 'Stop reading aloud',
              icon: Icon(Icons.stop, color: colors.onPrimaryContainer),
              onPressed: onStop,
            ),
          ],
        ),
      ),
    );
  }
}

class _ReaderSkeleton extends StatelessWidget {
  const _ReaderSkeleton();

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(
      context,
    ).colorScheme.onSurface.withValues(alpha: 0.08);
    return ListView(
      padding: const EdgeInsets.all(22),
      children: [
        Container(
          height: 28,
          width: 120,
          margin: const EdgeInsets.only(bottom: 18),
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(6),
          ),
        ),
        for (var i = 0; i < 10; i++)
          Container(
            height: 14,
            margin: EdgeInsets.only(bottom: i % 3 == 2 ? 18 : 10),
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
      ],
    );
  }
}
