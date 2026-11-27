import 'dart:async';

import 'package:flutter/services.dart' show AssetBundle, HapticFeedback;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/live_call/live_call_controller.dart';
import '../../core/onboarding.dart';
import '../../core/onboarding_preferences.dart';
import '../../core/worker_api.dart';
import 'onboarding_audio_controller.dart';
import 'onboarding_script.dart';
import 'onboarding_tokens.dart';
import 'scene_intent_voice.dart';
import 'scene_live_call.dart';
import 'scene_pause.dart';
import 'scene_ready.dart';
import 'scene_try_your_way.dart';

/// The first-run story: 4 steps without Live Call or 5 steps with Live Call.
///
/// Narration is optional and muted until the user starts it, and stops
/// automatically on Skip, Back, app backgrounding, or completion. Skip exits
/// immediately to Home without requiring preferences or a network request.
class OnboardingStoryFlow extends ConsumerStatefulWidget {
  const OnboardingStoryFlow({
    required this.onDone,
    this.narrationPlayerFactory,
    this.narrationBundle,
    super.key,
  });

  final VoidCallback onDone;
  final NarrationPlayer Function()? narrationPlayerFactory;
  final AssetBundle? narrationBundle;

  @override
  ConsumerState<OnboardingStoryFlow> createState() =>
      _OnboardingStoryFlowState();
}

