import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/bible/bible_models.dart';
import '../../core/bible/bible_repository.dart';
import '../../core/bible/bible_sync.dart';
import '../translation_badge.dart';
import 'bible_theme.dart';

Future<String?> showBibleVersionPicker(
  BuildContext context, {
  required BibleVersionsCatalog catalog,
  required String currentVersionId,
  required String replyLanguage,
}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => _VersionPickerSheet(
      catalog: catalog,
      currentVersionId: currentVersionId,
      replyLanguage: replyLanguage,
    ),
  );
}

class _VersionPickerSheet extends ConsumerWidget {
  const _VersionPickerSheet({
    required this.catalog,
    required this.currentVersionId,
    required this.replyLanguage,
  });

  final BibleVersionsCatalog catalog;
  final String currentVersionId;
  final String replyLanguage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(bibleRepositoryProvider);
    final grouped = <String, List<BibleVersion>>{};
    for (final v in catalog.versions) {
      grouped.putIfAbsent(v.language, () => []).add(v);
    }
    final languages = grouped.keys.toList()
      ..sort((a, b) {
        if (a == replyLanguage && b != replyLanguage) return -1;
        if (b == replyLanguage && a != replyLanguage) return 1;
        return a.compareTo(b);
      });

    final theme = Theme.of(context);
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 6),
            child: Row(
              children: [
                Text('Translations', style: theme.textTheme.titleLarge),
                const Spacer(),
                TextButton.icon(
                  key: const Key('version-picker-downloads'),
                  onPressed: () {
                    Navigator.of(context).pop();
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const BibleDownloadsScreen(),
                      ),
                    );
                  },
                  icon: const Icon(Icons.download_for_offline_outlined, size: 18),
                  label: const Text('Downloads'),
                ),
              ],
            ),
          ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
              children: [
                for (final lang in languages) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                    child: Text(
                      lang.toUpperCase(),
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  for (final v in grouped[lang]!)
                    _VersionRow(
                      version: v,
                      selected: v.id == currentVersionId,
                      installed: repo.isInstalled(v.id),
                      onTap: () => Navigator.of(context).pop(v.id),
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _VersionRow extends StatelessWidget {
  const _VersionRow({
    required this.version,
    required this.selected,
    required this.installed,
    required this.onTap,
  });

  final BibleVersion version;
  final bool selected;
  final bool installed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final sizeText = version.offline.bytes != null
        ? formatStorageMb(version.offline.bytes!)
        : null;
    return ListTile(
      key: Key('version-row-${version.id}'),
      selected: selected,
      leading: TranslationBadge(translation: version.abbreviation),
      title: Text(version.name),
      subtitle: Text(
        '${version.language.toUpperCase()} · ${version.license.displayLabel}',
      ),
      trailing: installed
          ? Icon(Icons.check_circle_outline, color: colors.primary)
          : version.offline.allowed && sizeText != null
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.download_outlined, size: 18),
                const SizedBox(width: 4),
                Text(sizeText, style: Theme.of(context).textTheme.bodySmall),
              ],
            )
          : null,
      onTap: onTap,
    );
  }
}

class BibleDownloadsScreen extends ConsumerWidget {
  const BibleDownloadsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(bibleRepositoryProvider);
    final versions = repo.catalog?.versions ?? const <BibleVersion>[];
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Bible downloads')),
      body: FutureBuilder<int>(
        future: repo.totalOfflineBytes(),
        builder: (context, snap) {
          final totalBytes = snap.data ?? 0;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    children: [
                      const Icon(Icons.storage_outlined),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Downloaded Bibles stay on your device until you remove them.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        formatStorageMb(totalBytes),
                        key: const Key('downloads-total-storage'),
                        style: theme.textTheme.titleSmall,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              if (versions.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(
                    child: Text('No translations available yet.'),
                  ),
                )
              else
                for (final v in versions) ...[
                  _DownloadVersionTile(version: v),
                  const SizedBox(height: 8),
                ],
            ],
          );
        },
      ),
    );
  }
}

