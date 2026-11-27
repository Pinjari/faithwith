import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/audio_focus.dart';
import '../../core/live_call/live_call_voice.dart';
import '../../core/live_call/live_call_voice_preview.dart';
import 'onboarding_tokens.dart';
import 'onboarding_widgets.dart';

/// Scene 4 — Live Call (shown only when `liveCallEnabledProvider` is true).
///
/// Includes an optional Sulafat voice preview using the existing
/// [VoicePreviewSource] and [AudioFocusCoordinator]. Never touches the
/// microphone.
class SceneLiveCall extends ConsumerStatefulWidget {
  const SceneLiveCall({
    required this.onContinue,
    required this.stopSignal,
    super.key,
  });

  final VoidCallback onContinue;
  final Listenable stopSignal;

  @override
  ConsumerState<SceneLiveCall> createState() => _SceneLiveCallState();
}

class _SceneLiveCallState extends ConsumerState<SceneLiveCall> {
  late final VoicePreviewSource _source = ref.read(voicePreviewSourceProvider);
  late final AudioFocusCoordinator _audio = ref.read(audioFocusProvider);
  bool _available = false;
  bool _playing = false;
  Object? _focus;

  @override
  void initState() {
    super.initState();
    widget.stopSignal.addListener(_onStopSignal);
    unawaited(_probe());
  }

  @override
  void didUpdateWidget(SceneLiveCall oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.stopSignal != widget.stopSignal) {
      oldWidget.stopSignal.removeListener(_onStopSignal);
      widget.stopSignal.addListener(_onStopSignal);
    }
  }

  void _onStopSignal() {
    unawaited(_stopPreview());
  }

  Future<void> _probe() async {
    final available = await _source.has(defaultLiveCallVoiceId);
    if (mounted) setState(() => _available = available);
  }

  Future<void> _stopPreview() async {
    if (!_playing) return;
    _audio.release(_focus);
    _focus = null;
    if (mounted) setState(() => _playing = false);
    await _source.stop();
  }

  Future<void> _togglePreview() async {
    if (_playing) return _stopPreview();
    _focus = await _audio.claim('onboarding-voice-preview', () async {
      if (mounted) setState(() => _playing = false);
      await _source.stop();
    });
    if (!mounted) return;
    setState(() => _playing = true);
    try {
      await _source.play(
        defaultLiveCallVoiceId,
        onDone: () {
          if (mounted && _playing) setState(() => _playing = false);
          _audio.release(_focus);
          _focus = null;
        },
      );
    } catch (_) {
      if (mounted) setState(() => _playing = false);
      _audio.release(_focus);
      _focus = null;
    }
  }

  @override
  void dispose() {
    widget.stopSignal.removeListener(_onStopSignal);
    if (_playing) {
      _audio.release(_focus);
      unawaited(_source.stop());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = OnboardingPalette.of(context);
    final compact = MediaQuery.textScalerOf(context).scale(14) > 19;
    final box = compact ? 118.0 : 172.0;
    final orb = compact ? 74.0 : 104.0;

    return OnboardingSceneFrame(
      palette: palette,
      children: [
        const SizedBox(height: OnboardingSpace.gap1),
        Center(
          child: Semantics(
            container: true,
            label: 'Calm voice conversation orb',
            excludeSemantics: true,
            child: SizedBox(
              width: box,
              height: box,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: [
                          palette.ivory.withValues(alpha: 0.7),
                          palette.olive.withValues(alpha: 0.18),
                          palette.olive.withValues(alpha: 0),
                        ],
                        stops: const [0.25, 0.62, 1],
                      ),
                    ),
                    child: const SizedBox.expand(),
                  ),
                  Container(
                    width: orb,
                    height: orb,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: palette.olive,
                      boxShadow: [
                        BoxShadow(
                          color: palette.olive.withValues(alpha: 0.22),
                          blurRadius: 24,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Icon(
                      Icons.graphic_eq_rounded,
                      size: compact ? 28 : 40,
                      color: palette.onOlive,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: OnboardingSpace.gap3),
        Semantics(
          header: true,
          child: Text(
            'Talk when typing feels like too much.',
            style: onboardingDisplay(context, color: palette.ink),
          ),
        ),
        const SizedBox(height: OnboardingSpace.gap2),
        Text(
          'Start a voice conversation from Home whenever you want to speak out '
          'loud, and interrupt anytime.',
          style: onboardingBody(context, color: palette.mutedInk),
        ),
        if (_available) ...[
          const SizedBox(height: OnboardingSpace.gap3),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton.icon(
              key: const Key('onboarding-sulafat-preview'),
              onPressed: () => unawaited(_togglePreview()),
              style: OutlinedButton.styleFrom(
                foregroundColor: palette.oliveInk,
                side: BorderSide(color: palette.hairline, width: 1.2),
                minimumSize: const Size(48, 48),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
              ),
              icon: Icon(
                _playing ? Icons.stop_rounded : Icons.play_arrow_rounded,
                size: 20,
              ),
              label: Text(
                _playing ? 'Stop Sulafat preview' : 'Preview Sulafat voice',
              ),
            ),
          ),
        ],
        const SizedBox(height: OnboardingSpace.gap3),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.mic_off_outlined, size: 18, color: palette.oliveInk),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'The microphone stays off until you deliberately start a real '
                'call.',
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
        onPressed: () {
          unawaited(_stopPreview());
          widget.onContinue();
        },
      ),
    );
  }
}
