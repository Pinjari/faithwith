import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/bible/bible_models.dart';
import '../../core/bible/bible_repository.dart';
import '../../core/bible/bible_sync.dart';
import '../../core/theme.dart';

class BibleSearchScreen extends ConsumerStatefulWidget {
  const BibleSearchScreen({
    required this.version,
    required this.currentBook,
    super.key,
  });

  final BibleVersion version;
  final String currentBook;

  @override
  ConsumerState<BibleSearchScreen> createState() => _BibleSearchScreenState();
}

class _BibleSearchScreenState extends ConsumerState<BibleSearchScreen> {
  final _controller = TextEditingController();
  final _scroll = ScrollController();
  Timer? _debounce;
  String _scope = 'all';
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;
  BibleRef? _reference;
  List<BibleSearchHit> _results = const [];
  String? _nextCursor;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 200 &&
        !_loadingMore &&
        _nextCursor != null) {
      unawaited(_loadMore());
    }
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    final trimmed = value.trim();
    if (trimmed.length < 2) {
      setState(() {
        _loading = false;
        _error = null;
        _reference = null;
        _results = const [];
        _nextCursor = null;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 400), () {
      if (mounted) unawaited(_runSearch(trimmed));
    });
  }

  Future<void> _runSearch(String query) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await ref
          .read(bibleRepositoryProvider)
          .search(widget.version.id, query, scope: _scope);
      if (!mounted) return;
      unawaited(ref.read(bibleSyncProvider).addRecentSearch(query));
      setState(() {
        _loading = false;
        _reference = page.reference;
        _results = page.results;
        _nextCursor = page.nextCursor;
      });
    } on BibleRateLimitException {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Please slow down a little and try again.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Search needs internet or a downloaded translation.';
      });
    }
  }

  Future<void> _loadMore() async {
    final cursor = _nextCursor;
    final query = _controller.text.trim();
    if (cursor == null || query.length < 2) return;
    setState(() => _loadingMore = true);
    try {
      final page = await ref
          .read(bibleRepositoryProvider)
          .search(widget.version.id, query, scope: _scope, cursor: cursor);
      if (!mounted) return;
      setState(() {
        _loadingMore = false;
        _results = [..._results, ...page.results];
        _nextCursor = page.nextCursor;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sync = ref.watch(bibleSyncProvider);
    final recent = sync.recentSearches;
    final bookName =
        widget.version.bookById(widget.currentBook)?.name ?? widget.currentBook;
    final query = _controller.text.trim();

    return Scaffold(
      appBar: AppBar(
        title: TextField(
          key: const Key('bible-search-input'),
          controller: _controller,
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: 'Search ${widget.version.abbreviation} or e.g. John 3:16',
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            filled: false,
          ),
          onChanged: _onQueryChanged,
          onSubmitted: (v) {
            if (v.trim().length >= 2) unawaited(_runSearch(v.trim()));
          },
        ),
        actions: [
          if (_controller.text.isNotEmpty)
            IconButton(
              tooltip: 'Clear',
              icon: const Icon(Icons.close),
              onPressed: () {
                _controller.clear();
                _onQueryChanged('');
              },
            ),
        ],
      ),
      body: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(
              children: [
                _scopeChip('all', 'All'),
                const SizedBox(width: 8),
                _scopeChip('ot', 'Old Testament'),
                const SizedBox(width: 8),
                _scopeChip('nt', 'New Testament'),
                const SizedBox(width: 8),
                _scopeChip('book:${widget.currentBook}', bookName),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: query.length < 2
                ? _buildRecent(context, sync, recent)
                : _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(_error!, textAlign: TextAlign.center),
                    ),
                  )
                : _buildResults(context),
          ),
        ],
      ),
    );
  }

  Widget _scopeChip(String value, String label) {
    return ChoiceChip(
      key: Key('search-scope-$value'),
      label: Text(label),
      selected: _scope == value,
      onSelected: (_) {
        setState(() => _scope = value);
        final q = _controller.text.trim();
        if (q.length >= 2) unawaited(_runSearch(q));
      },
    );
  }

  Widget _buildRecent(
    BuildContext context,
    BibleSyncController sync,
    List<String> recent,
  ) {
    if (recent.isEmpty) {
      return const Center(
        child: Text('Type at least 2 characters to search Scripture.'),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Text(
              'Recent searches',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const Spacer(),
            TextButton(
              onPressed: () => unawaited(sync.clearRecentSearches()),
              child: const Text('Clear'),
            ),
          ],
        ),
        for (final q in recent)
          ListTile(
            leading: const Icon(Icons.history),
            title: Text(q),
            onTap: () {
              _controller.text = q;
              unawaited(_runSearch(q));
            },
          ),
      ],
    );
  }

  Widget _buildResults(BuildContext context) {
    if (_reference == null && _results.isEmpty) {
      return const Center(child: Text('No matching verses found.'));
    }
    final accent = CompanionTheme.scriptureAccent(context);
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount:
          (_reference != null ? 1 : 0) + _results.length + (_loadingMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (_reference != null && index == 0) {
          final r = _reference!;
          final bookName = widget.version.bookById(r.book)?.name ?? r.book;
          final refLabel = r.verse != null
              ? '$bookName ${r.chapter}:${r.verse}${r.verseEnd != null ? '-${r.verseEnd}' : ''}'
              : '$bookName ${r.chapter}';
          return ListTile(
            key: const Key('search-go-to-ref'),
            leading: Icon(Icons.arrow_forward_rounded, color: accent),
            title: Text(
              'Go to $refLabel',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            onTap: () => Navigator.of(context).pop(
              BibleRef(
                versionId: widget.version.id,
                book: r.book,
                chapter: r.chapter,
                verse: r.verse,
                verseEnd: r.verseEnd,
              ),
            ),
          );
        }
        final hitIdx = index - (_reference != null ? 1 : 0);
        if (hitIdx >= _results.length) {
          return const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          );
        }
        final hit = _results[hitIdx];
        final bookName = widget.version.bookById(hit.book)?.name ?? hit.book;
        return ListTile(
          key: Key('search-hit-$hitIdx'),
          title: Text(
            '$bookName ${hit.chapter}:${hit.verse}',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          subtitle: _SnippetText(snippet: hit.snippet, accent: accent),
          onTap: () => Navigator.of(context).pop(
            BibleRef(
              versionId: widget.version.id,
              book: hit.book,
              chapter: hit.chapter,
              verse: hit.verse,
            ),
          ),
        );
      },
    );
  }
}

class _SnippetText extends StatelessWidget {
  const _SnippetText({required this.snippet, required this.accent});

  final String snippet;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final spans = <InlineSpan>[];
    final regex = RegExp(r'\[([^\]]+)\]');
    var cursor = 0;
    for (final match in regex.allMatches(snippet)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: snippet.substring(cursor, match.start)));
      }
      spans.add(
        TextSpan(
          text: match.group(1),
          style: TextStyle(fontWeight: FontWeight.w700, color: accent),
        ),
      );
      cursor = match.end;
    }
    if (cursor < snippet.length) {
      spans.add(TextSpan(text: snippet.substring(cursor)));
    }
    return Text.rich(TextSpan(children: spans));
  }
}
