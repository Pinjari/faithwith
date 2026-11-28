import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/audio_focus.dart';
import '../core/chat_time.dart';
import '../core/live_call/live_call_controller.dart';
import '../core/live_call/voice_continuity.dart';
import '../core/motion.dart';
import '../core/reply_feedback.dart';
import '../core/theme.dart';
import '../core/worker_api.dart';
import 'crisis_reply_card.dart';
import 'reply_actions.dart';

/// Full-screen Live Call.
///
/// Deliberately minimal: one living orb, the person's live words, a quiet
/// transcript and icon-only controls. Every state and control still has a
/// spoken label for TalkBack (the status is a live region), so removing the
/// visible text removes nothing for screen-reader users.
///
/// The screen owns nothing but presentation: the controller owns the session,
/// the microphone, playback and cleanup. Leaving the screen (back, close, sign
/// out, app closing) disposes it, which ends the call.
class LiveCallScreen extends ConsumerStatefulWidget {
  const LiveCallScreen({this.autoStart = false, super.key});

  /// Start the call (and the microphone) as soon as the screen opens. Off by
  /// default: opening the screen from Home never starts the microphone; the
  /// person taps the call button when they are ready.
  final bool autoStart;

  @override
  ConsumerState<LiveCallScreen> createState() => _LiveCallScreenState();
}

