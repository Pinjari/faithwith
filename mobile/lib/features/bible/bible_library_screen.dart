import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/bible/bible_models.dart';
import '../../core/bible/bible_reference_parser.dart';
import '../../core/bible/bible_repository.dart';
import '../../core/bible/bible_sync.dart';
import '../../core/chat_time.dart';
import '../translation_badge.dart';
import 'bible_theme.dart';

class BibleLibraryScreen extends ConsumerStatefulWidget {
  const BibleLibraryScreen({super.key});

  @override
  ConsumerState<BibleLibraryScreen> createState() => _BibleLibraryScreenState();
}

class _BibleLibraryScreenState extends ConsumerState<BibleLibraryScreen> {
  bool _sortCanonical = false;
  BibleHighlightColor? _colorFilter;

  @override
  Widget build(BuildContext context) {
    final sync = ref.watch(bibleSyncProvider);
    final repo = ref.watch(bibleRepositoryProvider);
    final catalog = repo.catalog;

    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Library'),
          actions: [
            IconButton(
              key: const Key('library-sort-toggle'),
              tooltip: _sortCanonical ? 'Sort by recent' : 'Group by book',
              icon: Icon(
                _sortCanonical ? Icons.schedule : Icons.sort_by_alpha,
              ),
              onPressed: () => setState(() => _sortCanonical = !_sortCanonical),
            ),
          ],
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Highlights'),
              Tab(text: 'Bookmarks'),
              Tab(text: 'Notes'),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _buildHighlightsTab(context, sync, catalog),
            _buildListTab(
              context,
              sync,
              catalog,
              kind: BibleAnnotationKind.bookmark,
              emptyText:
                  'Tap any verse while reading to save a bookmark here.',
            ),
            _buildListTab(
              context,
              sync,
              catalog,
              kind: BibleAnnotationKind.note,
              emptyText:
                  'Tap any verse while reading to write a personal note.',
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHighlightsTab(
    BuildContext context,
    BibleSyncController sync,
    BibleVersionsCatalog? catalog,
  ) {
    return Column(
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              ChoiceChip(
                label: const Text('All'),
                selected: _colorFilter == null,
                onSelected: (_) => setState(() => _colorFilter = null),
              ),
              const SizedBox(width: 8),
              for (final c in BibleHighlightColor.values) ...[
                ChoiceChip(
                  avatar: CircleAvatar(
                    backgroundColor: BibleReadingPalette.swatchColor(c),
                    radius: 7,
                  ),
                  label: Text(
                    c.name[0].toUpperCase() + c.name.substring(1),
                  ),
                  selected: _colorFilter == c,
                  onSelected: (_) => setState(
                    () => _colorFilter = _colorFilter == c ? null : c,
                  ),
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
        ),
        Expanded(
          child: _buildListTab(
            context,
            sync,
            catalog,
            kind: BibleAnnotationKind.highlight,
            colorFilter: _colorFilter,
            emptyText:
                'Tap any verse while reading to highlight it in colour.',
          ),
        ),
      ],
    );
  }

  Widget _buildListTab(
    BuildContext context,
    BibleSyncController sync,
    BibleVersionsCatalog? catalog, {
    required BibleAnnotationKind kind,
    BibleHighlightColor? colorFilter,
    required String emptyText,
  }) {
    var items = sync.annotations.where((a) {
      if (a.kind != kind) return false;
      if (colorFilter != null && a.color != colorFilter) return false;
      return true;
    }).toList();

    if (_sortCanonical) {
      final orderMap = <String, int>{};
      final books = catalog?.versions.firstOrNull?.books ?? defaultBibleCanonBooks;
      for (var i = 0; i < books.length; i++) {
        orderMap[books[i].id] = i;
      }
      items.sort((a, b) {
        final oa = orderMap[a.book] ?? 999;
        final ob = orderMap[b.book] ?? 999;
        if (oa != ob) return oa.compareTo(ob);
        if (a.chapter != b.chapter) return a.chapter.compareTo(b.chapter);
        return a.verseStart.compareTo(b.verseStart);
      });
    } else {
      items.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    }

    if (items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(emptyText, textAlign: TextAlign.center),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        final version = catalog?.versionById(item.versionId);
        final bookName =
            version?.bookById(item.book)?.name ??
            defaultBibleCanonBooks
                .where((b) => b.id == item.book)
                .firstOrNull
                ?.name ??
            item.book;
        final refText = item.verseStart == item.verseEnd
            ? '$bookName ${item.chapter}:${item.verseStart}'
            : '$bookName ${item.chapter}:${item.verseStart}-${item.verseEnd}';

        return Dismissible(
          key: ValueKey(item.id),
          direction: DismissDirection.endToStart,
          background: Container(
            alignment: AlignmentDirectional.centerEnd,
            padding: const EdgeInsetsDirectional.only(end: 20),
            color: Theme.of(context).colorScheme.errorContainer,
            child: Icon(
              Icons.delete_outline,
              color: Theme.of(context).colorScheme.onErrorContainer,
            ),
          ),
          onDismissed: (_) {
            unawaited(sync.deleteAnnotation(item.id));
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Removed $refText'),
                action: SnackBarAction(
                  label: 'Undo',
                  onPressed: () => unawaited(sync.restoreAnnotation(item)),
                ),
              ),
            );
          },
          child: ListTile(
            leading: item.kind == BibleAnnotationKind.highlight &&
                    item.color != null
                ? CircleAvatar(
                    radius: 10,
                    backgroundColor: BibleReadingPalette.swatchColor(
                      item.color!,
                    ),
                  )
                : Icon(
                    item.kind == BibleAnnotationKind.bookmark
                        ? Icons.bookmark_outline
                        : Icons.sticky_note_2_outlined,
                  ),
            title: Text(refText),
            subtitle: item.note != null && item.note!.isNotEmpty
                ? Text(
                    item.note!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  )
                : Text(item.versionId),
            trailing: item.kind == BibleAnnotationKind.note
                ? IconButton(
                    tooltip: 'Edit note',
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () => showBibleNoteEditorSheet(
                      context,
                      refLabel: refText,
                      initialText: item.note ?? '',
                      onSave: (text) => sync.upsertNote(
                        existingId: item.id,
                        versionId: item.versionId,
                        book: item.book,
                        chapter: item.chapter,
                        verseStart: item.verseStart,
                        verseEnd: item.verseEnd,
                        note: text,
                      ),
                      onDelete: () => sync.deleteAnnotation(item.id),
                    ),
                  )
                : null,
            onTap: () {
              Navigator.of(context).pop(
                BibleRef(
                  versionId: item.versionId,
                  book: item.book,
                  chapter: item.chapter,
                  verse: item.verseStart,
                ),
              );
            },
          ),
        );
      },
    );
  }
}