class _OnboardingStoryFlowState extends ConsumerState<OnboardingStoryFlow>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final OnboardingAudioController _audio;
  late final AnimationController _timeline;
  late final AnimationController _enter;
  final ChangeNotifier _stopPreviewSignal = ChangeNotifier();

  int _scenePosition = 0;
  final Set<String> _intents = <String>{};
  String? _selectedDraft;
  bool _finishing = false;
  bool _preparedAudio = false;
  Duration _reported = Duration.zero;

  late final List<int> _sceneIndexes = [
    0,
    1,
    2,
    if (ref.read(liveCallEnabledProvider)) 3,
    4,
  ];

  int get _sceneCount => _sceneIndexes.length;
  int get _scriptIndex => _sceneIndexes[_scenePosition];
  OnboardingScript get _script => onboardingScripts[_scriptIndex];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _audio = OnboardingAudioController(
      vsync: this,
      playerFactory:
          widget.narrationPlayerFactory ??
          ref.read(onboardingNarrationPlayerFactoryProvider),
      bundle:
          widget.narrationBundle ?? ref.read(onboardingNarrationBundleProvider),
    )..addListener(_onAudioChanged);
    _timeline = AnimationController(vsync: this, duration: _script.duration)
      ..addListener(_reportPosition);
    _enter = AnimationController(vsync: this, duration: OnboardingMotion.enter);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_startScene(0));
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      _stopAllAudio();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopPreviewSignal.dispose();
    _timeline.dispose();
    _enter.dispose();
    _audio.removeListener(_onAudioChanged);
    _audio.dispose();
    super.dispose();
  }

  void _onAudioChanged() {
    if (mounted) setState(() {});
  }

  void _stopAllAudio() {
    _audio.stopImmediately();
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    _stopPreviewSignal.notifyListeners();
  }

  void _reportPosition() {
    final elapsed = _timeline.duration! * _timeline.value;
    if ((elapsed - _reported).abs() < const Duration(milliseconds: 250)) return;
    _reported = elapsed;
    _audio.notePosition(elapsed);
  }

  Future<void> _startScene(int position) async {
    _timeline.stop();
    _timeline.duration = onboardingScripts[_sceneIndexes[position]].duration;
    _timeline.forward(from: 0);
    _reported = Duration.zero;
    await _audio.enterScene(_sceneIndexes[position]);
    if (!mounted) return;
    _preparedAudio = true;
    setState(() {});
  }

  void _goTo(int position, {bool stopAudio = false}) {
    if (_finishing) return;
    if (position < 0 || position >= _sceneCount) return;
    unawaited(HapticFeedback.selectionClick());
    if (stopAudio) _stopAllAudio();
    setState(() => _scenePosition = position);
    unawaited(_startScene(position));
  }

  void _next() => _goTo(_scenePosition + 1);
  void _back() => _goTo(_scenePosition - 1, stopAudio: true);

  void _toggleSound() {
    if (!_audio.narrationAvailable) return;
    unawaited(HapticFeedback.selectionClick());
    unawaited(_audio.setSoundEnabled(!_audio.soundEnabled));
  }

  OnboardingPreferences get _preferences => OnboardingPreferences(
    intents: _intents.toList(),
  );

  Future<void> _finish({bool skipped = false}) async {
    if (_finishing) return;
    setState(() => _finishing = true);
    _timeline.stop();
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    _stopPreviewSignal.notifyListeners();

    if (skipped) {
      _audio.stopImmediately();
      try {
        await ref.read(onboardingStoreProvider).markCompleted();
      } catch (_) {}
      if (mounted) widget.onDone();
      return;
    }

    if (_selectedDraft != null) {
      ref.read(onboardingInitialDraftProvider.notifier).state = _selectedDraft;
    }

    // Local write + completion happen before any network request so offline or
    // slow connections never block reaching Companion.
    final api = ref.read(workerApiProvider);
    final local = _preferences.copyWith(
      pendingSync: api != null,
      savedAt: DateTime.now().toUtc(),
    );
    try {
      await ref.read(onboardingPreferencesStoreProvider).save(local);
    } catch (_) {}
    try {
      await ref.read(onboardingStoreProvider).markCompleted();
    } catch (_) {}
    if (api != null) {
      unawaited(ref.read(onboardingSyncServiceProvider).flush());
    }

    final audioFade = _audio.fadeOutAndStop(OnboardingMotion.fadeOut);
    if (!OnboardingMotion.reduced(context)) {
      await _enter.forward(from: 0);
    }
    await audioFade;
    if (mounted) widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    final palette = OnboardingPalette.of(context);
    final reduce = OnboardingMotion.reduced(context);
    final script = _script;

    return PopScope(
      canPop: _scenePosition == 0 && !_finishing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _scenePosition > 0 && !_finishing) _back();
      },
      child: Scaffold(
        backgroundColor: palette.parchment,
        body: Stack(
          children: [
            SafeArea(
              child: Column(
                children: [
                  _Chrome(
                    scene: _scenePosition,
                    count: _sceneCount,
                    palette: palette,
                    timeline: _timeline,
                    soundEnabled: _audio.soundEnabled,
                    narrationAvailable: _audio.narrationAvailable,
                    prepared: _preparedAudio,
                    busy: _finishing,
                    canBack: _scenePosition > 0,
                    onBack: _back,
                    onToggleSound: _toggleSound,
                    onSkip: () => unawaited(_finish(skipped: true)),
                  ),
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: OnboardingMotion.of(
                        context,
                        OnboardingMotion.scene,
                      ),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      transitionBuilder: (child, animation) {
                        if (reduce) return child;
                        return FadeTransition(
                          opacity: animation,
                          child: child,
                        );
                      },
                      child: KeyedSubtree(
                        key: ValueKey(_scriptIndex),
                        child: _sceneFor(_scriptIndex),
                      ),
                    ),
                  ),
                  if (_audio.soundEnabled && _audio.narrationAvailable)
                    _CaptionBar(
                      script: script,
                      timeline: _timeline,
                      palette: palette,
                      reduceMotion: reduce,
                    ),
                ],
              ),
            ),
            IgnorePointer(
              child: AnimatedBuilder(
                animation: _enter,
                builder: (context, _) {
                  if (_enter.value == 0) return const SizedBox.shrink();
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: const Alignment(0, -0.15),
                        radius: 0.22 + 0.95 * _enter.value,
                        colors: [
                          palette.parchment,
                          palette.parchment,
                          palette.parchment.withValues(alpha: 0),
                        ],
                        stops: const [0, 0.62, 1],
                      ),
                    ),
                    child: const SizedBox.expand(),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sceneFor(int index) => switch (index) {
    0 => ScenePause(
      onBegin: _next,
      onSkip: () => unawaited(_finish(skipped: true)),
    ),
    1 => SceneIntentVoice(
      selected: _intents,
      onToggle: (key) => setState(() {
        if (!_intents.remove(key)) _intents.add(key);
      }),
      onContinue: _next,
    ),
    2 => SceneTryYourWay(onContinue: _next),
    3 => SceneLiveCall(
      onContinue: _next,
      stopSignal: _stopPreviewSignal,
    ),
    _ => SceneReady(
      selectedDraft: _selectedDraft,
      onSelectDraft: (draft) => setState(() => _selectedDraft = draft),
      onEnter: () => unawaited(_finish()),
      busy: _finishing,
    ),
  };
}

class _Chrome extends StatelessWidget {
  const _Chrome({
    required this.scene,
    required this.count,
    required this.palette,
    required this.timeline,
    required this.soundEnabled,
    required this.narrationAvailable,
    required this.prepared,
    required this.busy,
    required this.canBack,
    required this.onBack,
    required this.onToggleSound,
    required this.onSkip,
  });

  final int scene;
  final int count;
  final OnboardingPalette palette;
  final Animation<double> timeline;
  final bool soundEnabled;
  final bool narrationAvailable;
  final bool prepared;
  final bool busy;
  final bool canBack;
  final VoidCallback onBack;
  final VoidCallback onToggleSound;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) {
    final canHear = narrationAvailable;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Row(
        children: [
          if (canBack)
            IconButton(
              key: const Key('onboarding-back'),
              tooltip: 'Back',
              onPressed: busy ? null : onBack,
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: Icon(
                Icons.arrow_back_rounded,
                size: 22,
                color: palette.ink,
              ),
            )
          else
            const SizedBox(width: 12),
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 148),
                child: Semantics(
                  key: const Key('onboarding-progress'),
                  label: 'Step ${scene + 1} of $count',
                  child: AnimatedBuilder(
                    animation: timeline,
                    builder: (context, _) => Row(
                      children: [
                        for (var i = 0; i < count; i++) ...[
                          if (i > 0) const SizedBox(width: 6),
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(2),
                              child: SizedBox(
                                height: 3,
                                child: Stack(
                                  children: [
                                    Positioned.fill(
                                      child: ColoredBox(
                                        color: palette.hairline,
                                      ),
                                    ),
                                    Positioned.fill(
                                      child: FractionallySizedBox(
                                        alignment:
                                            AlignmentDirectional.centerStart,
                                        widthFactor: i <= scene ? 1 : 0,
                                        child: ColoredBox(color: palette.olive),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            key: const Key('onboarding-sound'),
            onPressed: prepared && canHear && !busy ? onToggleSound : null,
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            tooltip: !prepared
                ? 'Narration'
                : canHear
                ? (soundEnabled ? 'Mute narration' : 'Play narration')
                : 'Narration is not bundled in this build',
            icon: Icon(
              !prepared || !canHear
                  ? Icons.volume_off_outlined
                  : (soundEnabled
                        ? Icons.volume_up_outlined
                        : Icons.volume_off),
              size: 21,
              color: canHear ? palette.oliveInk : palette.mutedInk,
            ),
          ),
          TextButton(
            key: const Key('onboarding-skip'),
            onPressed: busy ? null : onSkip,
            style: TextButton.styleFrom(
              foregroundColor: palette.mutedInk,
              minimumSize: const Size(48, 48),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              textStyle: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
              ),
            ),
            child: const Text('Skip'),
          ),
        ],
      ),
    );
  }
}

class _CaptionBar extends StatelessWidget {
  const _CaptionBar({
    required this.script,
    required this.timeline,
    required this.palette,
    required this.reduceMotion,
  });

  final OnboardingScript script;
  final Animation<double> timeline;
  final OnboardingPalette palette;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: timeline,
      builder: (context, _) {
        final elapsed = script.duration * timeline.value;
        final cue = script.cueAt(elapsed);
        return Semantics(
          key: const Key('onboarding-caption'),
          container: true,
          liveRegion: true,
          label: cue.text,
          excludeSemantics: true,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(
              OnboardingSpace.page,
              6,
              OnboardingSpace.page,
              14,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(
                    Icons.graphic_eq,
                    size: 15,
                    color: palette.oliveInk,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: reduceMotion
                        ? Duration.zero
                        : OnboardingMotion.chrome,
                    layoutBuilder: (current, previous) => Stack(
                      alignment: AlignmentDirectional.topStart,
                      children: [if (current != null) current],
                    ),
                    child: Text(
                      cue.text,
                      key: ValueKey(cue.text),
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.45,
                        letterSpacing: 0.1,
                        color: palette.mutedInk,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