class _LiveCallScreenState extends ConsumerState<LiveCallScreen>
    with WidgetsBindingObserver {
  static const Duration _controlsHideDelay = Duration(seconds: 4);

  late final LiveCallController _controller = ref.read(
    liveCallControllerProvider,
  );
  bool _typing = false;
  bool _controlsVisible = true;
  bool _userWokeControls = false;
  bool _sheetOpen = false;
  bool _wasInCall = false;
  bool _wasActive = false;
  Timer? _controlsTimer;
  VoiceContinuityOffer? _resumeOffer;

  bool get _inCall => _controller.isActive || _controller.isConnecting;

  bool get _isTalking =>
      _controller.activity == LiveCallActivity.hearing ||
      _controller.activity == LiveCallActivity.speaking;

  bool get _keepControlsVisible {
    if (!_inCall || _typing || _sheetOpen) return true;
    if (!mounted) return false;
    return MediaQuery.viewInsetsOf(context).bottom > 0 ||
        MediaQuery.accessibleNavigationOf(context);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _wasInCall = _inCall;
    _wasActive = _controller.isActive;
    _controller.addListener(_onControllerChanged);
    final continuity = ref.read(voiceContinuitySettingsProvider);
    if (widget.autoStart &&
        !continuity.enabled &&
        !_controller.isActive &&
        !_controller.isConnecting) {
      scheduleMicrotask(() {
        if (mounted && !_controller.isActive && !_controller.isConnecting) {
          unawaited(_startCall());
        }
      });
    }
    // Starting continuity lookup from a post-frame callback keeps provider
    // refreshes out of build while non-continuity calls start right away.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_inCall) {
        if (_isTalking && !_userWokeControls && !_keepControlsVisible) {
          if (_controlsVisible) setState(() => _controlsVisible = false);
        } else {
          _scheduleControlsHide();
        }
      }
      if (continuity.enabled) {
        unawaited(_prepareContinuityOrAutoStart(continuity));
      }
    });
  }

  void _onControllerChanged() {
    final inCall = _inCall;
    final active = _controller.isActive;
    final enteredCall = inCall && !_wasInCall;
    final becameActive = active && !_wasActive;
    final leftCall = !inCall && _wasInCall;
    final talking = _isTalking;
    _wasInCall = inCall;
    _wasActive = active;
    if (enteredCall) {
      _userWokeControls = false;
      if (!_controller.supportsTypedMessages) _typing = false;
      if (talking && !_keepControlsVisible) {
        _controlsTimer?.cancel();
        _controlsVisible = false;
      } else {
        _controlsVisible = true;
        _scheduleControlsHide();
      }
      if (mounted) setState(() {});
    } else if (becameActive) {
      if (!_controller.supportsTypedMessages) _typing = false;
      if (talking && !_userWokeControls && !_keepControlsVisible) {
        _controlsTimer?.cancel();
        if (_controlsVisible) {
          _controlsVisible = false;
          if (mounted) setState(() {});
        }
      } else if (!(_controlsTimer?.isActive ?? false)) {
        _scheduleControlsHide();
      }
    } else if (leftCall) {
      _controlsTimer?.cancel();
      _userWokeControls = false;
      _typing = false;
      if (!_controlsVisible) {
        _controlsVisible = true;
        if (mounted) setState(() {});
      }
    } else if (inCall &&
        talking &&
        _controlsVisible &&
        !_userWokeControls &&
        !_keepControlsVisible) {
      _controlsTimer?.cancel();
      _controlsVisible = false;
      if (mounted) setState(() {});
    }
  }

  void _scheduleControlsHide() {
    _controlsTimer?.cancel();
    if (_keepControlsVisible) return;
    _controlsTimer = Timer(_controlsHideDelay, () {
      if (!mounted || _keepControlsVisible) return;
      _userWokeControls = false;
      setState(() => _controlsVisible = false);
    });
  }

  void _revealOrResetControls() {
    if (!_inCall) return;
    _userWokeControls = true;
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    _scheduleControlsHide();
  }

  void _toggleTyping() {
    if (!_controller.supportsTypedMessages) return;
    setState(() {
      _typing = !_typing;
      _controlsVisible = true;
      _userWokeControls = true;
    });
    _scheduleControlsHide();
  }

  Future<void> _prepareContinuityOrAutoStart(
    VoiceContinuitySettings continuity,
  ) async {
    await continuity.refreshOffer();
    if (!mounted || !widget.autoStart) return;
    if (continuity.offer == null &&
        !continuity.loadFailed &&
        !_controller.isActive &&
        !_controller.isConnecting) {
      await _startCall();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // MediaQuery updates (viewInsets closing, accessibleNavigation toggling)
    // arrive via dependencies rather than guaranteed post-layout metrics hooks.
    _syncControlsForEnvironment(notify: false);
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!_inCall) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncControlsForEnvironment();
    });
  }

  void _syncControlsForEnvironment({bool notify = true}) {
    if (!mounted || !_inCall) return;
    if (_keepControlsVisible) {
      _controlsTimer?.cancel();
      if (!_controlsVisible) {
        if (notify) {
          setState(() => _controlsVisible = true);
        } else {
          _controlsVisible = true;
        }
      }
      return;
    }
    if (_isTalking && !_userWokeControls) {
      _controlsTimer?.cancel();
      if (_controlsVisible) {
        if (notify) {
          setState(() => _controlsVisible = false);
        } else {
          _controlsVisible = false;
        }
      }
    } else if (_controlsVisible && !(_controlsTimer?.isActive ?? false)) {
      _scheduleControlsHide();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Backgrounding (or the app being hidden) ends the call: the microphone and
    // the provider session must not stay open off-screen. `inactive` is
    // deliberately ignored because a permission dialog or the notification
    // shade reports it.
    if (state != AppLifecycleState.paused &&
        state != AppLifecycleState.hidden) {
      return;
    }
    if (!_controller.isActive && !_controller.isConnecting) return;
    unawaited(
      _controller.end(
        status: LiveCallStatus.disconnected,
        message: _backgroundCopy,
      ),
    );
  }

  @override
  void dispose() {
    _controlsTimer?.cancel();
    _controller.removeListener(_onControllerChanged);
    WidgetsBinding.instance.removeObserver(this);
    // Every exit path funnels through here: stop capture, stop playback, close
    // the session.
    unawaited(_controller.end());
    super.dispose();
  }

  Future<void> _mute() {
    _revealOrResetControls();
    return _controller.setMuted(!_controller.muted);
  }

  Future<void> _end() async {
    _controlsTimer?.cancel();
    final api = ref.read(workerApiProvider);
    final settings = ref.read(voiceContinuitySettingsProvider);
    final save = api != null && settings.enabled
        ? _controller
              .saveLastExchange(api)
              .then((_) => true, onError: (Object _) => false)
        : Future.value(true);
    await _controller.end();
    if (!await save && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not save this voice conversation.'),
        ),
      );
    }
    if (mounted) Navigator.of(context).maybePop();
  }

  Future<void> _pickRoute() async {
    _sheetOpen = true;
    _userWokeControls = true;
    _controlsTimer?.cancel();
    try {
      final chosen = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        builder: (context) => _RoutePicker(
          current: _controller.outputRoute,
          preference: _controller.routePreference,
          available: _controller.availableRoutes,
        ),
      );
      if (chosen != null) await _controller.selectRoute(chosen);
    } finally {
      _sheetOpen = false;
      if (mounted) _scheduleControlsHide();
    }
  }

  /// The call takes the app's one audio focus first: a reply being read aloud
  /// or a voice preview stops before the microphone and the call start.
  ///
  /// No offer means a fresh call. The resume id is read by the transport when
  /// it creates this session only, so a later fresh call never inherits it.
  Future<void> _startCall({VoiceContinuityOffer? resume}) async {
    _resumeOffer = resume;
    ref.read(liveCallResumeIdProvider.notifier).state = resume?.id;
    unawaited(ref.read(audioFocusProvider).claim('live-call', () async {}));
    if (!mounted) return;
    await _controller.start();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final lines = _controller.visibleLines;
        final crisis = _controller.crisisGuidance;
        final live = _controller.isActive;
        final connecting = _controller.isConnecting;
        final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
        final lastLine = lines.isEmpty ? null : lines.last;
        // Real words are shown once, in the transcript row where they belong
        // (including a late line inserted before a reply). While local speech
        // is confirmed and we are waiting for the first words, that same row
        // shows "Hearing you…" and swaps in place as soon as words arrive.
        final liveLine = _controller.liveCaptionLine;
        final liveWords = liveLine?.text.trim() ?? '';
        final waitingForWords =
            _controller.waitingForFirstWords && liveWords.isEmpty;
        if (waitingForWords) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _controller.noteHearingShown();
          });
        } else if (liveWords.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _controller.noteCaptionShown();
          });
        }
        if (lastLine != null &&
            !lastLine.fromUser &&
            lastLine.text.trim().isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _controller.noteModelTextShown();
          });
        }
        final continuity = ref.watch(voiceContinuitySettingsProvider);
        final startingDirectly =
            widget.autoStart &&
            _controller.status == LiveCallStatus.idle &&
            (!continuity.enabled ||
                (continuity.offer == null && !continuity.loadFailed));
        final inCall = live || connecting || startingDirectly;
        final canType = live && _controller.supportsTypedMessages;
        final showComposer = canType && (_typing || keyboardOpen);
        final chromeVisible =
            !inCall ||
            _controlsVisible ||
            showComposer ||
            keyboardOpen ||
            _sheetOpen ||
            MediaQuery.accessibleNavigationOf(context);
        final colors = Theme.of(context).colorScheme;
        final controls = _Controls(
          idle: _controller.status == LiveCallStatus.idle,
          live: live,
          connecting: connecting || startingDirectly,
          muted: _controller.muted,
          route: live ? _controller.outputRoute : null,
          inputRoute: _controller.inputRoute,
          typing: showComposer,
          canType: canType,
          echoLimited: _controller.echoLimited,
          hapticsAvailable: _controller.hapticsAvailable,
          hapticsEnabled: _controller.hapticsEnabled,
          onRoute: _pickRoute,
          onMute: () => unawaited(_mute()),
          onEnd: _end,
          onToggleTyping: _toggleTyping,
          onToggleHaptics: () {
            _revealOrResetControls();
            unawaited(
              _controller.setHapticsEnabled(!_controller.hapticsEnabled),
            );
          },
          onRetry: () => unawaited(_startCall(resume: _resumeOffer)),
        );
        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: _revealOrResetControls,
          child: Scaffold(
            backgroundColor: colors.surface,
            appBar: AppBar(
              backgroundColor: Colors.transparent,
              surfaceTintColor: Colors.transparent,
              scrolledUnderElevation: 0,
              // No visible title: the status live region names the screen.
              title: Semantics(
                header: true,
                label: 'Live call',
                child: SizedBox.shrink(),
              ),
              // Standard back navigation outside a call (system back works
              // too); during a call the same corner ends it and auto-hides
              // with the rest of the buttons.
              leading: inCall
                  ? _AutoHideChrome(
                      visible: chromeVisible,
                      hiddenOffset: const Offset(0, -0.16),
                      child: PressScale(
                        child: IconButton(
                          key: const Key('live-call-close'),
                          icon: const Icon(Icons.close),
                          tooltip: 'End call',
                          onPressed: _end,
                        ),
                      ),
                    )
                  : BackButton(
                      key: const Key('live-call-back'),
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
            ),
            body: SafeArea(
              top: false,
              child: Column(
                children: [
                  Expanded(
                    flex: keyboardOpen ? 2 : 3,
                    child: _CallStatus(
                      status: _controller.status,
                      activity: _controller.activity,
                      micLevel: _controller.micLevel,
                      audible: _controller.audibleSpeaking,
                      replyQueued:
                          _controller.isWaitingForReply && _controller.speaking,
                      muted: _controller.muted,
                      notice: _controller.notice,
                      pausedReply: _controller.pausedReply,
                      route: live ? _controller.outputRoute : null,
                    ),
                  ),
                  if (_showTranscript(
                    live: live,
                    connecting: connecting,
                    lines: lines.length,
                    hasCrisis: crisis != null,
                  ))
                    Expanded(
                      flex: keyboardOpen ? 4 : 6,
                      child: _Transcript(
                        lines: lines,
                        crisisGuidance: crisis,
                        liveLine: _controller.liveCaptionLine,
                        waitingForWords: waitingForWords,
                      ),
                    ),
                  RevealTransition(
                    visible: _controller.message != null,
                    child: _controller.message != null
                        ? _QuietLine(
                            key: const Key('live-call-message-line'),
                            icon: _controller.status == LiveCallStatus.failed
                                ? Icons.error_outline
                                : Icons.info_outline,
                            error: _controller.status == LiveCallStatus.failed,
                            child: Text(
                              _controller.message!,
                              key: const Key('live-call-message'),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                  RevealTransition(
                    visible: live && _controller.routeProblem,
                    child: live && _controller.routeProblem
                        ? _RouteProblemLine(
                            key: const Key('route-problem-line'),
                            route: _controller.outputRoute,
                            headsetAvailable:
                                _controller.availableRoutes.contains(
                                  'bluetooth',
                                ) ||
                                _controller.availableRoutes.contains('headset'),
                            onUseSpeaker: () =>
                                unawaited(_controller.useSpeaker()),
                            onRetry: () => unawaited(_controller.retryRoute()),
                            onUseHeadset: () => unawaited(
                              _controller.selectRoute(
                                _controller.availableRoutes.contains(
                                      'bluetooth',
                                    )
                                    ? 'bluetooth'
                                    : 'headset',
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                  RevealTransition(
                    visible: live && _controller.replyStalled,
                    child: live && _controller.replyStalled
                        ? _StallLine(
                            key: const Key('stall-line'),
                            onAskAgain: _controller.dismissStall,
                            onReconnect: () =>
                                unawaited(_controller.reconnect()),
                          )
                        : const SizedBox.shrink(),
                  ),
                  RevealTransition(
                    visible: live && _controller.headsetAvailableWhileOnSpeaker,
                    child: live && _controller.headsetAvailableWhileOnSpeaker
                        ? _HeadsetOffer(
                            key: const Key('headset-offer'),
                            bluetooth: _controller.availableRoutes.contains(
                              'bluetooth',
                            ),
                            onSwitch: () => unawaited(
                              _controller.selectRoute(
                                _controller.availableRoutes.contains(
                                      'bluetooth',
                                    )
                                    ? 'bluetooth'
                                    : 'headset',
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                  if (!inCall)
                    _ContinuityChoice(
                      settings: continuity,
                      onContinue: (offer) =>
                          unawaited(_startCall(resume: offer)),
                      onStartNew: () => unawaited(_startCall()),
                      onRetryLoad: () => unawaited(continuity.refreshOffer()),
                    ),
                  if (!inCall &&
                      crisis == null &&
                      ref.watch(liveCallTransportModeProvider) == 'server')
                    Consumer(
                      builder: (context, ref, _) {
                        final typedMode = ref.watch(liveCallTypedModeProvider);
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: FilterChip(
                            key: const Key('live-call-typed-mode'),
                            label: const Text('Type messages'),
                            tooltip:
                                'Use a direct session so you can type during this call',
                            selected: typedMode,
                            onSelected: (value) => ref
                                .read(liveCallTypedModeProvider.notifier)
                                .state = value,
                            avatar:
                                const Icon(Icons.keyboard_rounded, size: 18),
                          ),
                        );
                      },
                    ),
                  AnimatedSwitcher(
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : CompanionTheme.transition,
                    transitionBuilder: (child, anim) =>
                        softSwitcherTransition(child, anim),
                    child: inCall
                        ? _AutoHideChrome(
                            key: const ValueKey('in-call-chrome'),
                            visible: chromeVisible,
                            hiddenOffset: const Offset(0, 0.14),
                            child: controls,
                          )
                        : KeyedSubtree(
                            key: const ValueKey('idle-chrome'),
                            child: controls,
                          ),
                  ),
                  RevealTransition(
                    visible: showComposer,
                    beginOffset: const Offset(0, 0.12),
                    child: showComposer
                        ? _Composer(
                            key: const ValueKey('call-composer'),
                            muted: _controller.muted,
                            onSend: _controller.sendTypedMessage,
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Fades call controls out smoothly and blocks accidental taps while hidden.
class _AutoHideChrome extends StatelessWidget {
  const _AutoHideChrome({
    required this.visible,
    required this.child,
    this.hiddenOffset = Offset.zero,
    super.key,
  });

  final bool visible;
  final Widget child;
  final Offset hiddenOffset;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final duration = reduceMotion ? Duration.zero : CompanionTheme.transition;
    return IgnorePointer(
      ignoring: !visible,
      child: ExcludeSemantics(
        excluding: !visible,
        child: AnimatedSlide(
          offset: visible || reduceMotion ? Offset.zero : hiddenOffset,
          duration: duration,
          curve: Curves.easeOutCubic,
          child: AnimatedScale(
            scale: visible || reduceMotion ? 1.0 : 0.94,
            duration: duration,
            curve: Curves.easeOutCubic,
            child: AnimatedOpacity(
              opacity: visible ? 1 : 0,
              duration: duration,
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

const _backgroundCopy =
    'The call ended because the app went to the '
    'background. Start a new call to continue.';

/// The transcript panel only earns its space while there is something to read
/// or a live call that will produce lines.
bool _showTranscript({
  required bool live,
  required bool connecting,
  required int lines,
  required bool hasCrisis,
}) => live || connecting || lines > 0 || hasCrisis;

/// Before a call starts, the saved conversation is an explicit choice, never
/// the default. A fresh call is always one tap away, including when loading the
/// saved context failed.
class _ContinuityChoice extends StatelessWidget {
  const _ContinuityChoice({
    required this.settings,
    required this.onContinue,
    required this.onStartNew,
    required this.onRetryLoad,
  });

  final VoiceContinuitySettings settings;
  final ValueChanged<VoiceContinuityOffer> onContinue;
  final VoidCallback onStartNew;
  final VoidCallback onRetryLoad;

  @override
  Widget build(BuildContext context) {
    final offer = settings.offer;
    if (!settings.enabled || (!settings.loadFailed && offer == null)) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      key: const Key('live-call-continuity'),
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 10),
      child: Column(
        children: [
          if (settings.loadFailed)
            Text(
              'Could not load your saved voice conversation.',
              key: const Key('live-call-continuity-error'),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: colors.error),
            )
          else
            Column(
              children: [
                Text(
                  'Continue the last voice conversation, or start fresh with no '
                  'earlier voice context.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                if (offer?.updatedAt case final updatedAt?)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'Last voice call · ${formatTimestampSummary(updatedAt, use24Hour: MediaQuery.alwaysUse24HourFormatOf(context))}',
                      key: const Key('live-call-continuity-time'),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          const SizedBox(height: 8),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              if (settings.loadFailed)
                TextButton(
                  key: const Key('live-call-continuity-retry'),
                  onPressed: settings.busy ? null : onRetryLoad,
                  child: const Text('Retry'),
                ),
              if (offer != null)
                FilledButton.tonal(
                  key: const Key('live-call-continue-saved'),
                  onPressed: settings.busy ? null : () => onContinue(offer),
                  child: const Text('Continue last conversation'),
                ),
              TextButton(
                key: const Key('live-call-start-fresh'),
                onPressed: settings.busy ? null : onStartNew,
                child: const Text('Start a new call'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Short, plain-language state for the status header and screen readers.
class _StatusCopy {
  const _StatusCopy(this.label, this.detail);

  final String label;
  final String detail;
}

/// How long a reply has been awaited, for honest waiting copy. Connection
/// language is reserved for a connection that actually failed.
enum _Wait { short, long, veryLong }

_StatusCopy _copyFor({
  required LiveCallStatus status,
  required LiveCallActivity activity,
  required bool muted,
  bool replyQueued = false,
  _Wait wait = _Wait.short,
}) => switch (status) {
  LiveCallStatus.idle => const _StatusCopy('Ready', 'Tap Start call to talk.'),
  LiveCallStatus.connecting => const _StatusCopy(
    'Connecting',
    'Setting up a secure voice session…',
  ),
  LiveCallStatus.reconnecting => const _StatusCopy(
    'Reconnecting',
    'Trying to restore the live call.',
  ),
  LiveCallStatus.active => switch (activity) {
    LiveCallActivity.hearing => const _StatusCopy(
      'Hearing you',
      'Go ahead. I’m listening.',
    ),
    LiveCallActivity.thinking => _StatusCopy('Thinking', switch (wait) {
      _ when replyQueued => 'Your reply is on its way.',
      _Wait.short => 'One moment while I put that together.',
      _Wait.long => 'Still working on your reply.',
      _Wait.veryLong =>
        'This is taking longer than usual. Keep waiting, or ask again.',
    }),
    LiveCallActivity.speaking => const _StatusCopy(
      'Speaking',
      'The companion is answering out loud.',
    ),
    LiveCallActivity.paused => const _StatusCopy(
      'Paused',
      'Say “continue” to pick up, or ask something new.',
    ),
    _ => const _StatusCopy(
      'Listening',
      'Speak normally. Say “stop” any time to pause.',
    ),
  },
  LiveCallStatus.muted => const _StatusCopy(
    'Muted',
    'Microphone is off. Tap Unmute when you want to speak.',
  ),
  LiveCallStatus.disconnected => const _StatusCopy(
    'Disconnected',
    'Start a new call when you are ready.',
  ),
  LiveCallStatus.ended => const _StatusCopy(
    'Call ended',
    'Start a new call when you are ready.',
  ),
  LiveCallStatus.failed => const _StatusCopy(
    "Call couldn't start",
    'Read the message below, then try again.',
  ),
};

/// Which real call state the central visual is showing. Each one is bound to
/// something actually happening, so the visual never suggests the companion
/// heard or said something it did not:
/// - `pulse` — a session is being negotiated.
/// - `breathe` — the microphone is live and the call is steady.
/// - `wave` — local microphone activity (the person is talking now).
/// - `shimmer` — waiting for a reply, including audio queued but not yet heard.
/// - `glow` — the device is audibly playing the reply.
/// - `rest` — paused after a spoken "stop".
/// Everything else — muted, ended, disconnected, failed — is still.
enum _OrbMotion { pulse, breathe, wave, shimmer, glow, rest }

_OrbMotion? _motionFor({
  required LiveCallStatus status,
  required LiveCallActivity activity,
  required bool audible,
}) => switch (status) {
  LiveCallStatus.connecting || LiveCallStatus.reconnecting => _OrbMotion.pulse,
  LiveCallStatus.active => switch (activity) {
    LiveCallActivity.speaking when audible => _OrbMotion.glow,
    LiveCallActivity.speaking => _OrbMotion.shimmer,
    LiveCallActivity.hearing => _OrbMotion.wave,
    LiveCallActivity.thinking => _OrbMotion.shimmer,
    LiveCallActivity.paused => _OrbMotion.rest,
    _ => _OrbMotion.breathe,
  },
  _ => null,
};

/// The orb, and under it only the person's own live words. The state is not
/// written on screen; it is the spoken label of this live region.
class _CallStatus extends StatefulWidget {
  const _CallStatus({
    required this.status,
    required this.activity,
    required this.micLevel,
    required this.audible,
    required this.muted,
    required this.notice,
    this.replyQueued = false,
    this.pausedReply,
    this.route,
  });

  final LiveCallStatus status;
  final LiveCallActivity activity;
  final ValueNotifier<double> micLevel;
  final bool audible;
  final bool replyQueued;
  final bool muted;
  final String? notice;
  final String? pausedReply;
  final String? route;

  @override
  State<_CallStatus> createState() => _CallStatusState();
}

class _CallStatusState extends State<_CallStatus> {
  Timer? _waitTimer;
  _Wait _wait = _Wait.short;

  @override
  void initState() {
    super.initState();
    _checkWait();
  }

  @override
  void didUpdateWidget(_CallStatus oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.activity != oldWidget.activity) _checkWait();
  }

  void _checkWait() {
    _waitTimer?.cancel();
    _wait = _Wait.short;
    if (widget.activity != LiveCallActivity.thinking) return;
    _waitTimer = Timer(const Duration(milliseconds: 3500), () {
      if (!mounted || widget.activity != LiveCallActivity.thinking) return;
      setState(() => _wait = _Wait.long);
      _waitTimer = Timer(const Duration(milliseconds: 8500), () {
        if (!mounted || widget.activity != LiveCallActivity.thinking) return;
        setState(() => _wait = _Wait.veryLong);
      });
    });
  }

  @override
  void dispose() {
    _waitTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final copy = _copyFor(
      status: widget.status,
      activity: widget.activity,
      muted: widget.muted,
      replyQueued: widget.replyQueued,
      wait: _wait,
    );
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final routeLabel = _routeLabel(widget.route);
    final paused = widget.activity == LiveCallActivity.paused;
    final label =
        'Call status: ${copy.label}. ${copy.detail}'
        '${widget.notice == null ? '' : ' ${widget.notice}'}'
        '${paused && widget.pausedReply != null ? ' Paused after: ${widget.pausedReply}' : ''}'
        '${routeLabel == null ? '' : ' Audio: $routeLabel.'}';

    return Semantics(
      key: const Key('live-call-status'),
      container: true,
      liveRegion: true,
      label: label,
      excludeSemantics: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Compact reactive visual so the live caption, transcript, and
          // controls keep comfortable room on small screens and with keyboard.
          final orb = math.max(
            32.0,
            math.min(
              104.0,
              math.min(
                constraints.maxWidth * 0.28,
                constraints.maxHeight / 1.45,
              ),
            ),
          );
          return Center(
            child: KeyedSubtree(
              key: const Key('live-call-orb'),
              child: _CallOrb(
                status: widget.status,
                activity: widget.activity,
                micLevel: widget.micLevel,
                audible: widget.audible,
                size: orb,
                reduceMotion: reduceMotion,
              ),
            ),
          );
        },
      ),
    );
  }
}

String? _routeLabel(String? route) => switch (route) {
  'bluetooth' => 'Bluetooth headset',
  'headset' => 'Headset',
  'speaker' => 'Phone speaker',
  'earpiece' => 'Phone earpiece',
  _ => null,
};

/// Where the call is heard. Bluetooth gets the accent so a person can tell at
/// a glance that their headset carries the call.
String _tail(String text, int max) =>
    text.length <= max ? text : '…${text.substring(text.length - max)}';

/// "Mic: phone" when audio plays on a headset but capture stayed on the phone
/// (or the reverse), so a half-moved call is visible.
String? _micMismatch(String output, String input) {
  if (input == 'unknown') return null;
  final micOnPhone = input == 'phone' || input == 'speaker';
  final outputOnPhone = output == 'speaker' || output == 'earpiece';
  if (micOnPhone == outputOnPhone) return null;
  return micOnPhone ? 'Mic: phone' : 'Mic: headset';
}

/// Audio output choices the platform offers right now, with the confirmed
/// route checked. Choosing the phone speaker is kept until changed here.
class _RoutePicker extends StatelessWidget {
  const _RoutePicker({
    required this.current,
    required this.preference,
    required this.available,
  });

  final String current;
  final String preference;
  final List<String> available;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final options = <String>[
      for (final route in const ['bluetooth', 'headset', 'speaker'])
        if (available.contains(route) || route == 'speaker' || route == current)
          route,
    ];
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text('Audio output', style: theme.textTheme.titleMedium),
            ),
            for (final route in options)
              ListTile(
                key: Key('live-call-route-option-$route'),
                leading: Icon(switch (route) {
                  'bluetooth' => Icons.bluetooth_audio,
                  'headset' => Icons.headset,
                  _ => Icons.volume_up,
                }),
                title: Text(_routeLabel(route) ?? route),
                trailing: route == current
                    ? Icon(Icons.check, color: theme.colorScheme.primary)
                    : null,
                onTap: () => Navigator.of(context).pop(route),
              ),
            if (preference != 'auto')
              ListTile(
                key: const Key('live-call-route-option-auto'),
                leading: const Icon(Icons.auto_mode),
                title: const Text('Automatic'),
                subtitle: const Text('Use a headset whenever one connects'),
                onTap: () => Navigator.of(context).pop('auto'),
              ),
          ],
        ),
      ),
    );
  }
}

/// The one animated centerpiece.
///
/// A single ticker drives a painter; every visual quantity (energy, scale,
/// colour, ring presence) *eases toward* the target for the current state each
/// frame instead of jumping, so Listening → Hearing you → Thinking → Speaking
/// reads as one continuous object. Hearing you follows the local microphone
/// level; Speaking only animates once the device reports audible playback.
/// Under reduced motion nothing ticks: the orb is drawn once per state.
class _CallOrb extends StatefulWidget {
  const _CallOrb({
    required this.status,
    required this.activity,
    required this.micLevel,
    required this.audible,
    required this.size,
    required this.reduceMotion,
  });

  final LiveCallStatus status;
  final LiveCallActivity activity;
  final ValueNotifier<double> micLevel;
  final bool audible;
  final double size;
  final bool reduceMotion;

  @override
  State<_CallOrb> createState() => _CallOrbState();
}

/// Targets for one state. The painter eases toward these.
class _OrbTarget {
  const _OrbTarget({
    required this.energy,
    required this.core,
    required this.accent,
    required this.halo,
    this.ripple = 0,
    this.orbit = 0,
    this.spin = 0,
    this.voice = 0,
    this.dim = 0,
  });

  final double energy;
  final Color core;
  final Color accent;
  final Color halo;
  final double ripple;
  final double orbit;
  final double spin;
  final double voice;
  final double dim;
}

class _OrbFrame {
  _OrbFrame(_OrbTarget t)
    : energy = t.energy,
      core = t.core,
      accent = t.accent,
      halo = t.halo,
      ripple = t.ripple,
      orbit = t.orbit,
      spin = t.spin,
      voice = t.voice,
      dim = t.dim;

  double energy;
  Color core;
  Color accent;
  Color halo;
  double ripple;
  double orbit;
  double spin;
  double voice;
  double dim;
  double level = 0;
  double seconds = 0;

  void approach(_OrbTarget t, double k, double micLevel) {
    double ease(double from, double to) => from + (to - from) * k;
    energy = ease(energy, t.energy);
    ripple = ease(ripple, t.ripple);
    orbit = ease(orbit, t.orbit);
    spin = ease(spin, t.spin);
    voice = ease(voice, t.voice);
    dim = ease(dim, t.dim);
    core = Color.lerp(core, t.core, k)!;
    accent = Color.lerp(accent, t.accent, k)!;
    halo = Color.lerp(halo, t.halo, k)!;
    // The voice response is quick on the way up and gentle on the way down.
    final target = micLevel * t.voice;
    level += (target - level) * (target > level ? 0.45 : 0.12);
  }

  void snap(_OrbTarget t, double micLevel) {
    energy = t.energy;
    core = t.core;
    accent = t.accent;
    halo = t.halo;
    ripple = t.ripple;
    orbit = t.orbit;
    spin = t.spin;
    voice = t.voice;
    dim = t.dim;
    level = micLevel * t.voice;
  }
}

class _CallOrbState extends State<_CallOrb>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_onTick);
  _OrbFrame? _frame;
  Duration _last = Duration.zero;
  final ValueNotifier<int> _repaint = ValueNotifier<int>(0);

  _OrbMotion? get _motion => _motionFor(
    status: widget.status,
    activity: widget.activity,
    audible: widget.audible,
  );

  @override
  void didUpdateWidget(_CallOrb oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTicker();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTicker();
  }

  /// The ticker runs only while the call is in a live state and motion is
  /// allowed; a finished call or reduced motion leaves nothing ticking.
  void _syncTicker() {
    final animate = !widget.reduceMotion && _motion != null;
    if (animate && !_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    } else if (!animate && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _onTick(Duration elapsed) {
    final frame = _frame;
    if (frame == null) return;
    final dt = _last == Duration.zero
        ? 1 / 60
        : ((elapsed - _last).inMicroseconds / 1e6).clamp(0.0, 0.1);
    _last = elapsed;
    frame.seconds += dt;
    // Critically damped feel: ~250 ms to settle between states.
    final k = 1 - math.exp(-dt * 9);
    frame.approach(
      _target(Theme.of(context).colorScheme),
      k,
      widget.micLevel.value,
    );
    _repaint.value++;
  }

  _OrbTarget _target(ColorScheme colors) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    // Mostly white core, soft green glow, and a whisper of cool blue mist.
    const whiteCore = Color(0xFFFCFEFD);
    final softWhite = isDark ? const Color(0xFFEAF4EE) : whiteCore;
    final softGreen = isDark
        ? const Color(0xFF7FC8A0)
        : const Color(0xFF8FD3AE);
    final deepGreen = isDark
        ? const Color(0xFF4F9F77)
        : const Color(0xFF3A7E5E);
    final minimalBlue = isDark
        ? const Color(0xFFBBDCEB)
        : const Color(0xFFD6ECF7);
    return switch ((widget.status, _motion)) {
      (LiveCallStatus.failed, _) => _OrbTarget(
        energy: 0,
        core: isDark ? colors.surfaceContainerHigh : softWhite,
        accent: colors.error,
        halo: colors.error,
        dim: 0.65,
      ),
      (LiveCallStatus.muted, _) => _OrbTarget(
        energy: 0.04,
        core: isDark ? colors.surfaceContainerHighest : const Color(0xFFF0F2F0),
        accent: colors.outline,
        halo: colors.outline,
        dim: 0.55,
      ),
      (_, _OrbMotion.pulse) => _OrbTarget(
        energy: 0.32,
        core: softWhite,
        accent: minimalBlue,
        halo: softGreen,
        spin: 1,
      ),
      (_, _OrbMotion.wave) => _OrbTarget(
        energy: 0.58,
        core: whiteCore,
        accent: softGreen,
        halo: deepGreen,
        voice: 1,
      ),
      (_, _OrbMotion.shimmer) => _OrbTarget(
        energy: 0.42,
        core: softWhite,
        accent: minimalBlue,
        halo: softGreen,
        orbit: 1,
      ),
      (_, _OrbMotion.glow) => _OrbTarget(
        energy: 0.85,
        core: whiteCore,
        accent: softGreen,
        halo: softGreen,
        ripple: 1,
      ),
      (_, _OrbMotion.rest) => _OrbTarget(
        energy: 0.08,
        core: softWhite,
        accent: softGreen.withValues(alpha: 0.5),
        halo: softGreen,
        dim: 0.35,
      ),
      (_, _OrbMotion.breathe) => _OrbTarget(
        energy: 0.18,
        core: softWhite,
        accent: softGreen,
        halo: softGreen,
      ),
      _ => _OrbTarget(
        energy: 0,
        core: colors.surfaceContainerHighest,
        accent: colors.outlineVariant,
        halo: colors.outlineVariant,
        dim: 0.5,
      ),
    };
  }

  @override
  void dispose() {
    _ticker.dispose();
    _repaint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final target = _target(colors);
    final frame = _frame ??= _OrbFrame(target);
    if (widget.reduceMotion || !_ticker.isActive) {
      // No motion: show the state exactly, once.
      frame.snap(target, widget.reduceMotion ? 0.35 : 0);
    }
    final motion = _motion;
    final side = widget.size * 1.38;
    // Decorative: the status region around it carries the spoken label.
    // Do not clip to the layout box so the outer green glow and ripples fade
    // naturally without hitting a rectangular edge.
    return SizedBox(
      key: const Key('live-call-orb-visual'),
      width: side,
      height: side,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // Zero-size markers so tests can assert which actual call state the
          // visual is showing. Each is tied to a real signal.
          if (motion case final m?)
            SizedBox(
              key: Key(switch (m) {
                _OrbMotion.glow => 'live-call-orb-glow',
                _OrbMotion.wave => 'live-call-orb-hearing',
                _OrbMotion.shimmer => 'live-call-orb-thinking',
                _OrbMotion.breathe => 'live-call-orb-listening',
                _OrbMotion.pulse => 'live-call-orb-connecting',
                _OrbMotion.rest => 'live-call-orb-paused',
              }),
              width: 0,
              height: 0,
            ),
          Positioned.fill(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _OrbPainter(
                  frame: frame,
                  repaint: _repaint,
                  still: widget.reduceMotion,
                ),
              ),
            ),
          ),
          // Only states where the orb alone would be ambiguous get a mark.
          if (widget.status == LiveCallStatus.muted ||
              widget.status == LiveCallStatus.failed)
            Icon(
              widget.status == LiveCallStatus.muted
                  ? Icons.mic_off_rounded
                  : Icons.priority_high_rounded,
              size: widget.size * 0.28,
              color: widget.status == LiveCallStatus.failed
                  ? colors.error
                  : colors.onSurfaceVariant,
            ),
        ],
      ),
    );
  }
}

/// A living thing rather than a sphere: a soft membrane whose edge is never
/// quite still, with translucent inner layers drifting at their own pace, a
/// nucleus that breathes (and beats while the companion speaks) and a few
/// motes of light. Listening breathes slowly; Hearing you swells and ripples
/// with the voice; Thinking swirls and the gold motes orbit; Speaking beats
/// and sends soft waves outward; Paused curls up small and dim.
/// Pure function of [frame]; under reduced motion it is drawn once, still.
class _OrbPainter extends CustomPainter {
  _OrbPainter({
    required this.frame,
    required Listenable repaint,
    required this.still,
  }) : super(repaint: repaint);

  final _OrbFrame frame;
  final bool still;

  static const int _points = 120;

  /// Closed organic outline. Low harmonics, each drifting at its own speed,
  /// so the edge flows without ever repeating visibly.
  static Path _membrane(
    Offset center,
    double r,
    double t,
    double amp,
    double seed, {
    double swirl = 0,
  }) {
    final path = Path();
    final pts = <Offset>[];
    for (var i = 0; i < _points; i++) {
      final a = i / _points * 2 * math.pi;
      final d =
          1 +
          amp *
              (0.55 * math.sin(2 * a + t * 0.83 + seed) +
                  0.32 * math.sin(3 * a - t * 1.21 + seed * 1.7) +
                  0.18 * math.sin(5 * a + t * 1.9 + seed * 0.6) +
                  0.08 * math.sin(7 * a - t * 2.7 + seed * 2.3));
      final angle = a + swirl;
      pts.add(center + Offset(math.cos(angle), math.sin(angle)) * (r * d));
    }
    // Midpoint quadratic smoothing: no corners, at any amplitude.
    final first = Offset.lerp(pts.last, pts.first, 0.5)!;
    path.moveTo(first.dx, first.dy);
    for (var i = 0; i < pts.length; i++) {
      final p = pts[i];
      final next = pts[(i + 1) % pts.length];
      final mid = Offset.lerp(p, next, 0.5)!;
      path.quadraticBezierTo(p.dx, p.dy, mid.dx, mid.dy);
    }
    return path..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final f = frame;
    final center = size.center(Offset.zero);
    final t = still ? 0.0 : f.seconds;
    final base = size.shortestSide / 1.38 / 2;
    final dimAlpha = 1 - f.dim * 0.6;

    // Breath (slow), a heartbeat while audible speech plays, the voice.
    final breath = math.sin(t * 2 * math.pi / 4.4) * 0.022;
    final beatPhase = (t / 1.25) % 1.0;
    final beat =
        f.ripple *
        (math.exp(-math.pow((beatPhase - 0.08) / 0.05, 2)) * 0.05 +
            math.exp(-math.pow((beatPhase - 0.26) / 0.06, 2)) * 0.03);
    final voice = f.level * 0.15;
    final curl = f.dim * 0.06;
    final r = base * (0.90 + breath + beat + voice - curl);
    // How restless the edge is.
    final amp = still
        ? 0.018
        : 0.018 + f.energy * 0.028 + f.level * 0.12 + f.ripple * 0.018;
    final swirl = t * (0.05 + f.orbit * 0.55 + f.spin * 0.3);

    // 1. Soft green outer glow kept well within the visual box.
    final auraR = r * (1.14 + 0.10 * f.energy + voice * 0.6);
    canvas.drawPath(
      _membrane(center, auraR, t * 0.7, amp * 1.3, 4.1, swirl: -swirl),
      Paint()
        ..color = f.halo.withValues(alpha: (0.22 + 0.24 * f.energy) * dimAlpha)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * 0.24),
    );

    // 2. Speaking: soft light ripples leave the body while audio is audible.
    if (f.ripple > 0.02) {
      for (var i = 0; i < 2; i++) {
        final phase = ((t / 2.2) + i / 2) % 1.0;
        canvas.drawPath(
          _membrane(
            center,
            r * (1.02 + phase * 0.34),
            t + i,
            amp * (1 + phase),
            1.3 + i,
          ),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4 + (1 - phase) * 1.1
            ..color = f.halo.withValues(
              alpha: f.ripple * 0.34 * math.pow(1 - phase, 1.5) * dimAlpha,
            ),
        );
      }
    }

    // 3. Body: luminous mostly white core with a soft green edge tint.
    final body = _membrane(center, r, t, amp, 0, swirl: swirl);
    final bounds = Rect.fromCircle(center: center, radius: r * 1.2);
    canvas.drawPath(
      body,
      Paint()
        ..shader = ui.Gradient.radial(
          center + Offset(-r * 0.22, -r * 0.28),
          r * 1.35,
          [
            Colors.white.withValues(alpha: dimAlpha),
            f.core.withValues(alpha: dimAlpha),
            Color.lerp(f.core, f.halo, 0.35)!.withValues(alpha: dimAlpha),
          ],
          const [0, 0.62, 1],
        ),
    );

    canvas.save();
    canvas.clipPath(body);
    // 4. Inner shimmer layers: soft green and minimal blue mist drifting.
    for (var i = 0; i < 3; i++) {
      final angle = t * (0.21 + i * 0.13) * (i.isEven ? 1 : -1) + i * 2.1;
      final drift = r * (0.14 + 0.1 * f.energy + f.level * 0.20);
      final c = center + Offset(math.cos(angle), math.sin(angle * 1.3)) * drift;
      final layerR = r * (0.62 - i * 0.11);
      canvas.drawPath(
        _membrane(c, layerR, t * (1.2 + i * 0.3), amp * 2.0, 2.0 + i * 1.9),
        Paint()
          ..color = f.accent.withValues(alpha: (0.22 - i * 0.04) * dimAlpha)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, layerR * 0.35),
      );
    }
    // 5. Nucleus: bright white heart that breathes and beats with playback.
    final nucleusR = r * (0.36 + f.energy * 0.06 + beat * 2.0 + f.level * 0.18);
    canvas.drawCircle(
      center +
          Offset(math.sin(t * 0.6) * r * 0.04, math.cos(t * 0.5) * r * 0.04),
      nucleusR,
      Paint()
        ..shader = ui.Gradient.radial(
          center,
          nucleusR * 1.35,
          [
            Colors.white.withValues(alpha: (0.85 + 0.15 * f.energy) * dimAlpha),
            f.accent.withValues(alpha: 0.16 * dimAlpha),
            f.accent.withValues(alpha: 0),
          ],
          const [0, 0.5, 1],
        ),
    );
    // 6. Specular shimmer sweep when thinking/connecting or resting softly.
    final sheen =
        center +
        Offset(
          -r * (0.24 + math.sin(t * (0.9 + f.orbit * 1.4)) * 0.12),
          -r * 0.36,
        );
    canvas.drawOval(
      Rect.fromCenter(center: sheen, width: r * 0.85, height: r * 0.42),
      Paint()
        ..color = Colors.white.withValues(alpha: (0.35 + 0.25 * f.orbit) * dimAlpha)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * 0.12),
    );
    canvas.restore();

    // 7. Motes of light: soft white/green shimmer points.
    final motes = 7;
    final gather = math.max(f.orbit, f.spin);
    for (var i = 0; i < motes; i++) {
      final seed = i * 1.618;
      final speed = 0.12 + (i % 4) * 0.05 + gather * 0.9;
      final a = seed * 2.4 + t * speed * (i.isEven ? 1 : -1);
      final wobble = math.sin(t * (0.7 + i * 0.13) + seed) * 0.06;
      final dist = r * (0.76 + wobble + f.level * 0.32 + gather * 0.24);
      final p = center + Offset(math.cos(a), math.sin(a)) * dist;
      final twinkle = 0.5 + 0.5 * math.sin(t * (1.1 + i * 0.37) + seed * 3);
      final mr = r * (0.02 + 0.014 * twinkle) * (1 + gather * 0.35);
      final moteColor = Color.lerp(Colors.white, f.halo, 0.35 + gather * 0.3)!;
      canvas.drawCircle(
        p,
        mr * 2.4,
        Paint()
          ..color = moteColor.withValues(
            alpha:
                (0.14 + 0.14 * twinkle) * (0.4 + 0.6 * f.energy) * dimAlpha,
          )
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, mr * 1.4),
      );
      canvas.drawCircle(
        p,
        mr,
        Paint()
          ..color = moteColor.withValues(
            alpha: (0.4 + 0.45 * twinkle) * (0.35 + 0.65 * f.energy) * dimAlpha,
          ),
      );
    }
    // Crisp soft-green / white rim.
    canvas.drawPath(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..shader = ui.Gradient.linear(bounds.topLeft, bounds.bottomRight, [
          Colors.white.withValues(alpha: 0.7 * dimAlpha),
          f.halo.withValues(alpha: 0.45 * dimAlpha),
        ]),
    );
  }

  @override
  bool shouldRepaint(_OrbPainter oldDelegate) =>
      oldDelegate.frame != frame || oldDelegate.still != still;
}

/// Transcript with a bounded viewport.
///
/// Follows the newest words while the reader is at the bottom (including one
/// interim line growing in place). When they scroll back, their position is
/// kept and a small live caption plus "Jump to newest" stays pinned to the
/// bottom of the panel, so the current speaker and latest words never leave
/// the screen.
class _Transcript extends StatefulWidget {
  const _Transcript({
    required this.lines,
    required this.crisisGuidance,
    this.liveLine,
    this.waitingForWords = false,
  });

  final List<LiveCallLine> lines;
  final String? crisisGuidance;

  /// The line still being assembled. It may not be `lines.last` when a reply
  /// was appended before the person's late transcription.
  final LiveCallLine? liveLine;

  /// True after confirmed local speech while waiting for the first valid words.
  final bool waitingForWords;

  @override
  State<_Transcript> createState() => _TranscriptState();
}

class _TranscriptState extends State<_Transcript> {
  final ScrollController _scroll = ScrollController();
  bool _following = true;
  bool _hadCrisis = false;
  int _lastSignature = 0;
  double? _lockedViewportHeight;
  double? _lastViewportHeight;
  Timer? _selectionTimer;
  int? _selected;

  static const int _recentVisibleCount = 4;
  static const Duration _actionHideDelay = Duration(seconds: 4);
  static const double _bottomSlack = 48;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _hadCrisis = widget.crisisGuidance != null;
  }

  @override
  void dispose() {
    _selectionTimer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final slack = position.maxScrollExtent <= 0
        ? 0.0
        : math.min(_bottomSlack, position.maxScrollExtent * 0.4);
    final atBottom = position.maxScrollExtent - position.pixels <= slack;
    // Only a person's drag can stop following; a content change that briefly
    // leaves the view above the end must not.
    if (atBottom != _following &&
        (atBottom || position.userScrollDirection != ScrollDirection.idle)) {
      setState(() {
        _following = atBottom;
        _lockedViewportHeight = atBottom ? null : _lastViewportHeight;
      });
    }
  }

  int _signature() {
    final lines = widget.lines;
    var hash = Object.hash(lines.length, widget.waitingForWords, _selected);
    for (final line in lines) {
      hash = Object.hash(hash, line.text.length, line.interim);
    }
    return hash;
  }

  @override
  void didUpdateWidget(_Transcript oldWidget) {
    super.didUpdateWidget(oldWidget);
    final hasCrisis = widget.crisisGuidance != null;
    final crisisAppeared = hasCrisis && !_hadCrisis;
    _hadCrisis = hasCrisis;
    final signature = _signature();
    final changed = signature != _lastSignature;
    _lastSignature = signature;
    if (!crisisAppeared && !(changed && _following)) return;
    _scheduleJump(crisisAppeared: crisisAppeared);
  }

  void _scheduleJump({bool crisisAppeared = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      if (crisisAppeared) {
        // The crisis card is the most important thing on screen.
        _scroll.jumpTo(0);
        return;
      }
      if (!_following) return;
      // Jumps rather than animates, so no long motion is left running and
      // rapid interim updates never queue scroll animations.
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  void _jumpToNewest() {
    setState(() {
      _following = true;
      _lockedViewportHeight = null;
    });
    _scheduleJump();
    if (!_scroll.hasClients) return;
    _scroll.jumpTo(_scroll.position.maxScrollExtent);
  }

  void _toggleSelected(int lineId) {
    _selectionTimer?.cancel();
    if (_selected == lineId) {
      setState(() => _selected = null);
      return;
    }
    setState(() => _selected = lineId);
    _selectionTimer = Timer(_actionHideDelay, () {
      if (!mounted) return;
      setState(() => _selected = null);
    });
    _scheduleJump();
  }

  List<LiveCallLine> _recentTail(
    List<LiveCallLine> lines,
    bool showHearingRow,
  ) {
    final combined = <LiveCallLine>[
      ...lines,
      if (showHearingRow)
        const LiveCallLine(
          fromUser: true,
          text: 'Hearing you…',
          interim: true,
        ),
    ];
    final start = math.max(0, combined.length - _recentVisibleCount);
    return combined.sublist(start);
  }

  double _measureLineHeight(
    BuildContext context,
    LiveCallLine line,
    double viewportWidth, {
    required bool selected,
  }) {
    final theme = Theme.of(context);
    final style = DefaultTextStyle.of(context).style.merge(
      line.fromUser
          ? theme.textTheme.bodyLarge?.copyWith(height: 1.4)
          : theme.textTheme.bodyLarge?.copyWith(
              fontFamily: CompanionTheme.serifFamily,
              height: 1.45,
            ),
    );
    final maxRowWidth = math.min(
      math.max(1.0, viewportWidth - 48),
      MediaQuery.sizeOf(context).width * (line.fromUser ? 0.78 : 0.9),
    );
    final maxTextWidth = math.max(1.0, maxRowWidth - (line.typed ? 20.0 : 0.0));
    final painter = TextPainter(
      text: TextSpan(text: line.text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: maxTextWidth);
    // 14 px bottom spacing on _TranscriptLine, plus 48 px compact action row.
    return painter.height + 14.0 + (selected ? 48.0 : 0.0);
  }

  @override
  Widget build(BuildContext context) {
    final lines = widget.lines;
    final showCaption = !_following && lines.isNotEmpty;
    final showHearingRow = widget.waitingForWords;
    final messageCount = lines.length + (showHearingRow ? 1 : 0);
    final itemCount =
        (widget.crisisGuidance == null ? 0 : 1) + messageCount;
    // No panel, no border: words float on the page and fade out at the top.
    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              double? cappedHeight;
              if (widget.crisisGuidance == null &&
                  messageCount > _recentVisibleCount) {
                if (!_following && _lockedViewportHeight != null) {
                  cappedHeight = math.min(
                    constraints.maxHeight,
                    _lockedViewportHeight!,
                  );
                } else {
                  var height = 8.0;
                  for (final item in _recentTail(lines, showHearingRow)) {
                    final selected =
                        !item.fromUser && !item.interim && _selected == item.id;
                    height += _measureLineHeight(
                      context,
                      item,
                      constraints.maxWidth,
                      selected: selected,
                    );
                  }
                  cappedHeight = math.min(constraints.maxHeight, height);
                }
              }
              _lastViewportHeight = cappedHeight ?? constraints.maxHeight;
              final fadeTop = cappedHeight == null || !_following;
              final listView = ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (rect) => LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: fadeTop
                      ? const [Colors.transparent, Colors.black]
                      : const [Colors.black, Colors.black],
                  stops: const [0, 0.16],
                ).createShader(rect),
                child: ListView.builder(
                  key: const Key('live-call-transcript'),
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
                  itemCount: itemCount,
                  itemBuilder: (context, index) {
                    if (widget.crisisGuidance case final guidance?) {
                      if (index == 0) {
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: CrisisReplyCard(guidance: guidance),
                        );
                      }
                      index -= 1;
                    }
                    if (index == lines.length && showHearingRow) {
                      // Same user caption row used by live words; replaced in
                      // place as soon as the first valid words arrive.
                      return const _TranscriptLine(
                        key: Key('live-call-active-user-row'),
                        line: LiveCallLine(
                          fromUser: true,
                          text: 'Hearing you…',
                          interim: true,
                        ),
                        captionKey: Key('live-call-caption'),
                      );
                    }
                    final line = lines[index];
                    final isLiveUserLine =
                        widget.liveLine != null &&
                        line.id == widget.liveLine!.id;
                    return _TranscriptLine(
                      key: isLiveUserLine
                          ? const Key('live-call-active-user-row')
                          : ValueKey('live-call-line-${line.id}'),
                      line: line,
                      captionKey: isLiveUserLine
                          ? const Key('live-call-caption')
                          : null,
                      selected: _selected == line.id,
                      onTap: line.fromUser || line.interim
                          ? null
                          : () => _toggleSelected(line.id),
                    );
                  },
                ),
              );
              if (cappedHeight == null) return listView;
              return Align(
                alignment: Alignment.topCenter,
                child: SizedBox(height: cappedHeight, child: listView),
              );
            },
          ),
        ),
        if (showCaption)
          _LiveCaption(
            line: widget.liveLine ?? lines.last,
            onJump: _jumpToNewest,
          ),
      ],
    );
  }
}

/// Pinned while the reader is scrolled back: the latest words (who is speaking
/// is shown by an icon) and a way back to the newest turn.
class _LiveCaption extends StatelessWidget {
  const _LiveCaption({required this.line, required this.onJump});

  final LiveCallLine line;
  final VoidCallback onJump;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = line.text.trim();
    return Padding(
      key: const Key('live-call-live-caption'),
      padding: const EdgeInsets.fromLTRB(24, 0, 12, 0),
      child: Row(
        children: [
          Icon(
            line.fromUser ? Icons.person_outline : Icons.auto_awesome,
            size: 16,
            color: line.fromUser ? colors.onSurfaceVariant : colors.primary,
            semanticLabel: line.fromUser ? 'You' : 'Companion',
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Semantics(
              liveRegion: line.interim,
              child: Text.rich(
                TextSpan(text: _tail(text, 160)),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurface.withValues(alpha: 0.7),
                ),
              ),
            ),
          ),
          IconButton(
            key: const Key('live-call-jump-newest'),
            tooltip: 'Jump to newest',
            onPressed: onJump,
            icon: const Icon(Icons.arrow_downward_rounded),
          ),
        ],
      ),
    );
  }
}

class _TranscriptLine extends StatelessWidget {
  const _TranscriptLine({
    required this.line,
    this.captionKey,
    this.selected = false,
    this.onTap,
    super.key,
  });

  final LiveCallLine line;
  final Key? captionKey;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final fromUser = line.fromUser;
    final text = Text(
      line.text,
      key: captionKey,
      textAlign: fromUser ? TextAlign.end : TextAlign.start,
      style: fromUser
          ? theme.textTheme.bodyLarge?.copyWith(
              color: colors.onSurfaceVariant.withValues(
                alpha: line.interim ? 0.6 : 0.85,
              ),
              height: 1.4,
            )
          : theme.textTheme.bodyLarge?.copyWith(
              color: colors.onSurface.withValues(alpha: line.interim ? 0.8 : 1),
              fontFamily: CompanionTheme.serifFamily,
              height: 1.45,
            ),
    );
    return Semantics(
      label: fromUser ? (line.typed ? 'You typed' : 'You') : 'Companion',
      hint: onTap == null ? null : 'Double tap for actions',
      child: Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Align(
          alignment: fromUser
              ? AlignmentDirectional.centerEnd
              : AlignmentDirectional.centerStart,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth:
                  MediaQuery.sizeOf(context).width * (fromUser ? 0.78 : 0.9),
            ),
            child: Column(
              crossAxisAlignment: fromUser
                  ? CrossAxisAlignment.end
                  : CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onTap,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (line.typed) ...[
                        Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: Icon(
                            Icons.keyboard_outlined,
                            size: 14,
                            semanticLabel: 'typed',
                            color: colors.onSurfaceVariant.withValues(
                              alpha: 0.6,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Flexible(child: text),
                    ],
                  ),
                ),
                // Actions for a finished reply, on request: the transcript
                // stays quiet until the person reaches for them.
                if (!fromUser && !line.interim && selected)
                  ReplyActions(
                    replyId: 'live-${line.id}',
                    text: line.text.trim(),
                    source: ReplySource.liveCall,
                    compact: true,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Icon-only call controls. Each has a tooltip and a TalkBack label.
class _Controls extends StatelessWidget {
  const _Controls({
    this.idle = false,
    required this.live,
    required this.connecting,
    required this.muted,
    required this.route,
    required this.inputRoute,
    required this.typing,
    required this.canType,
    required this.echoLimited,
    required this.hapticsAvailable,
    required this.hapticsEnabled,
    required this.onRoute,
    required this.onMute,
    required this.onEnd,
    required this.onToggleTyping,
    required this.onToggleHaptics,
    required this.onRetry,
  });

  final bool idle;
  final bool live;
  final bool connecting;
  final bool muted;
  final String? route;
  final String inputRoute;
  final bool typing;
  final bool canType;
  final bool echoLimited;
  final bool hapticsAvailable;
  final bool hapticsEnabled;
  final VoidCallback onRoute;
  final VoidCallback onMute;
  final Future<void> Function() onEnd;
  final VoidCallback onToggleTyping;
  final VoidCallback onToggleHaptics;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final inCall = live || connecting;
    final quiet = IconButton.styleFrom(
      foregroundColor: colors.onSurfaceVariant,
      minimumSize: const Size(48, 48),
    );
    if (!inCall) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
        // One centered call button. Going back is the AppBar back button
        // and system back, so there is no second, competing button here.
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _RoundButton(
              key: const Key('live-call-retry'),
              tooltip: idle ? 'Start call' : 'Start a new call',
              icon: Icons.call_rounded,
              size: 72,
              background: colors.primary,
              foreground: colors.onPrimary,
              onPressed: onRetry,
            ),
          ],
        ),
      );
    }
    final routeLabel = _routeLabel(route);
    final mic = route == null ? null : _micMismatch(route!, inputRoute);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 14),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          if (routeLabel != null)
            IconButton(
              key: Key('live-call-route-$route'),
              tooltip: mic == null
                  ? 'Audio: $routeLabel. Change'
                  : 'Audio: $routeLabel, $mic. Change',
              style: route == 'bluetooth'
                  ? IconButton.styleFrom(
                      foregroundColor: colors.primary,
                      minimumSize: const Size(48, 48),
                    )
                  : quiet,
              onPressed: live ? onRoute : null,
              icon: Badge(
                isLabelVisible: mic != null,
                smallSize: 7,
                child: Icon(switch (route) {
                  'bluetooth' => Icons.bluetooth_audio_rounded,
                  'headset' => Icons.headset_rounded,
                  'earpiece' => Icons.phone_in_talk_rounded,
                  _ => Icons.volume_up_rounded,
                }),
              ),
            )
          else
            const SizedBox(width: 48),
          _RoundButton(
            key: const Key('live-call-mute'),
            tooltip: muted ? 'Unmute' : 'Mute',
            icon: muted ? Icons.mic_off_rounded : Icons.mic_rounded,
            background: muted ? colors.onSurface : colors.surfaceContainerHigh,
            foreground: muted ? colors.surface : colors.onSurface,
            onPressed: live ? onMute : null,
          ),
          _RoundButton(
            key: const Key('live-call-end'),
            tooltip: 'End call',
            icon: Icons.call_end_rounded,
            size: 68,
            background: colors.error,
            foreground: colors.onError,
            onPressed: () => unawaited(onEnd()),
          ),
          if (canType)
            IconButton(
              key: const Key('live-call-keyboard'),
              tooltip: typing ? 'Hide keyboard' : 'Type a message',
              isSelected: typing,
              style: quiet,
              onPressed: live ? onToggleTyping : null,
              icon: Icon(
                typing ? Icons.keyboard_hide_rounded : Icons.keyboard_rounded,
              ),
            )
          else
            const SizedBox(width: 48),
          if (hapticsAvailable)
            Semantics(
              toggled: hapticsEnabled,
              child: IconButton(
                key: const Key('live-call-haptics'),
                tooltip: hapticsEnabled
                    ? 'Soft vibration on when the companion speaks'
                    : 'Soft vibration off',
                isSelected: hapticsEnabled,
                style: quiet,
                onPressed: onToggleHaptics,
                icon: Icon(
                  hapticsEnabled
                      ? Icons.vibration_rounded
                      : Icons.mobile_off_rounded,
                ),
              ),
            )
          else if (echoLimited)
            IconButton(
              key: const Key('live-call-echo-hint'),
              tooltip:
                  'Headphones make interruptions more reliable on this device',
              style: quiet,
              onPressed: () {},
              icon: const Icon(Icons.headphones_rounded),
            ),
        ],
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.tooltip,
    required this.icon,
    required this.background,
    required this.foreground,
    required this.onPressed,
    this.size = 60,
    super.key,
  });

  final String tooltip;
  final IconData icon;
  final Color background;
  final Color foreground;
  final VoidCallback? onPressed;
  final double size;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return PressScale(
      enabled: onPressed != null,
      child: AnimatedContainer(
        duration: reduceMotion ? Duration.zero : CompanionTheme.transition,
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: onPressed == null
              ? background.withValues(alpha: 0.4)
              : background,
        ),
        child: IconButton(
          tooltip: tooltip,
          onPressed: onPressed,
          style: IconButton.styleFrom(
            backgroundColor: Colors.transparent,
            foregroundColor: foreground,
            disabledBackgroundColor: Colors.transparent,
            fixedSize: Size.square(size),
            shape: const CircleBorder(),
          ),
          iconSize: size * 0.42,
          icon: AnimatedSwitcher(
            duration: reduceMotion ? Duration.zero : CompanionTheme.transition,
            transitionBuilder: (child, anim) =>
                ScaleTransition(scale: anim, child: child),
            child: Icon(icon, key: ValueKey(icon)),
          ),
        ),
      ),
    );
  }
}