Future<void> showBibleNoteEditorSheet(
  BuildContext context, {
  required String refLabel,
  required String initialText,
  required Future<void> Function(String text) onSave,
  Future<void> Function()? onDelete,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _NoteEditorSheet(
      refLabel: refLabel,
      initialText: initialText,
      onSave: onSave,
      onDelete: onDelete,
    ),
  );
}

class _NoteEditorSheet extends StatefulWidget {
  const _NoteEditorSheet({
    required this.refLabel,
    required this.initialText,
    required this.onSave,
    this.onDelete,
  });

  final String refLabel;
  final String initialText;
  final Future<void> Function(String text) onSave;
  final Future<void> Function()? onDelete;

  @override
  State<_NoteEditorSheet> createState() => _NoteEditorSheetState();
}

class _NoteEditorSheetState extends State<_NoteEditorSheet> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );
  Timer? _autosave;

  @override
  void dispose() {
    _autosave?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        16,
        20,
        MediaQuery.viewInsetsOf(context).bottom + 20,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Note · ${widget.refLabel}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              if (widget.onDelete != null)
                IconButton(
                  tooltip: 'Delete note',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () async {
                    _autosave?.cancel();
                    await widget.onDelete!();
                    if (context.mounted) {
                      Navigator.of(context).pop();
                    }
                  },
                ),
              FilledButton(
                key: const Key('note-save'),
                onPressed: () async {
                  _autosave?.cancel();
                  final text = _controller.text.trim();
                  if (text.isNotEmpty) {
                    await widget.onSave(text);
                  }
                  if (context.mounted) {
                    Navigator.of(context).pop();
                  }
                },
                child: const Text('Done'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            key: const Key('note-editor-field'),
            controller: _controller,
            autofocus: true,
            maxLength: 2000,
            maxLines: 6,
            minLines: 4,
            decoration: const InputDecoration(
              hintText: 'Write your thoughts or prayer…',
            ),
            onChanged: (value) {
              _autosave?.cancel();
              _autosave = Timer(const Duration(milliseconds: 800), () {
                final text = value.trim();
                if (text.isNotEmpty) unawaited(widget.onSave(text));
              });
            },
          ),
        ],
      ),
    );
  }
}

