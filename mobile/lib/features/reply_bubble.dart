import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/theme.dart';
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

  /// Corner radius of user message containers.
  static const double radius = 20;
  static const double tail = 6;

  @override
  State<ReplyBubble> createState() => _ReplyBubbleState();
}

class _ReplyBubbleState extends State<ReplyBubble> {
  bool _showTimestamp = false;
  Timer? _hideTimer;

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
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final visibleTimestamp = _showTimestamp ? widget.timestampLabel : null;
    final onTap = widget.timestampLabel == null ? null : _revealTimestamp;
    return widget.fromUser
        ? _UserBubble(
            text: widget.text,
            visibleTimestamp: visibleTimestamp,
            onTap: onTap,
            maxWidth: (screenWidth * 0.78).clamp(220.0, 520.0),
          )
        : _CompanionMessage(
            text: widget.text,
            details: widget.details,
            actions: widget.actions,
            onLongPress: widget.onLongPress,
            visibleTimestamp: visibleTimestamp,
            onTap: onTap,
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
                if (prayer is String && prayer.trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: _PrayerCallout(prayer: prayer),
                  ),
                for (final citation in citations)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: CitationCard(
                      reference: '${citation['reference']}',
                      translation: '${citation['translation'] ?? 'BSB'}',
                      excerpt: '${citation['excerpt']}',
                    ),
                  ),
                if (actions != null)
                  Padding(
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
}
