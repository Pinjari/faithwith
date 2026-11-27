import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/motion.dart';
import '../core/subscription.dart';
import '../core/theme.dart';
import '../core/worker_api.dart';
import 'paywall_sheet.dart';

class _Prayer {
  const _Prayer(this.title, this.note, {this.answered = false, this.id});

  final String title;
  final String note;
  final bool answered;
  final String? id;
}

final _prayers = StateProvider<List<_Prayer>>((ref) => const []);

class PrayerJournalScreen extends ConsumerStatefulWidget {
  const PrayerJournalScreen({super.key});

  @override
  ConsumerState<PrayerJournalScreen> createState() =>
      _PrayerJournalScreenState();
}

class _PrayerJournalScreenState extends ConsumerState<PrayerJournalScreen> {
  bool _answered = false;
  bool _busy = false;
  final _remote = FutureProvider.family<List<_Prayer>, bool>((
    ref,
    answered,
  ) async {
    final api = ref.watch(workerApiProvider)!;
    final results = <_Prayer>[];
    for (var offset = 0; ; offset += 50) {
      final page = await api.prayers(answered, offset: offset);
      results.addAll(
        page.map(
          (row) => _Prayer(
            row['title'] as String,
            row['body'] as String,
            answered: answered,
            id: row['id'] as String,
          ),
        ),
      );
      if (page.length < 50) return results;
    }
  }, dependencies: [workerApiProvider]);

  Future<void> _saveRemote(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (!mounted) return;
      ref.invalidate(_remote);
      unawaited(ref.read(subscriptionControllerProvider).refreshStatus());
    } catch (error) {
      if (!mounted) return;
      if (error is PrayerLimitException) {
        _showPrayerLimitSnackBar(error);
      } else {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(prayerSaveError(error))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showPrayerLimitSnackBar(PrayerLimitException error) {
    final offer = error.plan == 'free' && error.offerEligible;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(prayerLimitMessage(error)),
        action: offer
            ? SnackBarAction(
                label: 'Upgrade',
                onPressed: () => unawaited(
                  showCompanionPlusPaywall(context, source: 'limit'),
                ),
              )
            : null,
      ),
    );
  }

