import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import 'onboarding_tokens.dart';
import 'onboarding_widgets.dart';

/// One intent option. Keys are stable and saved in `OnboardingPreferences`.
class OnboardingIntent {
  const OnboardingIntent(this.key, this.label, this.icon);

  final String key;
  final String label;
  final IconData icon;
}

const onboardingIntents = <OnboardingIntent>[
  OnboardingIntent('faith', 'Grow in faith', Icons.spa_outlined),
  OnboardingIntent(
    'scripture',
    'Understand Scripture',
    Icons.menu_book_outlined,
  ),
  OnboardingIntent(
    'prayer',
    'Find words for prayer',
    Icons.volunteer_activism_outlined,
  ),
  OnboardingIntent(
    'talk',
    'Talk through something',
    Icons.chat_bubble_outline_rounded,
  ),
];

/// Scene 2 — What brings you here?
///
/// Four clear, reversible multi-select choices. Users may continue without
/// selecting any; deeper preferences stay in Settings.
class SceneIntentVoice extends StatefulWidget {
  const SceneIntentVoice({
    required this.selected,
    required this.onToggle,
    required this.onContinue,
    super.key,
  });

  final Set<String> selected;
  final ValueChanged<String> onToggle;
  final VoidCallback onContinue;

  @override
  State<SceneIntentVoice> createState() => _SceneIntentVoiceState();
}

class _SceneIntentVoiceState extends State<SceneIntentVoice>
    with SingleTickerProviderStateMixin {
  late final AnimationController _entrance = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (OnboardingMotion.reduced(context)) {
      _entrance.value = 1;
    } else {
      _entrance.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _entrance.dispose();
    super.dispose();
  }

  void _select(String key) {
    unawaited(HapticFeedback.selectionClick());
    widget.onToggle(key);
  }

  @override
  Widget build(BuildContext context) {
    final palette = OnboardingPalette.of(context);
    return OnboardingSceneFrame(
      palette: palette,
      children: [
        const SizedBox(height: OnboardingSpace.gap1),
        Semantics(
          header: true,
          child: Text(
            'What brings you here?',
            style: onboardingDisplay(context, color: palette.ink),
          ),
        ),
        const SizedBox(height: OnboardingSpace.gap2),
        Text(
          'Choose what fits today, or continue without choosing. You can change '
          'preferences anytime in Settings.',
          style: onboardingBody(context, color: palette.mutedInk),
        ),
        const SizedBox(height: OnboardingSpace.gap4),
        for (var i = 0; i < onboardingIntents.length; i++) ...[
          StaggeredReveal(
            animation: _entrance,
            begin: (i * 0.08).clamp(0.0, 0.5),
            end: (0.45 + i * 0.1).clamp(0.0, 1.0),
            child: Padding(
              padding: const EdgeInsets.only(bottom: OnboardingSpace.gap2),
              child: _IntentCard(
                intent: onboardingIntents[i],
                selected: widget.selected.contains(onboardingIntents[i].key),
                palette: palette,
                onTap: () => _select(onboardingIntents[i].key),
              ),
            ),
          ),
        ],
      ],
      cta: OnboardingPrimaryCta(
        key: const Key('onboarding-primary-cta'),
        label: 'Continue',
        onPressed: widget.onContinue,
      ),
    );
  }
}

class _IntentCard extends StatelessWidget {
  const _IntentCard({
    required this.intent,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  final OnboardingIntent intent;
  final bool selected;
  final OnboardingPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: intent.label,
      child: Material(
        color: selected ? palette.linen : palette.ivory,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: selected ? palette.olive : palette.hairline,
            width: selected ? 1.6 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key('intent-${intent.key}'),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 52),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: OnboardingSpace.gap3,
                vertical: 14,
              ),
              child: Row(
                children: [
                  Icon(intent.icon, size: 20, color: palette.oliveInk),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      intent.label,
                      style: TextStyle(
                        fontSize: 15,
                        height: 1.35,
                        fontWeight: FontWeight.w500,
                        color: palette.ink,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  AnimatedContainer(
                    duration: OnboardingMotion.of(
                      context,
                      const Duration(milliseconds: 180),
                    ),
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: selected ? palette.olive : Colors.transparent,
                      border: Border.all(
                        color: selected ? palette.olive : palette.hairline,
                        width: 1.4,
                      ),
                    ),
                    child: selected
                        ? Icon(Icons.check, size: 14, color: palette.onOlive)
                        : null,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
