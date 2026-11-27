import 'package:material_ui/material_ui.dart';

import '../../core/theme.dart';
import 'onboarding_tokens.dart';
import 'onboarding_widgets.dart';

/// Scene 3 — Try it your way (Chat & Prayer Journal).
///
/// Shows a brief, readable Chat exchange with verified Scripture grounding and
/// how to reach Prayer Journal from the menu.
class SceneTryYourWay extends StatelessWidget {
  const SceneTryYourWay({required this.onContinue, super.key});

  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) {
    final palette = OnboardingPalette.of(context);
    final accent = CompanionTheme.scriptureAccent(context);
    return OnboardingSceneFrame(
      palette: palette,
      children: [
        const SizedBox(height: OnboardingSpace.gap1),
        Semantics(
          header: true,
          child: Text(
            'Try it your way.',
            style: onboardingDisplay(context, color: palette.ink),
          ),
        ),
        const SizedBox(height: OnboardingSpace.gap2),
        Text(
          'Ask questions in Chat with Bible references checked against verified '
          'text.',
          style: onboardingBody(context, color: palette.mutedInk),
        ),
        const SizedBox(height: OnboardingSpace.gap4),
        Semantics(
          container: true,
          label:
              'Example chat exchange: Where should I begin reading the Bible? '
              'Reply suggests starting with the Gospel of Mark, with a '
              'verified BSB citation.',
          excludeSemantics: true,
          child: EditorialCard(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: palette.linen,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: palette.hairline),
                    ),
                    child: Text(
                      'Where should I begin reading the Bible?',
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.4,
                        fontWeight: FontWeight.w500,
                        color: palette.ink,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Start with Mark for a clear, steady look at Jesus’ life and '
                  'teaching.',
                  style: TextStyle(
                    fontFamily: 'serif',
                    fontSize: 16,
                    height: 1.48,
                    color: palette.ink,
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                  decoration: BoxDecoration(
                    color: palette.parchment,
                    borderRadius: BorderRadius.circular(10),
                    border: Border(
                      left: BorderSide(color: accent, width: 3),
                    ),
                  ),
                  child: Text(
                    'Matthew 11:28 · BSB — “Come to Me, all you who are weary '
                    'and burdened, and I will give you rest.”',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.4,
                      color: palette.mutedInk,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: OnboardingSpace.gap3),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.auto_stories_outlined,
              size: 18,
              color: palette.oliveInk,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Keep private prayers in Menu → Prayer Journal and mark how God '
                'answers over time.',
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
      cta: OnboardingPrimaryCta(
        key: const Key('onboarding-primary-cta'),
        label: 'Continue',
        onPressed: onContinue,
      ),
    );
  }
}
