import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/bible/bible_models.dart';
import '../../core/theme.dart';
import 'bible_theme.dart';

class BibleChapterView extends StatefulWidget {
  const BibleChapterView({
    required this.chapter,
    required this.settings,
    required this.palette,
    required this.annotations,
    required this.selectedVerses,
    required this.onToggleVerse,
    this.parallelChapter,
    this.parallelAbbreviation,
    this.parallelError,
    this.isRtl = false,
    this.initialScrollOffset = 0,
    this.targetVerse,
    this.highlightTarget = false,
    this.scrollController,
    this.onOpenNote,
    this.onScrollOffsetChanged,
    this.onReachedEnd,
    super.key,
  });

  final BibleChapter chapter;
  final BibleChapter? parallelChapter;
  final String? parallelAbbreviation;
  final String? parallelError;
  final BibleReaderSettings settings;
  final BibleReadingPalette palette;
  final List<BibleAnnotation> annotations;
  final Set<int> selectedVerses;
  final ValueChanged<int> onToggleVerse;
  final bool isRtl;
  final double initialScrollOffset;
  final int? targetVerse;
  final bool highlightTarget;
  final ScrollController? scrollController;
  final ValueChanged<BibleAnnotation>? onOpenNote;
  final ValueChanged<double>? onScrollOffsetChanged;
  final VoidCallback? onReachedEnd;

  @override
  State<BibleChapterView> createState() => _BibleChapterViewState();
}

