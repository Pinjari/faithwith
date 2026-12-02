import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/bible/bible_models.dart';
import '../core/bible/bible_reference_parser.dart';
import '../core/bible/bible_repository.dart';
import '../core/bible/bible_sync.dart';
import '../core/motion.dart';
import '../core/navigation.dart';
import '../core/theme.dart';
import '../core/typing_reveal.dart';
import '../core/worker_api.dart';
import 'translation_badge.dart';

/// Normal (non-crisis) chat message, including an optional suggested prayer
/// and verified Scripture citations. Each citation carries a visible BSB badge.
///
/// User messages sit on the right with a subtle container background and high
/// text contrast; assistant replies render directly on the page with clean
/// typography, no bubble background, and no avatar.
///
/// Per-message clock timestamps stay hidden until the message is tapped, then
/// reveal for [timestampRevealDuration] (2 seconds by default).
class ReplyBubble extends StatefulWidget {
  const ReplyBubble({
    required this.text,
    this.details,
    this.fromUser = false,
    this.actions,
    this.onLongPress,
    this.timestampLabel,
    this.timestampRevealDuration = const Duration(seconds: 2),
    this.animateTyping = false,
    this.onTypingProgress,
    this.onTypingComplete,
    super.key,
  });

  final String text;
  final Json? details;
  final bool fromUser;

  /// Action bar rendered under a completed assistant reply (Share, overflow,
  /// and active reaction indicator).
  final Widget? actions;

  /// Long press on a completed reply opens its actions menu.
  final VoidCallback? onLongPress;

  /// Formatted local time-of-day label revealed on tap when present.
  final String? timestampLabel;

  /// How long a tapped timestamp remains visible before hiding automatically.
  final Duration timestampRevealDuration;

  /// When true on a newly arrived assistant reply, reveals words progressively
  /// like typed output instead of appearing all at once.
  final bool animateTyping;

  /// Called when another word becomes visible during typing so the feed can
  /// keep the newest lines in view.
  final VoidCallback? onTypingProgress;

  /// Called once when the typing animation completes (or skips under reduced
  /// motion).
  final VoidCallback? onTypingComplete;

  /// Corner radius of user message containers.
  static const double radius = 20;
  static const double tail = 6;

  @override
  State<ReplyBubble> createState() => _ReplyBubbleState();
}

class _ReplyBubbleState extends State<ReplyBubble>
    with SingleTickerProviderStateMixin {
  bool _showTimestamp = false;
  Timer? _hideTimer;
  AnimationController? _typeController;
  bool _typingDone = true;
  bool _typingStarted = false;
  bool _notifiedComplete = false;
  String _visibleText = '';

  @override
  void initState() {
    super.initState();
    _initTyping();
  }

  void _initTyping() {
    if (widget.animateTyping && !widget.fromUser && widget.text.isNotEmpty) {
      _typingDone = false;
      _typingStarted = false;
      _notifiedComplete = false;
      _visibleText = '';
      final ms = (widget.text.length * 16).clamp(320, 2800);
      _typeController ??= AnimationController(
        vsync: this,
        duration: Duration(milliseconds: ms),
      )
        ..addListener(_onTypeTick)
        ..addStatusListener(_onTypeStatus);
      _typeController!.duration = Duration(milliseconds: ms);
    } else {
      _typingDone = true;
      _visibleText = widget.text;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_typingDone || _typeController == null) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _completeTypingImmediately(notifyPostFrame: true);
      return;
    }
    if (!_typingStarted) {
      _typingStarted = true;
      _typeController!.forward(from: 0);
    }
  }

  void _completeTypingImmediately({required bool notifyPostFrame}) {
    _typeController?.stop();
    _typingDone = true;
    _visibleText = widget.text;
    if (!_notifiedComplete) {
      _notifiedComplete = true;
      if (notifyPostFrame) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.onTypingComplete?.call();
        });
      } else {
        widget.onTypingComplete?.call();
      }
    }
  }

  void _onTypeTick() {
    if (!mounted || _typingDone || _typeController == null) return;
    final next = revealTextAtFraction(widget.text, _typeController!.value);
    if (next.length != _visibleText.length) {
      setState(() => _visibleText = next);
      widget.onTypingProgress?.call();
    }
  }

  void _onTypeStatus(AnimationStatus status) {
    if (!mounted || status != AnimationStatus.completed || _typingDone) return;
    setState(() {
      _typingDone = true;
      _visibleText = widget.text;
    });
    if (!_notifiedComplete) {
      _notifiedComplete = true;
      widget.onTypingComplete?.call();
    }
  }

  void _revealTimestamp() {
    if (widget.timestampLabel == null) return;
    _hideTimer?.cancel();
    if (!_showTimestamp) {
      setState(() => _showTimestamp = true);
    }
    _hideTimer = Timer(widget.timestampRevealDuration, () {
      if (mounted) {
        setState(() => _showTimestamp = false);
      }
    });
  }

  @override
  void didUpdateWidget(covariant ReplyBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.timestampLabel == null && _showTimestamp) {
      _hideTimer?.cancel();
      _showTimestamp = false;
    }
    if (!widget.animateTyping && !_typingDone) {
      _typeController?.stop();
      _typingDone = true;
      _visibleText = widget.text;
    } else if (widget.text != oldWidget.text) {
      _typeController?.stop();
      _typingDone = true;
      _visibleText = widget.text;
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _typeController?.removeListener(_onTypeTick);
    _typeController?.removeStatusListener(_onTypeStatus);
    _typeController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final visibleTimestamp = _showTimestamp ? widget.timestampLabel : null;
    final onTap = widget.timestampLabel == null ? null : _revealTimestamp;
    final shownText = _typingDone ? widget.text : _visibleText;
    return widget.fromUser
        ? _UserBubble(
            text: widget.text,
            visibleTimestamp: visibleTimestamp,
            onTap: onTap,
            maxWidth: (screenWidth * 0.78).clamp(220.0, 520.0),
          )
        : _CompanionMessage(
            text: shownText,
            details: _typingDone ? widget.details : null,
            actions: _typingDone ? widget.actions : null,
            onLongPress: _typingDone ? widget.onLongPress : null,
            visibleTimestamp: visibleTimestamp,
            onTap: _typingDone ? onTap : null,
            maxWidth: (screenWidth - 32).clamp(260.0, 680.0),
          );
  }
}

