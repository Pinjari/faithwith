import 'package:material_ui/material_ui.dart';

import '../../core/bible/bible_models.dart';
import '../../core/bible/bible_reference_parser.dart';
import '../../core/theme.dart';

Future<BibleRef?> showBiblePassagePicker(
  BuildContext context, {
  required BibleVersion version,
  required String currentBook,
  required int currentChapter,
  required List<BibleHistoryEntry> history,
}) {
  return showModalBottomSheet<BibleRef>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.92,
      minChildSize: 0.6,
      maxChildSize: 0.96,
      builder: (context, scrollController) => _PassagePickerSheet(
        version: version,
        currentBook: currentBook,
        currentChapter: currentChapter,
        history: history,
        scrollController: scrollController,
      ),
    ),
  );
}

class _PassagePickerSheet extends StatefulWidget {
  const _PassagePickerSheet({
    required this.version,
    required this.currentBook,
    required this.currentChapter,
    required this.history,
    required this.scrollController,
  });

  final BibleVersion version;
  final String currentBook;
  final int currentChapter;
  final List<BibleHistoryEntry> history;
  final ScrollController scrollController;

  @override
  State<_PassagePickerSheet> createState() => _PassagePickerSheetState();
}

class _PassagePickerSheetState extends State<_PassagePickerSheet> {
  String _testament = 'OT';
  String _filter = '';
  BibleBook? _selectedBook;
  int? _selectedChapter;

