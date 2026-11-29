import 'package:material_ui/material_ui.dart';

import '../companion_mark.dart';
import 'onboarding_tokens.dart';
import 'onboarding_widgets.dart';

/// Optional starter drafts the person can carry into Home's composer without
/// auto-sending.
const onboardingStarterDrafts = <String>[
  'How do I start praying when I don’t know what to say?',
  'Where should I begin reading the Bible?',
];

/// Final onboarding step — Ready to begin.
class SceneReady extends StatelessWidget {
  const SceneReady({
    required this.selectedDraft,
    required this.onSelectDraft,
    required this.onEnter,
    required this.busy,
    super.key,
  });

  final String? selectedDraft;
  final ValueChanged<String?> onSelectDraft;
  final VoidCallback onEnter;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final palette = OnboardingPalette.of(context);
    return OnboardingSceneFrame(
      palette: palette,
      children: [
        const SizedBox(height: OnboardingSpace.gap1),
        Center(
          child: Container(
            width: 84,
            height: 84,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: [
                  palette.ivory,
                  palette.ochre.withValues(alpha: 0.16),
                  palette.ochre.withValues(alpha: 0),
                ],
                stops: const [0.35, 0.72, 1.0],
              ),
            ),
            child: const Center(child: CompanionMark(size: 56)),
          ),
        ),
        const SizedBox(height: OnboardingSpace.gap4),
        Semantics(
          header: true,
          child: Text(
            'Start wherever you are.',
            style: onboardingDisplay(context, color: palette.ink),
          ),
        ),
        const SizedBox(height: OnboardingSpace.gap2),
        Text(
          'Type a question or begin a voice conversation when you’re ready. '
          'Processing consent and optional voice memory stay separate user '
          'choices.',
          style: onboardingBody(context, color: palette.mutedInk),
        ),
        const SizedBox(height: OnboardingSpace.gap4),
        Text(
          'OPTIONAL · PUT A QUESTION IN YOUR COMPOSER',
          style: TextStyle(
            fontSize: 10.5,
            letterSpacing: 1.3,
            fontWeight: FontWeight.w700,
            color: palette.mutedInk,
          ),
        ),
        const SizedBox(height: 10),
        for (final draft in onboardingStarterDrafts) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Semantics(
              button: true,
              selected: selectedDraft == draft,
              label: draft,
              child: Material(
                color: selectedDraft == draft ? palette.linen : palette.ivory,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(
                    color: selectedDraft == draft
                        ? palette.olive
                        : palette.hairline,
                    width: selectedDraft == draft ? 1.5 : 1,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: Key(
                    'onboarding-draft-${onboardingStarterDrafts.indexOf(draft)}',
                  ),
                  onTap: () => onSelectDraft(
                    selectedDraft == draft ? null : draft,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            draft,
                            style: TextStyle(
                              fontSize: 13.5,
                              height: 1.35,
                              fontWeight: FontWeight.w500,
                              color: palette.ink,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Icon(
                          selectedDraft == draft
                              ? Icons.check_circle
                              : Icons.arrow_outward_rounded,
                          size: 17,
                          color: selectedDraft == draft
                              ? palette.oliveInk
                              : palette.mutedInk,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
      cta: OnboardingPrimaryCta(
        key: const Key('onboarding-open-companion'),
        label: busy ? 'Opening…' : 'Open Companion',
        semanticLabel: 'Open Companion',
        onPressed: busy ? null : onEnter,
      ),
    );
  }
}