class _UserBubble extends StatelessWidget {
  const _UserBubble({
    required this.text,
    required this.maxWidth,
    this.visibleTimestamp,
    this.onTap,
  });

  final String text;
  final double maxWidth;
  final String? visibleTimestamp;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final fill = isDark
        ? colors.surfaceContainerHigh
        : Color.alphaBlend(
            colors.primary.withValues(alpha: 0.08),
            colors.surfaceContainerHighest,
          );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        constraints: BoxConstraints(maxWidth: maxWidth),
        padding: const EdgeInsets.fromLTRB(16, 11, 16, 11),
        decoration: BoxDecoration(
          color: fill,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(ReplyBubble.radius),
            topRight: Radius.circular(ReplyBubble.radius),
            bottomLeft: Radius.circular(ReplyBubble.radius),
            bottomRight: Radius.circular(ReplyBubble.tail),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              text,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: colors.onSurface,
                height: 1.45,
              ),
            ),
            AnimatedSize(
              duration: reducedMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              alignment: AlignmentDirectional.centerEnd,
              child: visibleTimestamp == null
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        visibleTimestamp!,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colors.onSurfaceVariant.withValues(alpha: 0.8),
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CompanionMessage extends StatelessWidget {
  const _CompanionMessage({
    required this.text,
    required this.details,
    required this.maxWidth,
    this.actions,
    this.onLongPress,
    this.visibleTimestamp,
    this.onTap,
  });

  final String text;
  final Json? details;
  final double maxWidth;
  final Widget? actions;
  final VoidCallback? onLongPress;
  final String? visibleTimestamp;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final prayer = details?['suggestedPrayer'];
    final citations = details?['citations'] as List? ?? const [];

    Widget timestampText(String label) => Text(
      label,
      style: theme.textTheme.labelSmall?.copyWith(
        color: colors.onSurfaceVariant.withValues(alpha: 0.75),
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Semantics(
        container: true,
        label: 'Companion',
        onLongPressHint: onLongPress == null ? null : 'reply actions',
        onLongPress: onLongPress,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  text,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: colors.onSurface,
                    height: 1.55,
                  ),
                ),
                RevealTransition(
                  visible: prayer is String && prayer.trim().isNotEmpty,
                  alignment: AlignmentDirectional.centerStart,
                  beginOffset: const Offset(0, 0.05),
                  child: prayer is String && prayer.trim().isNotEmpty
                      ? Padding(
                          key: ValueKey('prayer-${prayer.hashCode}'),
                          padding: const EdgeInsets.only(top: 12),
                          child: _PrayerCallout(prayer: prayer),
                        )
                      : const SizedBox.shrink(),
                ),
                RevealTransition(
                  visible: citations.isNotEmpty,
                  alignment: AlignmentDirectional.centerStart,
                  beginOffset: const Offset(0, 0.05),
                  child: citations.isEmpty
                      ? const SizedBox.shrink()
                      : Column(
                          key: ValueKey('citations-${citations.length}'),
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final citation in citations)
                              Padding(
                                padding: const EdgeInsets.only(top: 10),
                                child: CitationCard(
                                  reference: '${citation['reference']}',
                                  translation:
                                      '${citation['translation'] ?? 'BSB'}',
                                  excerpt: '${citation['excerpt']}',
                                ),
                              ),
                          ],
                        ),
                ),
                if (actions != null)
                  RevealTransition(
                    visible: true,
                    alignment: AlignmentDirectional.centerStart,
                    beginOffset: const Offset(0, 0.06),
                    child: Padding(
                      key: const ValueKey('reply-actions-row'),
                      padding: const EdgeInsets.only(top: 6),
                      child: Row(
                        children: [
                          ?actions,
                          const Spacer(),
                          AnimatedOpacity(
                            duration: reducedMotion
                                ? Duration.zero
                                : const Duration(milliseconds: 150),
                            opacity: visibleTimestamp == null ? 0 : 1,
                            child: visibleTimestamp == null
                                ? const SizedBox.shrink()
                                : timestampText(visibleTimestamp!),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  AnimatedSize(
                    duration: reducedMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 160),
                    curve: Curves.easeOutCubic,
                    alignment: AlignmentDirectional.centerStart,
                    child: visibleTimestamp == null
                        ? const SizedBox.shrink()
                        : Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: timestampText(visibleTimestamp!),
                          ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PrayerCallout extends StatelessWidget {
  const _PrayerCallout({required this.prayer});

  final String prayer;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: colors.primaryContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(CompanionTheme.radiusSm + 4),
        border: Border.all(color: colors.primary.withValues(alpha: 0.16)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.favorite_outline, size: 14, color: colors.primary),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  'Suggested prayer',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.primary,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.3,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            prayer,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontFamily: CompanionTheme.serifFamily,
              fontStyle: FontStyle.italic,
              height: 1.5,
              color: colors.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

/// Distinctive, dignified card for one verified Scripture citation.
class CitationCard extends StatelessWidget {
  const CitationCard({
    required this.reference,
    required this.translation,
    required this.excerpt,
    super.key,
  });

  final String reference;
  final String translation;
  final String excerpt;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accent = CompanionTheme.scriptureAccent(context);
    const radius = CompanionTheme.radiusSm + 4;

    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.7)),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(width: 3, color: accent),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.menu_book_outlined,
                            size: 15,
                            color: accent,
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              reference,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: colors.onSurface,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          TranslationBadge(translation: translation),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        excerpt,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontFamily: CompanionTheme.serifFamily,
                          fontStyle: FontStyle.italic,
                          height: 1.5,
                          color: colors.onSurface,
                        ),
                      ),
                      if (_canOpenInContext(context)) ...[
                        const SizedBox(height: 6),
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: TextButton.icon(
                            key: const Key('citation-read-in-context'),
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              minimumSize: const Size(44, 36),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () => _openInContext(context),
                            icon: Icon(
                              Icons.open_in_new_rounded,
                              size: 14,
                              color: accent,
                            ),
                            label: Text(
                              'Read in context',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: accent,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  BibleRef? _parseCitation(BuildContext context) {
    List<BibleBook> books = defaultBibleCanonBooks;
    try {
      final container = ProviderScope.containerOf(context, listen: false);
      final repo = container.read(bibleRepositoryProvider);
      if (!repo.isFeatureVisible) return null;
      final bsb = repo.catalog?.versionById(
        translation.trim().isEmpty ? 'BSB' : translation.trim().toUpperCase(),
      );
      if (bsb != null && bsb.books.isNotEmpty) {
        books = bsb.books;
      }
    } catch (_) {
      // Standalone CitationCard widget tests without ProviderScope still parse
      // against the canonical book list.
    }
    final ver = translation.trim().isEmpty
        ? 'BSB'
        : translation.trim().toUpperCase();
    return parseBibleReference(reference, books, versionId: ver);
  }

  bool _canOpenInContext(BuildContext context) => _parseCitation(context) != null;

  void _openInContext(BuildContext context) {
    final parsed = _parseCitation(context);
    if (parsed == null) return;
    try {
      final container = ProviderScope.containerOf(context, listen: false);
      container.read(bibleTargetRefProvider.notifier).state = parsed;
      container.read(selectedTabProvider.notifier).state = AppTab.bible;
    } catch (_) {}
  }
}
