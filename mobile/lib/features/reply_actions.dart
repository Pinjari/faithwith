import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/motion.dart';
import '../core/read_aloud.dart';
import '../core/reply_feedback.dart';
import '../core/reply_language.dart';
import '../core/worker_api.dart';

/// Native share sheet for plain text (Android `ACTION_SEND` chooser).
const _shareChannel = MethodChannel('christian_companion/share');

/// Sends a report and returns the service's report id. Overridable in tests.
final replyReportSenderProvider =
    Provider<Future<String> Function(ReplyReport report)?>((ref) {
      final api = ref.watch(workerApiProvider);
      return api?.reportReply;
    }, dependencies: [workerApiProvider]);

/// Like, Dislike, Copy, Share and Report for one completed AI reply.
///
/// Shared by Chat and Live Call so both behave the same. Copy and Share hand
/// over only this reply and its verified citations; Report shows exactly what
/// will be sent before anything leaves the phone.
class ReplyActions extends ConsumerWidget {
  const ReplyActions({
    required this.replyId,
    required this.text,
    required this.source,
    this.citations = const [],
    this.conversationId,
    this.compact = false,
    this.hostContext,
    this.includeReadAloud = false,
    super.key,
  });

  /// When set, the actions are laid out as a labelled menu inside a sheet
  /// opened from [hostContext]; Copy, Share and Report close the sheet and
  /// act (and show their messages) on the page behind it.
  final BuildContext? hostContext;

  final String replyId;
  final String text;
  final ReplySource source;
  final List<ReplyCitation> citations;
  final String? conversationId;
  final bool compact;