/// A plain line for something that needs attention, with icon actions. No
/// box, no background.
class _QuietLine extends StatelessWidget {
  const _QuietLine({
    required this.icon,
    required this.child,
    this.actions = const [],
    this.error = false,
    super.key,
  });

  final IconData icon;
  final Widget child;
  final List<Widget> actions;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final tone = error ? colors.error : colors.onSurfaceVariant;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 2, 12, 2),
        child: Row(
          children: [
            Icon(icon, size: 18, color: tone),
            const SizedBox(width: 10),
            Expanded(
              child: DefaultTextStyle.merge(
                style: theme.textTheme.bodySmall?.copyWith(color: tone),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                child: child,
              ),
            ),
            ...actions,
          ],
        ),
      ),
    );
  }
}

/// Queued reply audio is not playing. Offers only the actions that change
/// something on the confirmed route.
class _RouteProblemLine extends StatelessWidget {
  const _RouteProblemLine({
    required this.route,
    required this.onUseSpeaker,
    this.headsetAvailable = false,
    this.onRetry,
    this.onUseHeadset,
    super.key,
  });

  final String route;
  final bool headsetAvailable;
  final VoidCallback onUseSpeaker;
  final VoidCallback? onRetry;
  final VoidCallback? onUseHeadset;

  @override
  Widget build(BuildContext context) {
    final onSpeaker = route == 'speaker';
    return _QuietLine(
      key: const Key('live-call-route-problem'),
      icon: Icons.volume_off_rounded,
      child: Text(switch (route) {
        'bluetooth' => 'The headset isn’t playing the reply.',
        'headset' => 'The headphones aren’t playing the reply.',
        'speaker' => 'The speaker isn’t playing the reply.',
        _ => 'The reply isn’t playing.',
      }),
      actions: [
        if (!onSpeaker)
          IconButton(
            key: const Key('live-call-use-speaker'),
            tooltip: 'Use phone speaker',
            onPressed: onUseSpeaker,
            icon: const Icon(Icons.volume_up_rounded),
          ),
        if (onSpeaker && headsetAvailable && onUseHeadset != null)
          IconButton(
            key: const Key('live-call-use-headset'),
            tooltip: 'Use headset',
            onPressed: onUseHeadset,
            icon: const Icon(Icons.headset_rounded),
          ),
        if (onRetry != null)
          IconButton(
            key: const Key('live-call-retry-route'),
            tooltip: onSpeaker ? 'Retry speaker' : 'Retry',
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded),
          ),
      ],
    );
  }
}