  @override
  void initState() {
    super.initState();
    final current = widget.version.bookById(widget.currentBook);
    if (current != null) {
      _testament = current.testament;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final recent = _recentUniqueChapters();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
          child: Row(
            children: [
              if (_selectedBook != null)
                IconButton(
                  key: const Key('picker-back'),
                  tooltip: 'Back',
                  icon: const Icon(Icons.arrow_back),
                  onPressed: () {
                    setState(() {
                      if (_selectedChapter != null) {
                        _selectedChapter = null;
                      } else {
                        _selectedBook = null;
                      }
                    });
                  },
                ),
              Expanded(
                child: Text(
                  _selectedChapter != null
                      ? '${_selectedBook!.name} $_selectedChapter'
                      : _selectedBook?.name ?? 'Choose a passage',
                  style: theme.textTheme.titleLarge,
                ),
              ),
              IconButton(
                key: const Key('picker-close'),
                tooltip: 'Close',
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
        ),
        if (_selectedBook == null) ...[
          if (recent.isNotEmpty)
            SizedBox(
              height: 40,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                scrollDirection: Axis.horizontal,
                itemCount: recent.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final entry = recent[index];
                  final name =
                      widget.version.bookById(entry.book)?.shortName ??
                      entry.book;
                  return ActionChip(
                    key: Key('picker-recent-${entry.book}-${entry.chapter}'),
                    label: Text('$name ${entry.chapter}'),
                    onPressed: () => Navigator.of(context).pop(
                      BibleRef(
                        versionId: widget.version.id,
                        book: entry.book,
                        chapter: entry.chapter,
                      ),
                    ),
                  );
                },
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
            child: TextField(
              key: const Key('picker-filter'),
              decoration: const InputDecoration(
                hintText: 'Find a book',
                prefixIcon: Icon(Icons.search),
                isDense: true,
              ),
              onChanged: (v) => setState(() => _filter = v.trim()),
            ),
          ),
          if (_filter.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'OT', label: Text('Old Testament')),
                  ButtonSegment(value: 'NT', label: Text('New Testament')),
                ],
                selected: {_testament},
                onSelectionChanged: (sel) =>
                    setState(() => _testament = sel.first),
              ),
            ),
          const SizedBox(height: 6),
          Expanded(child: _buildBookGrid(context, colors)),
        ] else if (_selectedChapter == null) ...[
          Expanded(child: _buildChapterGrid(context, colors)),
        ] else ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const Key('picker-open-chapter'),
                onPressed: () => Navigator.of(context).pop(
                  BibleRef(
                    versionId: widget.version.id,
                    book: _selectedBook!.id,
                    chapter: _selectedChapter!,
                  ),
                ),
                child: Text(
                  'Open ${_selectedBook!.name} $_selectedChapter',
                ),
              ),
            ),
          ),
          Expanded(child: _buildVerseGrid(context, colors)),
        ],
      ],
    );
  }

  List<BibleHistoryEntry> _recentUniqueChapters() {
    final seen = <String>{};
    final out = <BibleHistoryEntry>[];
    for (final h in widget.history) {
      final k = '${h.book}/${h.chapter}';
      if (seen.add(k)) {
        out.add(h);
        if (out.length >= 5) break;
      }
    }
    return out;
  }

  Widget _buildBookGrid(BuildContext context, ColorScheme colors) {
    final normFilter = stripBibleAccents(_filter).toLowerCase();
    final books = widget.version.books.where((b) {
      if (normFilter.isNotEmpty) {
        return stripBibleAccents(b.name).toLowerCase().contains(normFilter) ||
            stripBibleAccents(b.shortName).toLowerCase().contains(normFilter) ||
            b.aliases.any(
              (a) => stripBibleAccents(a).toLowerCase().contains(normFilter),
            );
      }
      return b.testament == _testament;
    }).toList(growable: false);

    final width = MediaQuery.sizeOf(context).width;
    final cols = width >= 720 ? 3 : 2;
    return GridView.builder(
      controller: widget.scrollController,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: cols,
        childAspectRatio: 3.1,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: books.length,
      itemBuilder: (context, index) {
        final book = books[index];
        final isCurrent = book.id == widget.currentBook;
        return InkWell(
          key: Key('picker-book-${book.id}'),
          borderRadius: BorderRadius.circular(CompanionTheme.radiusSm),
          onTap: () => setState(() => _selectedBook = book),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            alignment: AlignmentDirectional.centerStart,
            decoration: BoxDecoration(
              color: isCurrent
                  ? colors.primaryContainer
                  : colors.surfaceContainerLow,
              borderRadius: BorderRadius.circular(CompanionTheme.radiusSm),
              border: Border.all(
                color: isCurrent
                    ? colors.primary
                    : colors.outlineVariant.withValues(alpha: 0.6),
              ),
            ),
            child: Text(
              book.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
                color: isCurrent
                    ? colors.onPrimaryContainer
                    : colors.onSurface,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildChapterGrid(BuildContext context, ColorScheme colors) {
    final book = _selectedBook!;
    final width = MediaQuery.sizeOf(context).width;
    final cols = width >= 720 ? 8 : 5;
    return GridView.builder(
      controller: widget.scrollController,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: cols,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
      ),
      itemCount: book.chapters,
      itemBuilder: (context, index) {
        final ch = index + 1;
        final isCurrent =
            book.id == widget.currentBook && ch == widget.currentChapter;
        return InkWell(
          key: Key('picker-chapter-$ch'),
          customBorder: const CircleBorder(),
          onTap: () => Navigator.of(context).pop(
            BibleRef(
              versionId: widget.version.id,
              book: book.id,
              chapter: ch,
            ),
          ),
          onLongPress: () => setState(() => _selectedChapter = ch),
          child: Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isCurrent ? colors.primary : colors.surfaceContainerLow,
              border: Border.all(
                color: isCurrent
                    ? colors.primary
                    : colors.outlineVariant.withValues(alpha: 0.7),
              ),
            ),
            alignment: Alignment.center,
            child: Text(
              '$ch',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
                color: isCurrent ? colors.onPrimary : colors.onSurface,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildVerseGrid(BuildContext context, ColorScheme colors) {
    // Optional verse jump grid (up to 60 quick verses, or 176 for PSA 119).
    final maxVerses =
        (_selectedBook?.id == 'PSA' && _selectedChapter == 119) ? 176 : 60;
    return GridView.builder(
      controller: widget.scrollController,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 6,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: maxVerses,
      itemBuilder: (context, index) {
        final v = index + 1;
        return InkWell(
          key: Key('picker-verse-$v'),
          customBorder: const CircleBorder(),
          onTap: () => Navigator.of(context).pop(
            BibleRef(
              versionId: widget.version.id,
              book: _selectedBook!.id,
              chapter: _selectedChapter!,
              verse: v,
            ),
          ),
          child: Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: colors.surfaceContainerLow,
              border: Border.all(
                color: colors.outlineVariant.withValues(alpha: 0.7),
              ),
            ),
            alignment: Alignment.center,
            child: Text('$v'),
          ),
        );
      },
    );
  }
}