class BibleHistoryScreen extends ConsumerWidget {
  const BibleHistoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sync = ref.watch(bibleSyncProvider);
    final repo = ref.watch(bibleRepositoryProvider);
    final history = sync.history;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Reading history'),
        actions: [
          if (history.isNotEmpty)
            TextButton(
              key: const Key('history-clear'),
              onPressed: () => unawaited(sync.clearHistory()),
              child: const Text('Clear'),
            ),
        ],
      ),
      body: history.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Chapters you read will appear here.',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : ListView.builder(
              itemCount: history.length,
              itemBuilder: (context, index) {
                final entry = history[index];
                final version = repo.catalog?.versionById(entry.versionId);
                final bookName =
                    version?.bookById(entry.book)?.name ?? entry.book;
                final rel = _relativeTime(entry.readAt);
                return ListTile(
                  leading: const Icon(Icons.menu_book_outlined),
                  title: Text('$bookName ${entry.chapter}'),
                  subtitle: Text('${version?.abbreviation ?? entry.versionId} · $rel'),
                  onTap: () => Navigator.of(context).pop(
                    BibleRef(
                      versionId: entry.versionId,
                      book: entry.book,
                      chapter: entry.chapter,
                    ),
                  ),
                );
              },
            ),
    );
  }

  String _relativeTime(int millis) {
    if (millis <= 0) return 'Recently';
    final dt = DateTime.fromMillisecondsSinceEpoch(millis);
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes} m ago';
    if (diff.inHours < 24) return '${diff.inHours} h ago';
    return formatChatDateSeparator(dt);
  }
}

