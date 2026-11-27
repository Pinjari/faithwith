import 'package:material_ui/material_ui.dart';

/// Small, visible label naming the Bible translation a Scripture card uses.
class TranslationBadge extends StatelessWidget {
  const TranslationBadge({required this.translation, super.key});

  final String translation;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final trimmed = translation.trim();
    final label = (trimmed.isEmpty ? 'BSB' : trimmed).toUpperCase();
    return Semantics(
      label: 'Bible translation $label',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: colors.secondaryContainer,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: colors.outlineVariant),
        ),
        child: Text(
          label,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: colors.onSecondaryContainer,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.6,
          ),
        ),
      ),
    );
  }
}
