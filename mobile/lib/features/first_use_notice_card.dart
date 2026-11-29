import 'package:material_ui/material_ui.dart';

/// One-time explanation of what the companion can and cannot do.
///
/// The offline preview stays usable before acknowledgement.
class FirstUseNoticeCard extends StatefulWidget {
  const FirstUseNoticeCard({this.onDismiss, this.signedIn = false, super.key});

  final VoidCallback? onDismiss;
  final bool signedIn;

  static const title = 'Before you begin';
  static const points = <String>[
    'Noah is an AI companion for encouragement and Bible study.',
    'It is not a pastor, doctor, or therapist.',
    'It is not a substitute for your church, professional care, or emergency services.',
    'AI can be wrong. Check anything important with trusted people and Scripture.',
  ];
  static const privacyPoints = <String>[
    "When you send a message, voice note, or study photo, it is sent to Google's Gemini AI service to produce your reply. If Gemini is unavailable, a backup AI provider (Anthropic or OpenAI) may be used.",
    'Chat history older than 30 days is scheduled for deletion. You can delete it sooner in Chat privacy.',
  ];
  static const dismissLabel = 'Got it';
  static const consentLabel = 'Allow and continue';

  @override
  State<FirstUseNoticeCard> createState() => _FirstUseNoticeCardState();
}

class _FirstUseNoticeCardState extends State<FirstUseNoticeCard> {
  bool _isAdult = false;

  @override
  Widget build(BuildContext context) {
    final signedIn = widget.signedIn;
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Card(
      key: const Key('first-use-notice'),
      color: colors.secondaryContainer,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.info_outline, color: colors.onSecondaryContainer),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    FirstUseNoticeCard.title,
                    style: text.titleMedium?.copyWith(
                      color: colors.onSecondaryContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            for (final point in [
              ...FirstUseNoticeCard.points,
              if (signedIn) ...FirstUseNoticeCard.privacyPoints,
            ])
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '•',
                      style: text.bodyMedium?.copyWith(
                        color: colors.onSecondaryContainer,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        point,
                        style: text.bodyMedium?.copyWith(
                          color: colors.onSecondaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (signedIn)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('I am 18 or older'),
                value: _isAdult,
                onChanged: (value) => setState(() => _isAdult = value == true),
              ),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                onPressed: signedIn && !_isAdult ? null : widget.onDismiss,
                child: Text(
                  signedIn
                      ? FirstUseNoticeCard.consentLabel
                      : FirstUseNoticeCard.dismissLabel,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