/// A request got no reply for a while.
class _StallLine extends StatelessWidget {
  const _StallLine({
    required this.onAskAgain,
    required this.onReconnect,
    super.key,
  });

  final VoidCallback onAskAgain;
  final VoidCallback onReconnect;

  @override
  Widget build(BuildContext context) => _QuietLine(
    key: const Key('live-call-stalled'),
    icon: Icons.hourglass_empty_rounded,
    child: const Text('No reply yet.'),
    actions: [
      IconButton(
        key: const Key('live-call-ask-again'),
        tooltip: 'Ask again',
        onPressed: onAskAgain,
        icon: const Icon(Icons.replay_rounded),
      ),
      IconButton(
        key: const Key('live-call-reconnect'),
        tooltip: 'Reconnect',
        onPressed: onReconnect,
        icon: const Icon(Icons.sync_rounded),
      ),
    ],
  );
}

/// A headset is available while the person chose the phone speaker: the call
/// stays where they put it, with a one-tap switch.
class _HeadsetOffer extends StatelessWidget {
  const _HeadsetOffer({
    required this.bluetooth,
    required this.onSwitch,
    super.key,
  });

  final bool bluetooth;
  final VoidCallback onSwitch;

  @override
  Widget build(BuildContext context) => _QuietLine(
    key: const Key('live-call-headset-offer'),
    icon: bluetooth ? Icons.bluetooth_audio_rounded : Icons.headset_rounded,
    child: Text(bluetooth ? 'Headset connected.' : 'Headphones connected.'),
    actions: [
      IconButton(
        key: const Key('live-call-switch-headset'),
        tooltip: bluetooth ? 'Switch to headset' : 'Switch to headphones',
        onPressed: onSwitch,
        icon: const Icon(Icons.swap_horiz_rounded),
      ),
    ],
  );
}

