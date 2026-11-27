import 'package:material_ui/material_ui.dart';

import 'onboarding_tokens.dart';
import 'onboarding_widgets.dart';

/// The sample entry this scene renders. Kept as data so copy review and tests
/// read the same strings.
abstract final class JournalPreview {
  static const dateLabel = 'THURSDAY · 20 NOVEMBER';
  static const entry =
      'Please give me patience with Dad this week. Help me listen before I '
      'answer.';
  static const answeredLabel = 'Answered';
  static const timingLabel = '6 days later';
}

/// Scene 3 — Prayer Journal.
///
/// One benefit (prayers are kept and can be marked answered) and one visual: a
/// single ivory journal card resting on a linen sheet. The card is static on
/// purpose — the story has no fake interactions, so nothing here promises a
/// write that onboarding does not perform.
class ScenePrayerJournal extends StatelessWidget {
  const ScenePrayerJournal({required this.onContinue, super.key});

  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) {
    final palette = OnboardingPalette.of(context);
    return OnboardingSceneFrame(
      palette: palette,
      children: [
        const SizedBox(height: OnboardingSpace.gap2),
        SceneEyebrow('Prayer journal'),
        const SizedBox(height: 6),
        Semantics(
          header: true,
          child: Text(
            'Keep your prayers. Notice the answers.',
            style: onboardingDisplay(context, color: palette.ink),
          ),
        ),
        const SizedBox(height: OnboardingSpace.gap2),
        Text(
          'Write what is on your heart, then return to it later. When something '
          'changes, mark it answered and keep the story.',
          style: onboardingBody(context, color: palette.mutedInk),
        ),
        const SizedBox(height: OnboardingSpace.gap4),
        const _JournalCard(),
        const SizedBox(height: OnboardingSpace.gap3),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.auto_stories_outlined,
              size: 18,
              color: palette.oliveInk,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Everything is in the Journal tab. Your entries are private to '
                'you.',
                style: onboardingBody(
                  context,
                  color: palette.mutedInk,
                  height: 1.45,
                ),
              ),
            ),
          ],
        ),
      ],
      cta: OnboardingPrimaryCta(label: 'Continue', onPressed: onContinue),
    );
  }
}

class _JournalCard extends StatelessWidget {
  const _JournalCard();

  @override
  Widget build(BuildContext context) {
    final palette = OnboardingPalette.of(context);
    return Semantics(
      container: true,
      label:
          'A saved prayer: “${JournalPreview.entry}” Marked answered '
          '${JournalPreview.timingLabel.toLowerCase()}.',
      excludeSemantics: true,
      child: Stack(
        children: [
          // A second page peeking out beneath, so the card reads as a journal
          // rather than a generic panel.
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 8, top: 8),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: palette.linen,
                  borderRadius: BorderRadius.circular(
                    OnboardingSpace.radiusCard + 2,
                  ),
                  border: Border.all(color: palette.hairline),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 8, bottom: 8),
            child: EditorialCard(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          JournalPreview.dateLabel,
                          style: TextStyle(
                            fontSize: 11,
                            letterSpacing: 0.9,
                            fontWeight: FontWeight.w700,
                            color: palette.mutedInk,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.lock_outline,
                        size: 14,
                        color: palette.mutedInk,
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '“${JournalPreview.entry}”',
                    style: TextStyle(
                      fontFamily: 'serif',
                      fontSize: 18,
                      height: 1.5,
                      color: palette.ink,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Divider(color: palette.hairline, height: 1),
                  const SizedBox(height: 12),
                  // Wrap, not Row: the chip and the timing label must be able
                  // to sit on two lines at 200% text without clipping.
                  Wrap(
                    spacing: 10,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const _AnsweredChip(),
                      Text(
                        JournalPreview.timingLabel,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: palette.mutedInk,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AnsweredChip extends StatelessWidget {
  const _AnsweredChip();

  @override
  Widget build(BuildContext context) {
    final palette = OnboardingPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: palette.olive,
        borderRadius: BorderRadius.circular(OnboardingSpace.radiusPill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.check, size: 13, color: palette.onOlive),
          const SizedBox(width: 4),
          Text(
            JournalPreview.answeredLabel,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.2,
              color: palette.onOlive,
            ),
          ),
        ],
      ),
    );
  }
}