class BiblePlansScreen extends ConsumerWidget {
  const BiblePlansScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sync = ref.watch(bibleSyncProvider);
    final plans = sync.plans;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Reading plans')),
      body: plans.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Reading plans will appear once connected.',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: plans.length,
              itemBuilder: (context, index) {
                final plan = plans[index];
                final prog = sync.planProgress
                    .where((p) => p.planId == plan.id)
                    .firstOrNull;
                final completedCount = prog?.completedDays.length ?? 0;
                final isComplete = prog != null && completedCount >= plan.days;
                final nextDay = prog != null ? sync.nextPlanDay(plan, prog) : null;

                return Card(
                  key: Key('plan-card-${plan.id}'),
                  margin: const EdgeInsets.only(bottom: 12),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                plan.title,
                                style: theme.textTheme.titleMedium,
                              ),
                            ),
                            Text(
                              '${plan.days} days',
                              style: theme.textTheme.labelMedium,
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(plan.description, style: theme.textTheme.bodyMedium),
                        if (prog != null) ...[
                          const SizedBox(height: 10),
                          LinearProgressIndicator(
                            value: (completedCount / plan.days).clamp(0.0, 1.0),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            isComplete
                                ? 'Plan complete. Well done!'
                                : '$completedCount of ${plan.days} days completed'
                                      '${completedCount > 0 ? " · $completedCount days in a row" : ""}',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                        const SizedBox(height: 12),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            if (prog == null)
                              FilledButton(
                                key: Key('plan-start-${plan.id}'),
                                onPressed: () =>
                                    unawaited(sync.startOrRestartPlan(plan.id)),
                                child: const Text('Start plan'),
                              )
                            else ...[
                              TextButton(
                                onPressed: () async {
                                  final ok = await showDialog<bool>(
                                    context: context,
                                    builder: (ctx) => AlertDialog(
                                      title: const Text('Stop reading plan?'),
                                      content: Text(
                                        'This will clear your progress in ${plan.title}.',
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () =>
                                              Navigator.of(ctx).pop(false),
                                          child: const Text('Cancel'),
                                        ),
                                        FilledButton(
                                          onPressed: () =>
                                              Navigator.of(ctx).pop(true),
                                          child: const Text('Stop'),
                                        ),
                                      ],
                                    ),
                                  );
                                  if (ok == true) {
                                    unawaited(sync.stopPlan(plan.id));
                                  }
                                },
                                child: const Text('Stop'),
                              ),
                              const SizedBox(width: 8),
                              if (nextDay != null &&
                                  nextDay <= plan.readings.length &&
                                  plan.readings[nextDay - 1].isNotEmpty)
                                FilledButton(
                                  onPressed: () {
                                    final target =
                                        plan.readings[nextDay - 1].first;
                                    Navigator.of(context).pop(
                                      BibleRef(
                                        book: target.book,
                                        chapter: target.chapter,
                                      ),
                                    );
                                  },
                                  child: Text('Read Day $nextDay'),
                                )
                              else
                                FilledButton.tonal(
                                  onPressed: () => unawaited(
                                    sync.startOrRestartPlan(plan.id),
                                  ),
                                  child: const Text('Restart'),
                                ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}

Future<void> showCompareVersesSheet(
  BuildContext context, {
  required BibleVersionsCatalog catalog,
  required String book,
  required String bookName,
  required int chapter,
  required List<int> verses,
  required BibleRepository repo,
}) {
  final refLabel = formatBibleVerseReference(
    bookName: bookName,
    chapter: chapter,
    verses: verses,
  );
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      minChildSize: 0.45,
      maxChildSize: 0.92,
      builder: (context, scrollController) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Compare · $refLabel',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.separated(
              controller: scrollController,
              padding: const EdgeInsets.all(16),
              itemCount: catalog.versions.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final v = catalog.versions[index];
                return _CompareVersionCard(
                  version: v,
                  book: book,
                  bookName: bookName,
                  chapter: chapter,
                  verses: verses,
                  repo: repo,
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}

class _CompareVersionCard extends StatefulWidget {
  const _CompareVersionCard({
    required this.version,
    required this.book,
    required this.bookName,
    required this.chapter,
    required this.verses,
    required this.repo,
  });

  final BibleVersion version;
  final String book;
  final String bookName;
  final int chapter;
  final List<int> verses;
  final BibleRepository repo;

  @override
  State<_CompareVersionCard> createState() => _CompareVersionCardState();
}

class _CompareVersionCardState extends State<_CompareVersionCard> {
  late Future<BibleChapter> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.repo.getChapter(
      widget.version.id,
      widget.book,
      widget.chapter,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: FutureBuilder<BibleChapter>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState == ConnectionState.waiting) {
              return Row(
                children: [
                  TranslationBadge(translation: widget.version.abbreviation),
                  const SizedBox(width: 12),
                  const Text('Loading…'),
                ],
              );
            }
            if (snap.hasError || !snap.hasData) {
              return Row(
                children: [
                  TranslationBadge(translation: widget.version.abbreviation),
                  const SizedBox(width: 12),
                  const Expanded(child: Text('Unavailable offline.')),
                ],
              );
            }
            final ch = snap.data!;
            final sorted = widget.verses.toList()..sort();
            final text = sorted
                .map((v) => ch.verses[v] ?? '')
                .where((t) => t.isNotEmpty)
                .join(' ');
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    TranslationBadge(translation: widget.version.abbreviation),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        widget.version.name,
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Copy',
                      icon: const Icon(Icons.copy, size: 18),
                      onPressed: () {
                        final refStr = formatBibleVerseReference(
                          bookName: widget.bookName,
                          chapter: widget.chapter,
                          verses: sorted,
                          versionAbbreviation: widget.version.abbreviation,
                        );
                        Clipboard.setData(ClipboardData(text: '“$text”\n— $refStr'));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Copied')),
                        );
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(text),
              ],
            );
          },
        ),
      ),
    );
  }
}
