import 'package:material_ui/material_ui.dart';

import '../../core/bible/bible_models.dart';
import '../../core/theme.dart';
import 'bible_theme.dart';

Future<void> showBibleDisplaySettingsSheet(
  BuildContext context, {
  required BibleReaderSettings initial,
  required ValueChanged<BibleReaderSettings> onChanged,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => _DisplaySettingsSheet(
      initial: initial,
      onChanged: onChanged,
    ),
  );
}

class _DisplaySettingsSheet extends StatefulWidget {
  const _DisplaySettingsSheet({
    required this.initial,
    required this.onChanged,
  });

  final BibleReaderSettings initial;
  final ValueChanged<BibleReaderSettings> onChanged;

  @override
  State<_DisplaySettingsSheet> createState() => _DisplaySettingsSheetState();
}

class _DisplaySettingsSheetState extends State<_DisplaySettingsSheet> {
  late BibleReaderSettings _settings;

  @override
  void initState() {
    super.initState();
    _settings = widget.initial;
  }

  void _update(BibleReaderSettings next) {
    setState(() => _settings = next);
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final palette = BibleReadingPalette.resolve(context, _settings.theme);
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text('Display settings', style: theme.textTheme.titleLarge),
                const Spacer(),
                TextButton(
                  key: const Key('display-reset'),
                  onPressed: () => _update(
                    BibleReaderSettings(
                      versionId: _settings.versionId,
                      parallelVersionId: _settings.parallelVersionId,
                    ),
                  ),
                  child: const Text('Reset'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: palette.background,
                borderRadius: BorderRadius.circular(CompanionTheme.radiusMd),
                border: Border.all(
                  color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7),
                ),
              ),
              child: Text(
                'In the beginning was the Word, and the Word was with God.',
                style: TextStyle(
                  fontFamily: _settings.serif ? CompanionTheme.serifFamily : null,
                  fontSize: _settings.fontSize,
                  height: _settings.lineHeight,
                  color: palette.text,
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                const Text('Text size'),
                Expanded(
                  child: Slider(
                    key: const Key('display-font-slider'),
                    min: 14,
                    max: 32,
                    divisions: 18,
                    value: _settings.fontSize,
                    label: '${_settings.fontSize.round()}',
                    onChanged: (v) => _update(_settings.copyWith(fontSize: v)),
                  ),
                ),
                Text('${_settings.fontSize.round()}'),
              ],
            ),
            const SizedBox(height: 8),
            Text('Line spacing', style: theme.textTheme.labelLarge),
            const SizedBox(height: 6),
            SegmentedButton<BibleLineSpacing>(
              segments: const [
                ButtonSegment(
                  value: BibleLineSpacing.compact,
                  label: Text('Compact'),
                ),
                ButtonSegment(
                  value: BibleLineSpacing.normal,
                  label: Text('Normal'),
                ),
                ButtonSegment(
                  value: BibleLineSpacing.relaxed,
                  label: Text('Relaxed'),
                ),
              ],
              selected: {_settings.lineSpacing},
              onSelectionChanged: (s) =>
                  _update(_settings.copyWith(lineSpacing: s.first)),
            ),
            const SizedBox(height: 12),
            Text('Font', style: theme.textTheme.labelLarge),
            const SizedBox(height: 6),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('Serif')),
                ButtonSegment(value: false, label: Text('Sans')),
              ],
              selected: {_settings.serif},
              onSelectionChanged: (s) =>
                  _update(_settings.copyWith(serif: s.first)),
            ),
            const SizedBox(height: 12),
            Text('Reading theme', style: theme.textTheme.labelLarge),
            const SizedBox(height: 6),
            SegmentedButton<BibleReadingTheme>(
              segments: const [
                ButtonSegment(
                  value: BibleReadingTheme.system,
                  label: Text('System'),
                ),
                ButtonSegment(
                  value: BibleReadingTheme.light,
                  label: Text('Light'),
                ),
                ButtonSegment(
                  value: BibleReadingTheme.sepia,
                  label: Text('Sepia'),
                ),
                ButtonSegment(
                  value: BibleReadingTheme.dark,
                  label: Text('Dark'),
                ),
              ],
              selected: {_settings.theme},
              onSelectionChanged: (s) =>
                  _update(_settings.copyWith(theme: s.first)),
            ),
            const SizedBox(height: 10),
            SwitchListTile(
              key: const Key('display-verse-numbers'),
              title: const Text('Verse numbers'),
              value: _settings.showVerseNumbers,
              onChanged: (v) =>
                  _update(_settings.copyWith(showVerseNumbers: v)),
            ),
            SwitchListTile(
              key: const Key('display-red-letters'),
              title: const Text('Red letters (words of Jesus)'),
              value: _settings.showRedLetters,
              onChanged: (v) => _update(_settings.copyWith(showRedLetters: v)),
            ),
            SwitchListTile(
              key: const Key('display-headings'),
              title: const Text('Section headings'),
              value: _settings.showHeadings,
              onChanged: (v) => _update(_settings.copyWith(showHeadings: v)),
            ),
            SwitchListTile(
              key: const Key('display-verse-per-line'),
              title: const Text('Verse-per-line mode'),
              value: _settings.versePerLine,
              onChanged: (v) => _update(_settings.copyWith(versePerLine: v)),
            ),
          ],
        ),
      ),
    );
  }
}
