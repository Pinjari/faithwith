import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import 'onboarding_tokens.dart';
import 'onboarding_widgets.dart';

/// One tradition choice, in the story's wording.
class OnboardingTradition {
  const OnboardingTradition(this.key, this.label);

  final String key;
  final String label;
}

/// One verified translation choice plus its one-line description.
class OnboardingTranslation {
  const OnboardingTranslation(this.code, this.description);

  final String code;
  final String description;
}

const onboardingTraditions = <OnboardingTradition>[
  OnboardingTradition('protestant', 'Protestant'),
  OnboardingTradition('catholic', 'Catholic'),
  OnboardingTradition('orthodox', 'Orthodox'),
  OnboardingTradition('anglican', 'Anglican'),
  OnboardingTradition('exploring', 'Exploring'),
];

const onboardingTranslations = <OnboardingTranslation>[
  OnboardingTranslation('BSB', 'Modern, literal, and widely read.'),
  OnboardingTranslation('WEB', 'Public domain, faithful, and free to share.'),
  OnboardingTranslation('KJV', 'The classic 1611 text, beloved for centuries.'),
];

/// Scene 4 — Private Sanctuary.
///
/// One ivory card holds the tradition and translation choices; the description
/// under the translations crossfades with `AnimatedSwitcher`. A linen privacy
/// strip settles its lock into place with a light haptic and states exactly
/// where these choices go.
class SceneSanctuarySetup extends StatefulWidget {
  const SceneSanctuarySetup({
    required this.tradition,
    required this.translation,
    required this.onTradition,
    required this.onTranslation,
    required this.onEnter,
    required this.busy,
    required this.privacyNote,
    super.key,
  });

  final String? tradition;
  final String translation;
  final ValueChanged<String> onTradition;
  final ValueChanged<String> onTranslation;
  final VoidCallback onEnter;
  final bool busy;

  /// Exactly where these choices go in this build.
  final String privacyNote;

  @override
  State<SceneSanctuarySetup> createState() => _SceneSanctuarySetupState();
}

class _SceneSanctuarySetupState extends State<SceneSanctuarySetup>
    with SingleTickerProviderStateMixin {
  late final AnimationController _lock = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  );
  late bool _started = false;
  bool _felt = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (OnboardingMotion.reduced(context)) {
      _lock.value = 1;
      _settle();
    } else {
      _lock.forward(from: 0).whenComplete(_settle);
    }
  }

  void _settle() {
    if (_felt || !mounted) return;
    _felt = true;
    unawaited(HapticFeedback.lightImpact());
  }

  @override
  void dispose() {
    _lock.dispose();
    super.dispose();
  }

  String get _description => onboardingTranslations
      .firstWhere(
        (entry) => entry.code == widget.translation,
        orElse: () => onboardingTranslations.first,
      )
      .description;

  @override
  Widget build(BuildContext context) {
    final palette = OnboardingPalette.of(context);
    return OnboardingSceneFrame(
      palette: palette,
      children: [
        const SizedBox(height: OnboardingSpace.gap2),
        Semantics(
          header: true,
          child: Text(
            'Make it yours.',
            style: onboardingDisplay(context, color: palette.ink),
          ),
        ),
        const SizedBox(height: OnboardingSpace.gap2),
        Text(
          'A few gentle choices, and your sanctuary is ready.',
          style: onboardingBody(context, color: palette.mutedInk),
        ),
        const SizedBox(height: OnboardingSpace.gap4),
        EditorialCard(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SectionLabel('Your tradition', palette: palette),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final tradition in onboardingTraditions)
                    _Pill(
                      key: Key('tradition-${tradition.key}'),
                      label: tradition.label,
                      selected: widget.tradition == tradition.key,
                      palette: palette,
                      onTap: () {
                        unawaited(HapticFeedback.selectionClick());
                        widget.onTradition(tradition.key);
                      },
                    ),
                ],
              ),
              const SizedBox(height: OnboardingSpace.gap4),
              _SectionLabel('Your Bible', palette: palette),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final translation in onboardingTranslations)
                    _Pill(
                      key: Key('translation-${translation.code}'),
                      label: translation.code,
                      selected: widget.translation == translation.code,
                      palette: palette,
                      onTap: () {
                        unawaited(HapticFeedback.selectionClick());
                        widget.onTranslation(translation.code);
                      },
                    ),
                ],
              ),
              const SizedBox(height: 12),
              AnimatedSwitcher(
                duration: OnboardingMotion.of(
                  context,
                  const Duration(milliseconds: 220),
                ),
                switchInCurve: Curves.easeOut,
                switchOutCurve: Curves.easeIn,
                layoutBuilder: (current, previous) => Stack(
                  alignment: AlignmentDirectional.centerStart,
                  children: [...previous, if (current != null) current],
                ),
                child: Text(
                  _description,
                  key: ValueKey(widget.translation),
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    color: palette.mutedInk,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: OnboardingSpace.gap3),
        AnimatedBuilder(
          animation: _lock,
          builder: (context, child) {
            final t = Curves.easeOutBack.transform(_lock.value.clamp(0.0, 1.0));
            return Opacity(
              opacity: _lock.value.clamp(0.0, 1.0),
              child: Transform.translate(
                offset: Offset(0, 6 * (1 - _lock.value)),
                child: Transform.scale(scale: 0.86 + 0.14 * t, child: child),
              ),
            );
          },
          child: _PrivacyStrip(palette: palette, note: widget.privacyNote),
        ),
      ],
      cta: OnboardingPrimaryCta(
        label: widget.busy ? 'Saving…' : 'Enter Your Sanctuary',
        semanticLabel: 'Enter your sanctuary',
        onPressed: widget.busy ? null : widget.onEnter,
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text, {required this.palette});

  final String text;
  final OnboardingPalette palette;

  @override
  Widget build(BuildContext context) => Text(
    text.toUpperCase(),
    style: TextStyle(
      fontSize: 10.5,
      letterSpacing: 1.4,
      fontWeight: FontWeight.w700,
      color: palette.mutedInk,
    ),
  );
}

class _Pill extends StatelessWidget {
  const _Pill({
    required this.label,
    required this.selected,
    required this.palette,
    required this.onTap,
    super.key,
  });

  final String label;
  final bool selected;
  final OnboardingPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: selected ? palette.olive : palette.parchment,
        shape: StadiumBorder(
          side: BorderSide(
            color: selected ? palette.olive : palette.hairline,
            width: 1.2,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          // Keep keyboard focus visible without greying out the brand fill.
          focusColor: palette.oliveInk.withValues(alpha: 0.14),
          hoverColor: palette.oliveInk.withValues(alpha: 0.08),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (selected) ...[
                  Icon(Icons.check, size: 13, color: palette.onOlive),
                  const SizedBox(width: 5),
                ],
                Flexible(
                  child: Text(
                    label,
                    softWrap: true,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: selected ? palette.onOlive : palette.ink,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PrivacyStrip extends StatelessWidget {
  const _PrivacyStrip({required this.palette, required this.note});

  final OnboardingPalette palette;
  final String note;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.linen,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: palette.hairline),
      ),
      child: Padding(
        padding: const EdgeInsets.all(OnboardingSpace.gap3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: palette.ivory,
                border: Border.all(color: palette.hairline),
              ),
              child: Icon(
                Icons.lock_outline,
                size: 16,
                color: palette.oliveInk,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Your settings',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: palette.ink,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    note,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.4,
                      color: palette.mutedInk,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