/// Type on the same call. Opened from the keyboard control; usable while the
/// microphone is muted.
class _Composer extends StatefulWidget {
  const _Composer({required this.muted, required this.onSend, super.key});

  final bool muted;
  final Future<bool> Function(String text) onSend;

  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer> {
  final TextEditingController _text = TextEditingController();
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final message = _text.text.trim();
    if (message.isEmpty || _sending) return;
    setState(() => _sending = true);
    final sent = await widget.onSend(message);
    if (!mounted) return;
    setState(() => _sending = false);
    // A failed send keeps the draft so nothing typed is lost.
    if (sent) _text.clear();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final canSend = _text.text.trim().isNotEmpty && !_sending;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 12, 10),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: const Key('live-call-composer'),
              controller: _text,
              autofocus: true,
              minLines: 1,
              maxLines: 4,
              maxLength: 2000,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _send(),
              decoration: InputDecoration(
                hintText: widget.muted ? 'Mic is off' : 'Message',
                counterText: '',
                isDense: true,
                border: InputBorder.none,
                enabledBorder: UnderlineInputBorder(
                  borderSide: BorderSide(color: colors.outlineVariant),
                ),
                focusedBorder: UnderlineInputBorder(
                  borderSide: BorderSide(color: colors.primary),
                ),
              ),
            ),
          ),
          IconButton(
            key: const Key('live-call-composer-send'),
            tooltip: 'Send',
            color: colors.primary,
            onPressed: canSend ? _send : null,
            icon: const Icon(Icons.arrow_upward_rounded),
          ),
        ],
      ),
    );
  }
}
