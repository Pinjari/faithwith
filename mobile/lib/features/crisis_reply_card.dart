import 'package:material_ui/material_ui.dart';

/// High-emphasis rendering for a `crisis: true` companion reply.
///
/// Deliberately shaped and coloured unlike a normal chat bubble so emergency
/// guidance is easy to find. It never invents hotline numbers and never infers
/// a country from the reply language: only the generic directory name is shown,
/// as plain selectable text (no `url_launcher` dependency exists).
class CrisisReplyCard extends StatelessWidget {
  const CrisisReplyCard({required this.guidance, super.key});

  final String guidance;

  static const heading = 'Your safety matters';
  static const directoryLabel = 'findahelpline.com';
  static const directoryNote =
      'For a directory of crisis lines, you can look up:';

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      label: 'Urgent safety guidance',
      child: Card(
        key: const Key('crisis-reply-card'),
        color: colors.errorContainer,
        elevation: 2,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: colors.error, width: 2),
        ),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(
                    Icons.health_and_safety_outlined,
                    size: 28,
                    color: colors.onErrorContainer,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      heading,
                      style: text.titleLarge?.copyWith(
                        color: colors.onErrorContainer,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                guidance,
                style: text.bodyLarge?.copyWith(
                  color: colors.onErrorContainer,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 16),
              Divider(color: colors.onErrorContainer.withValues(alpha: 0.25)),
              const SizedBox(height: 8),
              Text(
                directoryNote,
                style: text.bodySmall?.copyWith(color: colors.onErrorContainer),
              ),
              const SizedBox(height: 4),
              SelectableText(
                directoryLabel,
                style: text.bodyMedium?.copyWith(
                  color: colors.onErrorContainer,
                  fontWeight: FontWeight.w700,
                  decoration: TextDecoration.underline,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