class _DownloadVersionTile extends ConsumerWidget {
  const _DownloadVersionTile({required this.version});
  final BibleVersion version;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(bibleRepositoryProvider);
    final installed = repo.isInstalled(version.id);
    final hasUpdate = repo.hasUpdate(version);
    final dl = repo.downloadState(version.id);
    final sizeLabel = formatStorageMb(version.offline.bytes ?? 0);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Card(
      key: Key('download-card-${version.id}'),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                TranslationBadge(translation: version.abbreviation),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(version.name, style: theme.textTheme.titleSmall),
                      Text(
                        '${version.license.displayLabel} · $sizeLabel',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!version.offline.allowed)
                  Tooltip(
                    message:
                        'Offline download is not permitted for this licensed translation.',
                    child: Text(
                      'Online only',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  )
                else if (dl.active)
                  TextButton(
                    key: Key('download-cancel-${version.id}'),
                    onPressed: () => repo.cancelDownload(version.id),
                    child: const Text('Cancel'),
                  )
                else if (installed && hasUpdate)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FilledButton.tonal(
                        key: Key('download-update-${version.id}'),
                        onPressed: () => _confirmAndDownload(context, repo),
                        child: Text('Update ($sizeLabel)'),
                      ),
                      IconButton(
                        key: Key('download-remove-${version.id}'),
                        tooltip: 'Remove download',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => _confirmAndRemove(context, repo),
                      ),
                    ],
                  )
                else if (installed)
                  TextButton(
                    key: Key('download-remove-${version.id}'),
                    onPressed: () => _confirmAndRemove(context, repo),
                    child: const Text('Remove'),
                  )
                else if (dl.canResume)
                  FilledButton.tonal(
                    key: Key('download-resume-${version.id}'),
                    onPressed: () => unawaited(repo.downloadVersion(version)),
                    child: const Text('Resume'),
                  )
                else
                  FilledButton.tonal(
                    key: Key('download-start-${version.id}'),
                    onPressed: () => _confirmAndDownload(context, repo),
                    child: const Text('Download'),
                  ),
              ],
            ),
            if (dl.active) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(value: dl.progress),
              const SizedBox(height: 4),
              Text(
                dl.verifying
                    ? 'Verifying and installing…'
                    : '${formatStorageMb(dl.receivedBytes)} / $sizeLabel',
                style: theme.textTheme.bodySmall,
              ),
            ] else if (dl.error != null) ...[
              const SizedBox(height: 8),
              Text(
                dl.error!,
                style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
              ),
            ] else if (hasUpdate) ...[
              const SizedBox(height: 6),
              Text(
                'Update available ($sizeLabel). Your current copy remains readable until updated.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.primary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _confirmAndDownload(
    BuildContext context,
    BibleRepository repo,
  ) async {
    final sizeLabel = formatStorageMb(version.offline.bytes ?? 0);
    final ok = await showModalBottomSheet<bool>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Download ${version.name}?',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(
                'This will download $sizeLabel so you can read and search offline.',
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: Key('confirm-download-${version.id}'),
                    onPressed: () => Navigator.of(context).pop(true),
                    child: Text('Download ($sizeLabel)'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (ok == true) {
      unawaited(repo.downloadVersion(version));
    }
  }

  Future<void> _confirmAndRemove(
    BuildContext context,
    BibleRepository repo,
  ) async {
    final ok = await showModalBottomSheet<bool>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Remove ${version.name}?',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              const Text(
                'You can still read it online or download it again later.',
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: const Text('Keep'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: Key('confirm-remove-${version.id}'),
                    onPressed: () => Navigator.of(context).pop(true),
                    child: const Text('Remove'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (ok == true) {
      await repo.removeDownload(version.id);
    }
  }
}

Future<void> showAboutTranslationSheet(
  BuildContext context,
  BibleVersion version,
) {
  final theme = Theme.of(context);
  return showModalBottomSheet<void>(
    context: context,
    builder: (context) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                TranslationBadge(translation: version.abbreviation),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(version.name, style: theme.textTheme.titleLarge),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              'Language: ${version.language.toUpperCase()} · '
              'Licence: ${version.license.displayLabel} (${version.license.kind}) · '
              'Edition: ${version.edition}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (version.license.attribution.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(version.license.attribution, style: theme.textTheme.bodyMedium),
            ],
            if (version.license.url != null &&
                version.license.url!.isNotEmpty) ...[
              const SizedBox(height: 12),
              TextButton.icon(
                onPressed: () {
                  final uri = Uri.tryParse(version.license.url!);
                  if (uri != null) unawaited(launchUrl(uri));
                },
                icon: const Icon(Icons.open_in_new, size: 16),
                label: const Text('View licence details'),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

Future<void> showOneTimeOfflineOffer(
  BuildContext context, {
  required BibleVersion version,
  required BibleRepository repo,
  required BibleSyncController sync,
}) async {
  final sizeLabel = formatStorageMb(version.offline.bytes ?? 0);
  await showModalBottomSheet<void>(
    context: context,
    isDismissible: false,
    builder: (sheetContext) => SafeArea(
      child: Padding(
        key: const Key('offline-offer-sheet'),
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Read offline anytime?',
              style: Theme.of(sheetContext).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(
              'Download the ${version.name} ($sizeLabel) to read and search without internet.',
              style: Theme.of(sheetContext).textTheme.bodyMedium,
            ),
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  key: const Key('offline-offer-not-now'),
                  onPressed: () {
                    unawaited(sync.markOfflineOfferSeen());
                    Navigator.of(sheetContext).pop();
                  },
                  child: const Text('Not now'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  key: const Key('offline-offer-download'),
                  onPressed: () {
                    unawaited(sync.markOfflineOfferSeen());
                    Navigator.of(sheetContext).pop();
                    unawaited(repo.downloadVersion(version));
                  },
                  child: const Text('Download'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}