  /// When true in the sheet menu, includes Read aloud / Stop using [readAloudProvider].
  final bool includeReadAloud;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = Theme.of(context).colorScheme;
    final rating =
        ref.watch(replyRatingsProvider.select((m) => m[replyId])) ??
        ReplyRating.none;
    final size = compact ? 18.0 : 20.0;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    Widget button({
      required String key,
      required IconData icon,
      required String tooltip,
      required VoidCallback onPressed,
      bool? selected,
    }) {
      final active = selected ?? false;
      final child = PressScale(
        child: IconButton(
          key: Key('reply-$key-$replyId'),
          tooltip: tooltip,
          onPressed: onPressed,
          isSelected: selected,
          iconSize: size,
          visualDensity: VisualDensity.compact,
          // 48 dp targets; a light green wash marks pressed and selected.
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          color: active ? colors.primary : colors.onSurfaceVariant,
          style: IconButton.styleFrom(
            backgroundColor: active ? _actionGreen(colors) : null,
            highlightColor: _actionGreen(colors),
          ),
          icon: AnimatedSwitcher(
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 160),
            transitionBuilder: (node, anim) =>
                ScaleTransition(scale: anim, child: node),
            child: Icon(icon, key: ValueKey(icon)),
          ),
        ),
      );
      if (selected == null) return child;
      return Semantics(toggled: active, child: child);
    }

    void rate(ReplyRating tapped) {
      final notifier = ref.read(replyRatingsProvider.notifier);
      notifier.state = toggleReplyRating(notifier.state, replyId, tapped);
    }

    final host = hostContext;
    if (host != null) {
      // Menu layout: same actions, with labels, for long press.
      void thenOnPage(Future<void> Function(BuildContext page) action) {
        Navigator.of(context).pop();
        if (host.mounted) unawaited(action(host));
      }

      Widget tile(
        String key,
        IconData icon,
        String label,
        VoidCallback onTap, {
        bool? selected,
      }) => ListTile(
        key: Key('reply-menu-$key-$replyId'),
        leading: Icon(
          icon,
          color: selected == true ? colors.primary : colors.onSurfaceVariant,
        ),
        title: Text(label),
        selected: selected ?? false,
        selectedTileColor: _actionGreen(colors),
        selectedColor: colors.primary,
        minTileHeight: 52,
        onTap: onTap,
      );
      final reader = includeReadAloud ? ref.watch(readAloudProvider) : null;
      final playing = reader?.isPlaying(replyId) ?? false;
      final unavailable = reader != null && reader.unavailable && !playing;
      return SafeArea(
        child: Column(
          key: Key('reply-menu-$replyId'),
          mainAxisSize: MainAxisSize.min,
          children: [
            tile('copy', Icons.copy_outlined, 'Copy', () => thenOnPage(_copy)),
            if (reader != null)
              tile(
                'speak',
                unavailable
                    ? Icons.volume_off_outlined
                    : playing
                    ? Icons.stop_rounded
                    : Icons.volume_up_outlined,
                unavailable
                    ? 'Read aloud unavailable'
                    : playing
                    ? 'Stop reading aloud'
                    : 'Read aloud',
                () {
                  Navigator.of(context).pop();
                  unawaited(
                    reader.toggle(
                      replyId,
                      text,
                      language: ref.read(replyLanguageProvider),
                    ),
                  );
                },
                selected: playing,
              ),
            tile(
              'like',
              rating == ReplyRating.like
                  ? Icons.thumb_up
                  : Icons.thumb_up_outlined,
              rating == ReplyRating.like ? 'Remove like' : 'Like',
              () => rate(ReplyRating.like),
              selected: rating == ReplyRating.like,
            ),
            tile(
              'dislike',
              rating == ReplyRating.dislike
                  ? Icons.thumb_down
                  : Icons.thumb_down_outlined,
              rating == ReplyRating.dislike ? 'Remove dislike' : 'Dislike',
              () => rate(ReplyRating.dislike),
              selected: rating == ReplyRating.dislike,
            ),
            if (!includeReadAloud)
              tile(
                'share',
                Icons.share_outlined,
                'Share',
                () => thenOnPage(_share),
              ),
            tile(
              'report',
              Icons.flag_outlined,
              'Report',
              () => thenOnPage((page) => _report(page, ref)),
            ),
          ],
        ),
      );
    }

    return Row(
      key: Key('reply-actions-$replyId'),
      mainAxisSize: MainAxisSize.min,
      children: [
        button(
          key: 'like',
          icon: rating == ReplyRating.like
              ? Icons.thumb_up
              : Icons.thumb_up_outlined,
          tooltip: rating == ReplyRating.like ? 'Remove like' : 'Like',
          selected: rating == ReplyRating.like,
          onPressed: () => rate(ReplyRating.like),
        ),
        button(
          key: 'dislike',
          icon: rating == ReplyRating.dislike
              ? Icons.thumb_down
              : Icons.thumb_down_outlined,
          tooltip: rating == ReplyRating.dislike ? 'Remove dislike' : 'Dislike',
          selected: rating == ReplyRating.dislike,
          onPressed: () => rate(ReplyRating.dislike),
        ),
        button(
          key: 'copy',
          icon: Icons.copy_outlined,
          tooltip: 'Copy',
          onPressed: () => _copy(context),
        ),
        button(
          key: 'share',
          icon: Icons.share_outlined,
          tooltip: 'Share',
          onPressed: () => _share(context),
        ),
        button(
          key: 'report',
          icon: Icons.flag_outlined,
          tooltip: 'Report',
          onPressed: () => _report(context, ref),
        ),
      ],
    );
  }

  String get _shareText => replyShareText(text, citations);

  /// Opens the reply's actions as a menu (long press, or the accessible
  /// three-dot overflow button).
  static Future<void> showMenu(
    BuildContext context, {
    required String replyId,
    required String text,
    required ReplySource source,
    List<ReplyCitation> citations = const [],
    String? conversationId,
    bool includeReadAloud = false,
  }) {
    HapticFeedback.selectionClick();
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => ReplyActions(
        replyId: replyId,
        text: text,
        source: source,
        citations: citations,
        conversationId: conversationId,
        hostContext: context,
        includeReadAloud: includeReadAloud,
      ),
    );
  }

  /// Shares only [text] and its verified [citations] via the native share
  /// sheet, falling back to clipboard copy if unavailable.
  static Future<void> shareReply(
    BuildContext context, {
    required String text,
    List<ReplyCitation> citations = const [],
  }) => _shareContent(context, replyShareText(text, citations));

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: _shareText));
    if (!context.mounted) return;
    _toast(context, 'Reply copied');
  }

  Future<void> _share(BuildContext context) =>
      _shareContent(context, _shareText);

  static Future<void> _shareContent(BuildContext context, String body) async {
    var shared = false;
    try {
      shared =
          await _shareChannel.invokeMethod<bool>('shareText', {
            'text': body,
            'subject': 'From Companion',
          }) ??
          false;
    } on MissingPluginException {
      shared = false;
    } on PlatformException {
      shared = false;
    }
    if (shared || !context.mounted) return;
    // No share sheet here (tests, unsupported platform): never lose the reply.
    await Clipboard.setData(ClipboardData(text: body));
    if (!context.mounted) return;
    _toast(context, 'Sharing isn’t available here. Reply copied instead.');
  }

  Future<void> _report(BuildContext context, WidgetRef ref) async {
    final send = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(replyReportSenderProvider);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) => ReportReplySheet(
        text: text,
        source: source,
        citations: citations,
        conversationId: conversationId,
        send: send,
      ),
    );
  }

  static void _toast(BuildContext context, String message) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}