  Future<void> _add() async {
    final api = ref.read(workerApiProvider);
    // One key per save attempt. Retrying inside the dialog reuses it, so a save
    // whose response was lost resolves to the existing entry instead of a copy.
    final saveKey = api == null ? null : _newSaveKey();
    PrayerLimitException? upgradeableError;
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => _PrayerDialog(
        requireBody: api != null,
        onSave: (title, body) async {
          if (api == null) {
            final journal = ref.read(_prayers.notifier);
            journal.state = [_Prayer(title, body), ...journal.state];
            return;
          }
          try {
            await api.addPrayer(title, body, saveKey: saveKey);
          } on PrayerLimitException catch (err) {
            if (err.plan == 'free' && err.offerEligible) {
              upgradeableError = err;
            }
            rethrow;
          }
        },
        onUpgradeRequested: () {
          Navigator.of(context).pop(false);
          unawaited(showCompanionPlusPaywall(this.context, source: 'limit'));
        },
        canUpgrade: () => upgradeableError != null,
      ),
    );
    if (!mounted || saved != true) return;
    if (api != null) {
      ref.invalidate(_remote);
      unawaited(ref.read(subscriptionControllerProvider).refreshStatus());
    }
    setState(() => _answered = false);
  }

  Future<void> _update(_Prayer prayer, {_Prayer? replacement}) async {
    final api = ref.read(workerApiProvider);
    final id = prayer.id;
    if (api != null && id != null) {
      if (replacement == null) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Remove this prayer?'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Remove'),
              ),
            ],
          ),
        );
        if (confirmed != true || !mounted) return;
      }
      await _saveRemote(
        () => replacement == null
            ? api.deletePrayer(id)
            : api.updatePrayer(id, replacement.answered),
      );
      return;
    }
    final journal = ref.read(_prayers.notifier);
    journal.state = [
      for (final item in journal.state)
        if (identical(item, prayer)) ...[
          if (replacement != null) replacement,
        ] else
          item,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(workerApiProvider);
    final page = api == null ? null : ref.watch(_remote(_answered));
    final prayers = api == null
        ? ref.watch(_prayers).where((prayer) => prayer.answered == _answered)
        : page?.valueOrNull ?? const <_Prayer>[];
    return ListView(
      padding: const EdgeInsets.all(CompanionTheme.space4),
      children: [
        Wrap(
          spacing: CompanionTheme.space3,
          runSpacing: CompanionTheme.space3,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('Active')),
                ButtonSegment(value: true, label: Text('Answered')),
              ],
              selected: {_answered},
              showSelectedIcon: false,
              onSelectionChanged: (values) =>
                  setState(() => _answered = values.single),
            ),
            PressScale(
              enabled: !_busy,
              child: FilledButton.icon(
                onPressed: _busy ? null : _add,
                icon: const Icon(Icons.add),
                label: const Text('Add prayer'),
              ),
            ),
          ],
        ),
        const SizedBox(height: CompanionTheme.space5),
        if (page?.isLoading == true || _busy) const LinearProgressIndicator(),
        if (page?.hasError == true)
          TextButton(
            onPressed: () => ref.invalidate(_remote(_answered)),
            child: const Text('Could not load prayers · Retry'),
          ),
        AnimatedSwitcher(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 220),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, anim) =>
              softSwitcherTransition(child, anim, beginOffset: const Offset(0, 0.04)),
          child: Column(
            key: ValueKey(_answered),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (prayers.isEmpty &&
                  page?.isLoading != true &&
                  page?.hasError != true)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: CompanionTheme.space4,
                    vertical: 48,
                  ),
                  child: Column(
                    children: [
                      Icon(
                        _answered
                            ? Icons.emoji_objects_outlined
                            : Icons.nightlight_round,
                        size: 32,
                        color: Theme.of(context).colorScheme.outline,
                      ),
                      const SizedBox(height: CompanionTheme.space3),
                      Text(
                        _answered
                            ? 'No answered prayers yet.'
                            : 'Add a prayer you want to remember.',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              for (final prayer in prayers)
                Padding(
                  padding: const EdgeInsets.only(bottom: CompanionTheme.space2),
                  child: Card(
                    child: ListTile(
                      title: Text(prayer.title),
                      subtitle: prayer.note.isEmpty ? null : Text(prayer.note),
                      leading: Icon(
                        prayer.answered
                            ? Icons.check_circle_outline
                            : Icons.nightlight_round,
                        color: prayer.answered
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.outline,
                      ),
                      trailing: PopupMenuButton<String>(
                        tooltip: 'Prayer actions',
                        enabled: !_busy,
                        onSelected: (action) {
                          if (action == 'remove') {
                            _update(prayer);
                          } else {
                            _update(
                              prayer,
                              replacement: _Prayer(
                                prayer.title,
                                prayer.note,
                                answered: !prayer.answered,
                              ),
                            );
                          }
                        },
                        itemBuilder: (context) => [
                          PopupMenuItem(
                            value: 'toggle',
                            child: Text(
                              prayer.answered
                                  ? 'Move to active'
                                  : 'Mark as answered',
                            ),
                          ),
                          const PopupMenuItem(
                            value: 'remove',
                            child: Text('Remove prayer'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PrayerDialog extends StatefulWidget {
  const _PrayerDialog({
    required this.requireBody,
    required this.onSave,
    this.onUpgradeRequested,
    this.canUpgrade,
  });

  final bool requireBody;
  final Future<void> Function(String title, String body) onSave;
  final VoidCallback? onUpgradeRequested;
  final bool Function()? canUpgrade;

  @override
  State<_PrayerDialog> createState() => _PrayerDialogState();
}

class _PrayerDialogState extends State<_PrayerDialog> {
  final _form = GlobalKey<FormState>();
  final _title = TextEditingController();
  final _note = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final form = _form.currentState!;
    if (!form.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      // The dialog stays open (with both fields) until the Worker confirms.
      await widget.onSave(_title.text.trim(), _note.text.trim());
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = prayerSaveError(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: const Text('New prayer'),
        content: Form(
          key: _form,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: _title,
                  autofocus: true,
                  maxLength: 160,
                  enabled: !_saving,
                  decoration: const InputDecoration(labelText: 'Title'),
                  validator: (value) =>
                      (value ?? '').trim().isEmpty ? 'Enter a title.' : null,
                ),
                TextFormField(
                  controller: _note,
                  maxLength: 4000,
                  maxLines: 3,
                  enabled: !_saving,
                  decoration: InputDecoration(
                    labelText: widget.requireBody
                        ? 'Prayer'
                        : 'Note (optional)',
                  ),
                  validator: (value) =>
                      widget.requireBody && (value ?? '').trim().isEmpty
                      ? 'Enter a prayer.'
                      : null,
                ),
                if (_error case final error?)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      error,
                      key: const Key('prayer-save-error'),
                      style: TextStyle(color: colors.error),
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          if (widget.canUpgrade?.call() == true &&
              widget.onUpgradeRequested != null)
            TextButton(
              key: const Key('prayer-limit-upgrade'),
              onPressed: _saving ? null : widget.onUpgradeRequested,
              child: const Text('Upgrade'),
            ),
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('prayer-save-button'),
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Save prayer'),
          ),
        ],
      ),
    );
  }
}

/// 128-bit hex key, also valid for the Worker's `^[\w-]{8,100}$` save-key rule.
String _newSaveKey() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}
