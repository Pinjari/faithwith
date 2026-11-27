import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/worker_api.dart';
import 'reply_bubble.dart';

/// Bible Photo Study result.
///
/// Three things are deliberately kept apart:
/// 1. the OCR text from the photo (unverified, may come from any translation),
/// 2. the user-confirmed reference resolved against the local BSB source, and
/// 3. the generated companion explanation.
///
/// Only (2) renders as Scripture. A reference is a candidate until the user taps
/// Confirm, and a photo without a resolvable passage shows an unverified state
/// with no Scripture card at all.
class PhotoStudyCard extends ConsumerStatefulWidget {
  const PhotoStudyCard({
    required this.details,
    required this.onRetake,
    required this.onChooseAnother,
    super.key,
  });

  final Json details;
  final VoidCallback onRetake;
  final VoidCallback onChooseAnother;

  @override
  ConsumerState<PhotoStudyCard> createState() => _PhotoStudyCardState();
}

class _PhotoStudyCardState extends ConsumerState<PhotoStudyCard> {
  final _reference = TextEditingController();
  bool _confirming = false;
  String? _error;
  Json? _verified;

  @override
  void initState() {
    super.initState();
    final candidates = _candidates;
    if (candidates.isNotEmpty) _reference.text = candidates.first;
  }

  @override
  void dispose() {
    _reference.dispose();
    super.dispose();
  }

  List<String> get _candidates =>
      (widget.details['passageCandidates'] as List?)
          ?.map((value) => '$value')
          .toList() ??
      const [];

  String get _extractedText => '${widget.details['extractedText'] ?? ''}';
  String get _reply => '${widget.details['reply'] ?? ''}';

  Future<void> _confirm() async {
    final api = ref.read(workerApiProvider);
    final reference = _reference.text.trim();
    if (api == null) return;
    if (reference.isEmpty) {
      setState(() => _error = 'Enter a book, chapter and verse to confirm.');
      return;
    }
    setState(() {
      _confirming = true;
      _error = null;
    });
    try {
      final result = await api.resolveScripture(reference);
      if (!mounted) return;
      setState(() {
        _confirming = false;
        if (result['verified'] == true) {
          _verified = result;
        } else {
          _verified = null;
          _error =
              'That passage is not verified in our labeled BSB source. '
              'Check the book, chapter and verse, or retake the photo.';
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _confirming = false;
        _verified = null;
        _error = requestError(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final verified = _verified;
    return Card(
      key: const Key('photo-study-card'),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.photo_camera_outlined),
                const SizedBox(width: 10),
                Expanded(
                  child: Text('Bible photo study', style: text.titleMedium),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Text('Text from your photo', style: text.labelLarge),
                ),
                const Chip(
                  label: Text('Unverified OCR'),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
            const SizedBox(height: 4),
            SelectableText(
              _extractedText,
              key: const Key('photo-extracted-text'),
              style: text.bodyMedium,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                TextButton.icon(
                  key: const Key('photo-retake'),
                  onPressed: _confirming ? null : widget.onRetake,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retake photo'),
                ),
                TextButton.icon(
                  key: const Key('photo-choose-another'),
                  onPressed: _confirming ? null : widget.onChooseAnother,
                  icon: const Icon(Icons.photo_library_outlined),
                  label: const Text('Choose another'),
                ),
              ],
            ),
            const Divider(height: 24),
            Text('Confirm the passage', style: text.labelLarge),
            const SizedBox(height: 4),
            Text(
              'A reference found in the photo or suggested by the model is only '
              'a candidate. Confirm or correct it to see the labeled BSB text.',
              style: text.bodySmall,
            ),
            if (_candidates.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final candidate in _candidates)
                    ActionChip(
                      key: Key('passage-candidate-$candidate'),
                      label: Text(candidate),
                      onPressed: _confirming
                          ? null
                          : () => setState(() {
                              _reference.text = candidate;
                              _error = null;
                              _verified = null;
                            }),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 8),
            TextField(
              key: const Key('passage-reference-field'),
              controller: _reference,
              enabled: !_confirming,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _confirm(),
              decoration: const InputDecoration(
                labelText: 'Reference',
                hintText: 'Psalm 23:1',
                border: OutlineInputBorder(),
                helperText: 'Book chapter:verse, or a range with a hyphen.',
              ),
            ),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  error,
                  key: const Key('passage-unverified'),
                  style: TextStyle(color: colors.error),
                ),
              ),
            const SizedBox(height: 8),
            FilledButton.icon(
              key: const Key('passage-confirm'),
              onPressed: _confirming ? null : _confirm,
              icon: _confirming
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.verified_outlined),
              label: const Text('Confirm passage'),
            ),
            if (verified != null) ...[
              const SizedBox(height: 16),
              Row(
                children: [
                  const Icon(Icons.menu_book_outlined, size: 18),
                  const SizedBox(width: 8),
                  Text('Verified BSB text', style: text.labelLarge),
                ],
              ),
              const SizedBox(height: 8),
              CitationCard(
                reference: '${verified['reference']}',
                translation: '${verified['translation'] ?? 'BSB'}',
                excerpt: '${verified['text']}',
              ),
              const SizedBox(height: 6),
              Text(
                'This is the labeled BSB wording. The translation printed in '
                'your photo may differ.',
                key: const Key('photo-bsb-translation-note'),
                style: text.bodySmall,
              ),
            ],
            const Divider(height: 24),
            Text('Companion reflection', style: text.labelLarge),
            const SizedBox(height: 4),
            Text(
              'Generated explanation of the photographed text - not Scripture.',
              style: text.bodySmall,
            ),
            const SizedBox(height: 6),
            SelectableText(_reply, style: text.bodyMedium),
          ],
        ),
      ),
    );
  }
}