/// Choose a reason → review exactly what is sent → confirm. Success is shown
/// only after the service returns a report id.
class ReportReplySheet extends StatefulWidget {
  const ReportReplySheet({
    required this.text,
    required this.source,
    required this.send,
    this.citations = const [],
    this.conversationId,
    super.key,
  });

  final String text;
  final ReplySource source;
  final List<ReplyCitation> citations;
  final String? conversationId;
  final Future<String> Function(ReplyReport report)? send;

  @override
  State<ReportReplySheet> createState() => _ReportReplySheetState();
}

enum _ReportStep { reason, review, sending, sent }

class _ReportReplySheetState extends State<ReportReplySheet> {
  ReplyReportReason? _reason;
  final TextEditingController _note = TextEditingController();
  _ReportStep _step = _ReportStep.reason;
  String? _error;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  ReplyReport get _report => ReplyReport(
    source: widget.source,
    reason: _reason!,
    replyText: widget.text,
    citations: widget.citations,
    note: _note.text,
    conversationId: widget.conversationId,
  );

  Future<void> _submit() async {
    final send = widget.send;
    if (send == null) {
      setState(
        () => _error =
            'Reporting needs a signed-in connection. Nothing was sent.',
      );
      return;
    }
    setState(() {
      _step = _ReportStep.sending;
      _error = null;
    });
    try {
      await send(_report);
      if (!mounted) return;
      setState(() => _step = _ReportStep.sent);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _step = _ReportStep.review;
        _error =
            'The report could not be sent. Nothing was submitted. '
            'Try again later.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    Widget body;
    switch (_step) {
      case _ReportStep.reason:
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Report this reply', style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              'Why are you reporting it?',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            RadioGroup<ReplyReportReason>(
              groupValue: _reason,
              onChanged: (value) => setState(() => _reason = value),
              child: Column(
                children: [
                  for (final reason in ReplyReportReason.values)
                    RadioListTile<ReplyReportReason>(
                      key: Key('report-reason-${reason.code}'),
                      value: reason,
                      title: Text(reason.label),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                    ),
                ],
              ),
            ),
            TextField(
              key: const Key('report-note'),
              controller: _note,
              maxLength: ReplyReport.maxNoteLength,
              minLines: 1,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Add a note (optional)',
                helperText: 'Don’t include names or private details.',
              ),
            ),
            const SizedBox(height: 8),
            FilledButton(
              key: const Key('report-review'),
              onPressed: _reason == null
                  ? null
                  : () => setState(() => _step = _ReportStep.review),
              child: const Text('Review report'),
            ),
          ],
        );
      case _ReportStep.review:
      case _ReportStep.sending:
        final report = _report;
        final sending = _step == _ReportStep.sending;
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Review what will be sent', style: theme.textTheme.titleLarge),
            const SizedBox(height: 12),
            _ReviewRow(label: 'Reason', value: report.reason.label),
            if (report.note case final note? when note.trim().isNotEmpty)
              _ReviewRow(label: 'Your note', value: note.trim()),
            _ReviewRow(label: 'From', value: report.source.label),
            _ReviewRow(
              key: const Key('report-review-reply'),
              label: 'The reply',
              value: report.replyText,
            ),
            if (report.citations.isNotEmpty)
              _ReviewRow(
                label: 'Scripture shown',
                value: report.citations
                    .map((c) => '${c.reference} (${c.translation})')
                    .join(', '),
              ),
            const SizedBox(height: 4),
            Text(
              'Nothing else from this conversation is included, and no audio.',
              key: const Key('report-scope'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            if (_error case final error?) ...[
              const SizedBox(height: 10),
              Text(
                error,
                key: const Key('report-error'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.error,
                ),
              ),
            ],
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: sending
                        ? null
                        : () => setState(() => _step = _ReportStep.reason),
                    child: const Text('Back'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    key: const Key('report-send'),
                    onPressed: sending ? null : _submit,
                    child: sending
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Send report'),
                  ),
                ),
              ],
            ),
          ],
        );
      case _ReportStep.sent:
        body = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check_circle_outline, color: colors.primary, size: 40),
            const SizedBox(height: 10),
            Text(
              'Report sent. Thank you.',
              key: const Key('report-sent'),
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 14),
            FilledButton(
              onPressed: () => Navigator.of(context).maybePop(),
              child: const Text('Done'),
            ),
          ],
        );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + bottom),
      child: SingleChildScrollView(child: body),
    );
  }
}

class _ReviewRow extends StatelessWidget {
  const _ReviewRow({required this.label, required this.value, super.key});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 2),
          Text(value, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }
}

/// Light green wash for pressed and selected reply actions.
Color _actionGreen(ColorScheme colors) =>
    (colors.brightness == Brightness.dark
            ? const Color(0xFF7FC8A0)
            : const Color(0xFF8FD3AE))
        .withValues(alpha: 0.3);