class _BibleChapterViewState extends State<BibleChapterView>
    with SingleTickerProviderStateMixin {
  late ScrollController _scroll;
  bool _ownsController = false;
  bool _reportedEnd = false;
  late AnimationController _flashController;
  final Map<int, GlobalKey> _verseKeys = {};

  @override
  void initState() {
    super.initState();
    if (widget.scrollController != null) {
      _scroll = widget.scrollController!;
    } else {
      _ownsController = true;
      _scroll = ScrollController(
        initialScrollOffset: widget.initialScrollOffset,
      );
    }
    _scroll.addListener(_onScroll);
    _flashController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
    if (widget.targetVerse != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToTarget());
    }
  }

  @override
  void didUpdateWidget(covariant BibleChapterView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.chapter.book != oldWidget.chapter.book ||
        widget.chapter.chapter != oldWidget.chapter.chapter ||
        widget.chapter.version != oldWidget.chapter.version) {
      _reportedEnd = false;
      _verseKeys.clear();
    }
    if (widget.targetVerse != null &&
        (widget.targetVerse != oldWidget.targetVerse ||
            widget.highlightTarget && !oldWidget.highlightTarget)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToTarget());
    }
  }

  void _scrollToTarget() {
    if (!mounted) return;
    final tv = widget.targetVerse;
    if (tv != null) {
      final key = _verseKeys[tv];
      final ctx = key?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.2,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
        );
      }
      if (widget.highlightTarget && !MediaQuery.disableAnimationsOf(context)) {
        _flashController.forward(from: 0);
      }
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    widget.onScrollOffsetChanged?.call(pos.pixels);
    if (!_reportedEnd &&
        pos.maxScrollExtent > 0 &&
        pos.pixels >= pos.maxScrollExtent - 80) {
      _reportedEnd = true;
      widget.onReachedEnd?.call();
    } else if (!_reportedEnd && pos.maxScrollExtent <= 0) {
      _reportedEnd = true;
      widget.onReachedEnd?.call();
    }
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    if (_ownsController) _scroll.dispose();
    _flashController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final blocks = widget.chapter.blocks;
    final width = MediaQuery.sizeOf(context).width;
    final horizontalPad = width >= 720 ? 32.0 : 20.0;

    final Widget content;
    if (widget.parallelChapter != null) {
      if (width >= 720) {
        content = _buildWideParallel(context, horizontalPad);
      } else {
        content = _buildInterleavedParallel(context, horizontalPad);
      }
    } else {
      content = ListView.builder(
        key: Key(
          'chapter-list-${widget.chapter.version}-${widget.chapter.book}-${widget.chapter.chapter}',
        ),
        controller: _scroll,
        padding: EdgeInsets.fromLTRB(horizontalPad, 14, horizontalPad, 96),
        itemCount: blocks.length + 3,
        itemBuilder: (context, index) {
          if (index == 0) return _buildTopNotices(context);
          if (index == 1) return _buildChapterDropHeader(context);
          if (index == blocks.length + 2) return _buildAttribution(context);
          final block = blocks[index - 2];
          return _buildBlock(context, block);
        },
      );
    }

    return Directionality(
      textDirection: widget.isRtl ? TextDirection.rtl : TextDirection.ltr,
      child: content,
    );
  }

  Widget _buildTopNotices(BuildContext context) {
    final notices = <Widget>[];
    if (widget.chapter.isStale) {
      notices.add(
        _NoticeBanner(
          palette: widget.palette,
          icon: Icons.cloud_off_outlined,
          text: 'Showing offline copy',
        ),
      );
    }
    if (widget.parallelError != null) {
      notices.add(
        _NoticeBanner(
          palette: widget.palette,
          icon: Icons.info_outline,
          text: widget.parallelError!,
        ),
      );
    }
    if (notices.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(children: notices),
    );
  }

  Widget _buildChapterDropHeader(BuildContext context) {
    final palette = widget.palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            '${widget.chapter.chapter}',
            style: TextStyle(
              fontFamily: CompanionTheme.serifFamily,
              fontSize: widget.settings.fontSize * 2.1,
              fontWeight: FontWeight.w700,
              height: 1.0,
              color: palette.headingAccent,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              widget.chapter.bookName,
              style: TextStyle(
                fontFamily: CompanionTheme.serifFamily,
                fontSize: widget.settings.fontSize * 0.95,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.4,
                color: palette.mutedText,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBlock(BuildContext context, BibleBlock block) {
    final settings = widget.settings;
    final palette = widget.palette;
    switch (block.type) {
      case BibleBlockType.heading:
        if (!settings.showHeadings || (block.text ?? '').isEmpty) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 6),
          child: Text(
            block.text!,
            style: TextStyle(
              fontFamily: settings.serif ? CompanionTheme.serifFamily : null,
              fontSize: (settings.fontSize * 0.82).clamp(12.0, 24.0),
              fontWeight: FontWeight.w700,
              letterSpacing: 0.8,
              color: palette.headingAccent,
            ),
          ),
        );

      case BibleBlockType.breakBlock:
        return const SizedBox(height: 14);

      case BibleBlockType.paragraph:
        if (settings.versePerLine) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final item in block.items)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: _buildRichItems(context, [item], indentPx: 0),
                ),
            ],
          );
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _buildRichItems(context, block.items, indentPx: 0, firstLineIndent: true),
        );

      case BibleBlockType.poetry:
        final indentPx = block.indent * 16.0;
        return Padding(
          padding: EdgeInsetsDirectional.only(start: indentPx, bottom: 4),
          child: _buildRichItems(context, block.items, indentPx: indentPx),
        );
    }
  }

  Widget _buildRichItems(
    BuildContext context,
    List<BibleVerseItem> items, {
    required double indentPx,
    bool firstLineIndent = false,
  }) {
    final settings = widget.settings;
    final palette = widget.palette;
    final baseStyle = TextStyle(
      fontFamily: settings.serif ? CompanionTheme.serifFamily : null,
      fontSize: settings.fontSize,
      height: settings.lineHeight,
      color: palette.text,
    );

    final spans = <InlineSpan>[];
    if (firstLineIndent && items.isNotEmpty && !items.first.cont) {
      spans.add(const WidgetSpan(child: SizedBox(width: 18)));
    }

    for (var idx = 0; idx < items.length; idx++) {
      final item = items[idx];
      final v = item.v;
      final isSelected = widget.selectedVerses.contains(v);
      final highlight = _highlightForVerse(v);
      final hasBookmark = _hasBookmarkForVerse(v);
      final note = _noteForVerse(v);
      final isTarget = widget.targetVerse == v && widget.highlightTarget;

      Color? bgColor;
      if (isSelected) {
        bgColor = palette.selectionBackground;
      } else if (highlight?.color != null) {
        bgColor = palette.highlightTint(highlight!.color!);
      }

      if (!item.cont) {
        final key = _verseKeys.putIfAbsent(v, () => GlobalKey());
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Semantics(
              key: key,
              label:
                  'Verse $v. ${widget.chapter.verses[v] ?? item.text}${isSelected ? ", selected" : ""}',
              selected: isSelected,
              child: GestureDetector(
                onTap: () => widget.onToggleVerse(v),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (settings.showVerseNumbers)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 4),
                        child: Text(
                          '$v',
                          style: TextStyle(
                            fontSize: (settings.fontSize * 0.65).clamp(
                              10.0,
                              18.0,
                            ),
                            fontWeight: FontWeight.w600,
                            color: palette.mutedText,
                          ),
                        ),
                      ),
                    if (hasBookmark)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 2),
                        child: Icon(
                          Icons.bookmark,
                          size: (settings.fontSize * 0.72).clamp(12.0, 20.0),
                          color: palette.headingAccent,
                        ),
                      ),
                    if (note != null)
                      GestureDetector(
                        onTap: () => widget.onOpenNote?.call(note),
                        child: Padding(
                          padding: const EdgeInsetsDirectional.only(end: 3),
                          child: Icon(
                            Icons.sticky_note_2_outlined,
                            size: (settings.fontSize * 0.72).clamp(12.0, 20.0),
                            color: palette.headingAccent,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      }

      final recognizer = TapGestureRecognizer()
        ..onTap = () => widget.onToggleVerse(v);

      final textSpans = _buildWjSpans(
        item.text,
        item.wj,
        baseStyle: baseStyle.copyWith(
          backgroundColor: bgColor,
          decoration: isSelected ? TextDecoration.underline : null,
          decorationColor: palette.selectionUnderline,
        ),
        redColor: settings.showRedLetters ? palette.redLetter : null,
        recognizer: recognizer,
      );
      spans.addAll(textSpans);
      if (idx < items.length - 1) {
        spans.add(const TextSpan(text: ' '));
      }

      if (isTarget) {
        return AnimatedBuilder(
          animation: _flashController,
          builder: (context, child) {
            final t = 1.0 - _flashController.value;
            final flash = palette.targetFlash.withValues(
              alpha: palette.targetFlash.a * t,
            );
            return Container(
              decoration: BoxDecoration(
                color: flash,
                borderRadius: BorderRadius.circular(6),
              ),
              child: child,
            );
          },
          child: GestureDetector(
            onLongPress: () => widget.onToggleVerse(v),
            child: Text.rich(TextSpan(children: spans)),
          ),
        );
      }
    }

    return GestureDetector(
      onLongPress: items.isNotEmpty
          ? () => widget.onToggleVerse(items.first.v)
          : null,
      child: Text.rich(TextSpan(children: spans)),
    );
  }

  List<InlineSpan> _buildWjSpans(
    String text,
    List<BibleWjRange> wj, {
    required TextStyle baseStyle,
    required Color? redColor,
    required GestureRecognizer recognizer,
  }) {
    if (redColor == null || wj.isEmpty) {
      return [
        TextSpan(text: text, style: baseStyle, recognizer: recognizer),
      ];
    }
    final sorted = List<BibleWjRange>.from(wj)
      ..sort((a, b) => a.start.compareTo(b.start));
    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final range in sorted) {
      final start = range.start.clamp(0, text.length);
      final end = range.end.clamp(start, text.length);
      if (start > cursor) {
        spans.add(
          TextSpan(
            text: text.substring(cursor, start),
            style: baseStyle,
            recognizer: recognizer,
          ),
        );
      }
      if (end > start) {
        spans.add(
          TextSpan(
            text: text.substring(start, end),
            style: baseStyle.copyWith(color: redColor),
            recognizer: recognizer,
          ),
        );
      }
      cursor = end;
    }
    if (cursor < text.length) {
      spans.add(
        TextSpan(
          text: text.substring(cursor),
          style: baseStyle,
          recognizer: recognizer,
        ),
      );
    }
    return spans;
  }

  BibleAnnotation? _highlightForVerse(int v) {
    for (final a in widget.annotations) {
      if (a.kind == BibleAnnotationKind.highlight && a.coversVerse(v)) {
        return a;
      }
    }
    return null;
  }

  bool _hasBookmarkForVerse(int v) => widget.annotations.any(
    (a) => a.kind == BibleAnnotationKind.bookmark && a.coversVerse(v),
  );

  BibleAnnotation? _noteForVerse(int v) {
    for (final a in widget.annotations) {
      if (a.kind == BibleAnnotationKind.note && a.coversVerse(v)) return a;
    }
    return null;
  }

  Widget _buildAttribution(BuildContext context) {
    final attr = widget.chapter.attribution;
    if (attr.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Text(
        attr,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: widget.palette.mutedText,
        ),
      ),
    );
  }

  Widget _buildInterleavedParallel(BuildContext context, double horizontalPad) {
    final primary = widget.chapter;
    final secondary = widget.parallelChapter!;
    final verseNums = primary.verses.keys.toList()..sort();
    final abbr = widget.parallelAbbreviation ?? secondary.version;
    return ListView.builder(
      controller: _scroll,
      padding: EdgeInsets.fromLTRB(horizontalPad, 14, horizontalPad, 96),
      itemCount: verseNums.length + 3,
      itemBuilder: (context, index) {
        if (index == 0) return _buildTopNotices(context);
        if (index == 1) return _buildChapterDropHeader(context);
        if (index == verseNums.length + 2) return _buildAttribution(context);
        final v = verseNums[index - 2];
        final pText = primary.verses[v] ?? '';
        final sText = secondary.verses[v];
        final isSelected = widget.selectedVerses.contains(v);
        return InkWell(
          onTap: () => widget.onToggleVerse(v),
          child: Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            decoration: BoxDecoration(
              color: isSelected ? widget.palette.selectionBackground : null,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  widget.settings.showVerseNumbers ? '$v  $pText' : pText,
                  style: TextStyle(
                    fontFamily: widget.settings.serif
                        ? CompanionTheme.serifFamily
                        : null,
                    fontSize: widget.settings.fontSize,
                    height: widget.settings.lineHeight,
                    color: widget.palette.text,
                  ),
                ),
                if (sText != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    '$abbr · $sText',
                    style: TextStyle(
                      fontFamily: widget.settings.serif
                          ? CompanionTheme.serifFamily
                          : null,
                      fontSize: (widget.settings.fontSize * 0.88).clamp(
                        12.0,
                        28.0,
                      ),
                      height: widget.settings.lineHeight,
                      color: widget.palette.mutedText,
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildWideParallel(BuildContext context, double horizontalPad) {
    final primary = widget.chapter;
    final secondary = widget.parallelChapter!;
    final verseNums = primary.verses.keys.toList()..sort();
    final abbr = widget.parallelAbbreviation ?? secondary.version;
    return ListView.builder(
      controller: _scroll,
      padding: EdgeInsets.fromLTRB(horizontalPad, 14, horizontalPad, 96),
      itemCount: verseNums.length + 3,
      itemBuilder: (context, index) {
        if (index == 0) return _buildTopNotices(context);
        if (index == 1) return _buildChapterDropHeader(context);
        if (index == verseNums.length + 2) return _buildAttribution(context);
        final v = verseNums[index - 2];
        final pText = primary.verses[v] ?? '';
        final sText = secondary.verses[v] ?? '';
        final isSelected = widget.selectedVerses.contains(v);
        return InkWell(
          onTap: () => widget.onToggleVerse(v),
          child: Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            decoration: BoxDecoration(
              color: isSelected ? widget.palette.selectionBackground : null,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    widget.settings.showVerseNumbers ? '$v  $pText' : pText,
                    style: TextStyle(
                      fontFamily: widget.settings.serif
                          ? CompanionTheme.serifFamily
                          : null,
                      fontSize: widget.settings.fontSize,
                      height: widget.settings.lineHeight,
                      color: widget.palette.text,
                    ),
                  ),
                ),
                const SizedBox(width: 24),
                Expanded(
                  child: Text(
                    index == 2 ? '$abbr · $v  $sText' : '$v  $sText',
                    style: TextStyle(
                      fontFamily: widget.settings.serif
                          ? CompanionTheme.serifFamily
                          : null,
                      fontSize: widget.settings.fontSize,
                      height: widget.settings.lineHeight,
                      color: widget.palette.mutedText,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _NoticeBanner extends StatelessWidget {
  const _NoticeBanner({
    required this.palette,
    required this.icon,
    required this.text,
  });

  final BibleReadingPalette palette;
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: palette.selectionBackground,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(icon, size: 15, color: palette.mutedText),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: palette.mutedText,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
