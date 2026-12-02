import 'dart:async';
import 'dart:math';

import 'package:dio/dio.dart' show CancelToken, DioException;
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/audio_focus.dart';
import '../core/bible/bible_models.dart';
import '../core/bible/bible_repository.dart';
import '../core/bible/bible_sync.dart';
import '../core/chat_suggestions.dart';
import '../core/chat_time.dart';
import '../core/first_use_notice.dart';
import '../core/live_call/live_call_controller.dart';
import '../core/live_call/voice_continuity.dart';
import '../core/motion.dart';
import '../core/navigation.dart';
import '../core/onboarding_preferences.dart';
import '../core/read_aloud.dart';
import '../core/reply_feedback.dart';
import '../core/subscription.dart';
import '../core/theme.dart';
import '../core/worker_api.dart';
import 'companion_mark.dart';
import 'credit_pack_sheet.dart';
import 'credits_intro_card.dart';
import 'crisis_reply_card.dart';
import 'first_use_notice_card.dart';
import 'live_call_screen.dart';
import 'paywall_sheet.dart';
import 'photo_study_card.dart';
import 'reply_actions.dart';
import 'reply_bubble.dart';
import 'settings_screen.dart' show replyLanguageProvider;
import 'voice_note_controller.dart';

/// One shown Chat line. [id] is stable for the life of the app session, so
/// ratings, read-aloud and Report stay tied to the reply they were chosen on
/// even when the list is restored, cleared or grows.
typedef _Message = ({
  int id,
  bool fromUser,
  String text,
  Json? details,
  DateTime? timestamp,
});

int _messageIds = 1;
int _nextMessageId() => _messageIds++;

String _newClientTurnId() {
  final random = Random.secure();
  final bytes = List.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// What happened to a message the person submitted, independently of the
/// composer: a slow, failed or retried request never loses the text and never
/// touches a newer draft.
enum PendingSendState { pending, sent, failed }

class _PendingMessage {
  _PendingMessage(this.id, this.text, {this.suggestion})
    : createdAt = DateTime.now();

  final int id;
  final String clientTurnId = _newClientTurnId();
  final String text;
  final DateTime createdAt;

  /// Set when the message came from a suggestion chip; a retry sends it the
  /// same way.
  final ChatSuggestion? suggestion;
  PendingSendState state = PendingSendState.pending;

  /// Content-free reason shown beside a failed message.
  String? error;

  /// Populated when a Free or Plus quota cap rejected the message.
  QuotaExceededException? quotaError;

  /// Waited longer than [_CompanionScreenState._stallAfter] without a reply.
  bool stalled = false;

  /// Increases on every retry; only the current attempt may finish the turn.
  int attempt = 0;
}

/// Bumped by Settings -> Privacy after the Worker deleted the Chat history, so
/// the Chat screen drops what it shows and starts a new conversation.
final chatHistoryClearedProvider = StateProvider<int>((ref) => 0);

final _messages = StateProvider<List<_Message>>((ref) => const []);

class CompanionScreen extends ConsumerStatefulWidget {
  const CompanionScreen({super.key});

  @override
  ConsumerState<CompanionScreen> createState() => _CompanionScreenState();
}

class _CompanionScreenState extends ConsumerState<CompanionScreen> {
  final _composer = TextEditingController();
  final _composerFocus = FocusNode(debugLabel: 'chat-composer');
  final _scroll = ScrollController();
  final _starterScroll = ScrollController();
  late final ChatMenuActions _menu;

  /// Suggestion ids already asked in this conversation, never offered again.
  final Set<String> _askedSuggestions = {};
  late final VoiceNoteController _voice;
  String? _conversationId;
  bool _busy = false;
  bool _noticeDismissed = false;
  bool _lowBalanceHintActive = false;
  QuotaExceededException? _mediaQuotaNotice;
  CancelToken? _streamCancel;
  ChatStage? _chatStage;
  bool _isNearBottom = true;
  bool _showScrollToBottom = false;

  // Empty-Home starter state: locked for the life of the open empty Chat so
  // keyboard/focus/rebuilds or slow network responses never reorder chips while
  // the user is reading or interacting with them.
  late List<ChatSuggestion> _activeStarters;
  int _starterSessionId = 0;
  bool _starterInteracted = false;
  bool _starterCanReplace = false;
  Timer? _starterGraceTimer;
  Set<String> _lastStarterIds = const {};

  /// Submitted text messages not yet reconciled with a completed turn.
  final List<_PendingMessage> _pending = [];
  final Set<int> _typingReplyIds = {};

  /// The attempt whose request currently owns [_busy].
  ({int id, int attempt})? _activeSend;
  Timer? _stallTimer;

  /// After this long without a reply the waiting turn offers recovery.
  static const Duration _stallAfter = Duration(seconds: 20);

  @override
  void initState() {
    super.initState();
    _voice = ref.read(voiceNoteControllerFactoryProvider)();
    _menu = ref.read(chatMenuActionsProvider);
    _scroll.addListener(_onScroll);
    _composer.addListener(_onStarterInteractionSignal);
    final initialDraft = ref.read(onboardingInitialDraftProvider);
    if (initialDraft != null && initialDraft.isNotEmpty) {
      _composer.text = initialDraft;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ref.read(onboardingInitialDraftProvider.notifier).state = null;
        }
      });
    }
    _initStarters();
  }

  void _onStarterInteractionSignal() {
    if (_composer.text.isNotEmpty) _markStarterInteracted();
  }

  void _markStarterInteracted() {
    if (_starterInteracted) return;
    _starterInteracted = true;
    _starterCanReplace = false;
    _starterGraceTimer?.cancel();
  }

  void _initStarters({bool rotateFallback = false}) {
    final session = ++_starterSessionId;
    _starterInteracted = false;
    _starterCanReplace = true;
    _starterGraceTimer?.cancel();
    _starterGraceTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted && session == _starterSessionId) {
        _starterCanReplace = false;
      }
    });
    if (_starterScroll.hasClients) {
      _starterScroll.jumpTo(0);
    }

    final snapshotStore = ref.read(starterSnapshotStoreProvider);
    final cached = snapshotStore.cached;
    final seeded = (!rotateFallback && cached != null && cached.items.isNotEmpty)
        ? cached.items.take(maxStarterSuggestions).toList(growable: false)
        : selectStarterFallback(
            random: ref.read(starterRandomProvider),
            excludeIds: rotateFallback ? _lastStarterIds : const {},
          );
    _activeStarters = seeded;
    _lastStarterIds = seeded.map((s) => s.id).toSet();

    unawaited(_refreshStartersAsync(session, rotateFallback: rotateFallback));
  }

  Future<void> _refreshStartersAsync(
    int session, {
    required bool rotateFallback,
  }) async {
    final snapshotStore = ref.read(starterSnapshotStoreProvider);
    final api = ref.read(workerApiProvider);

    // Load disk snapshot when no in-memory snapshot was available yet.
    if (!rotateFallback && snapshotStore.cached == null) {
      final loaded = await snapshotStore.load();
      if (mounted &&
          loaded != null &&
          loaded.items.isNotEmpty &&
          session == _starterSessionId &&
          _starterCanReplace &&
          !_starterInteracted &&
          ref.read(_messages).isEmpty &&
          _pending.isEmpty &&
          !_busy) {
        setState(() {
          _activeStarters = loaded.items
              .take(maxStarterSuggestions)
              .toList(growable: false);
          _lastStarterIds = _activeStarters.map((s) => s.id).toSet();
        });
      }
    }

    if (api == null) return;
    final fresh = await api.fetchStarterSuggestions();
    if (fresh == null || fresh.items.isEmpty) return;

    // Always persist valid public starter snapshot for the next empty Chat /
    // app launch, even if the current response arrived after user interaction.
    await snapshotStore.save(fresh);
    if (!mounted ||
        session != _starterSessionId ||
        !_starterCanReplace ||
        _starterInteracted ||
        ref.read(_messages).isNotEmpty ||
        _pending.isNotEmpty ||
        _busy) {
      return;
    }
    setState(() {
      _activeStarters = fresh.items
          .take(maxStarterSuggestions)
          .toList(growable: false);
      _lastStarterIds = _activeStarters.map((s) => s.id).toSet();
      _starterCanReplace = false;
    });
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final maxScroll = _scroll.position.maxScrollExtent;
    final current = _scroll.position.pixels;
    final nearBottom = (maxScroll - current) <= 100;
    final showButton = (maxScroll - current) > 180;
    if (nearBottom != _isNearBottom || showButton != _showScrollToBottom) {
      setState(() {
        _isNearBottom = nearBottom;
        _showScrollToBottom = showButton;
      });
    }
  }

  @override
  void dispose() {
    _stallTimer?.cancel();
    _starterGraceTimer?.cancel();
    _cancelTextReply();
    _scroll.removeListener(_onScroll);
    _composer.removeListener(_onStarterInteractionSignal);
    _voice.dispose();
    _menu.unbind();
    _composer.dispose();
    _composerFocus.dispose();
    _scroll.dispose();
    _starterScroll.dispose();
    super.dispose();
  }

  void _showError(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  void _showMediaOrApiError(Object error) {
    if (!mounted) return;
    if (error is QuotaExceededException) {
      if (error.usage != null) {
        ref
            .read(subscriptionControllerProvider)
            .updateUsageSnapshot(error.usage!);
      }
      setState(() => _mediaQuotaNotice = error);
      return;
    }
    _showError(requestError(error));
  }

  void _maybeShowFirstChatOffer() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _busy || _voice.isRecording) return;
      if (ref.read(selectedTabProvider) != AppTab.chat ||
          ref.read(chatFocusedProvider)) {
        return;
      }
      final sub = ref.read(subscriptionControllerProvider);
      if (!sub.shouldShowFirstChatOfferOnHomeReturn) return;
      unawaited(showCompanionPlusPaywall(context, source: 'home_first_chat'));
    });
  }

  Future<void> _dismissNotice() async {
    setState(() => _noticeDismissed = true);
    await ref.read(firstUseNoticeStoreProvider).markSeen();
    if (mounted) ref.invalidate(firstUseNoticeSeenProvider);
  }

  bool get _chatAllowed =>
      _noticeDismissed ||
      ref.read(firstUseNoticeSeenProvider).valueOrNull == true;

  void _cancelTextReply() {
    final token = _streamCancel;
    if (token != null && !token.isCancelled) token.cancel();
  }

  void _enterFocus() {
    final focus = ref.read(chatFocusedProvider.notifier);
    if (!focus.state) focus.state = true;
  }

  /// Send: the person's message appears immediately and the draft clears; the
  /// submitted text lives in its own pending message until reconciled.
  Future<void> _send() async {
    final text = _composer.text.trim();
    if (text.isEmpty) return;
    await _submit(text, fromComposer: true);
  }

  /// A starter or follow-up chip: exactly the same flow as a typed message
  /// (consent, immediate bubble, waiting, retry, history). The composer and
  /// its draft are never touched.
  Future<void> _sendSuggestion(ChatSuggestion suggestion) =>
      _submit(suggestion.text, suggestion: suggestion);

  Future<void> _submit(
    String text, {
    bool fromComposer = false,
    ChatSuggestion? suggestion,
  }) async {
    if (text.isEmpty || _busy || _voice.isRecording) return;
    final api = ref.read(workerApiProvider);
    if (api == null) {
      _enterFocus();
      if (suggestion != null) _askedSuggestions.add(suggestion.id);
      final now = DateTime.now();
      _append(
        text,
        'Take a quiet moment to reflect on what you shared. What matters '
            'most to you right now?',
        followNewest: true,
        userTimestamp: now,
        replyTimestamp: now,
      );
      if (fromComposer) _composer.clear();
      return;
    }
    if (!_chatAllowed) return;
    final pending = _PendingMessage(
      _nextMessageId(),
      text,
      suggestion: suggestion,
    );
    if (suggestion != null) _askedSuggestions.add(suggestion.id);
    // Accepted: claim the request synchronously so a second tap can never
    // submit twice.
    _busy = true;
    _mediaQuotaNotice = null;
    _typingReplyIds.clear();
    if (fromComposer) _composer.clear();
    _enterFocus();
    setState(() => _pending.add(pending));
    _scrollToEnd(force: true);
    await _request(api, pending);
  }

  /// Retry a failed message with exactly the text that was submitted.
  Future<void> _retry(_PendingMessage pending) async {
    final api = ref.read(workerApiProvider);
    if (api == null || _busy || pending.state != PendingSendState.failed) {
      return;
    }
    _busy = true;
    _scrollToEnd(force: true);
    await _request(api, pending);
  }

  void _removeFailed(_PendingMessage pending) {
    if (pending.state != PendingSendState.failed) return;
    setState(() => _pending.remove(pending));
  }

  /// Stop waiting for a stalled reply: the message is kept, marked not sent,
  /// and can be retried. A reply that still arrives for it is accepted.
  void _stopWaiting(_PendingMessage pending) {
    if (pending.state != PendingSendState.pending) return;
    _cancelTextReply();
    _stallTimer?.cancel();
    setState(() {
      pending
        ..state = PendingSendState.failed
        ..stalled = false
        ..error = 'No reply yet.';
      _activeSend = null;
      _busy = false;
      _streamCancel = null;
      _chatStage = null;
    });
  }

  Future<void> _request(WorkerApi api, _PendingMessage pending) async {
    final attempt = ++pending.attempt;
    final cancel = ref.read(streamTextChatProvider) ? CancelToken() : null;
    _stallTimer?.cancel();
    _stallTimer = Timer(_stallAfter, () {
      if (!mounted || pending.attempt != attempt) return;
      if (pending.state != PendingSendState.pending) return;
      setState(() => pending.stalled = true);
    });
    setState(() {
      _busy = true;
      _activeSend = (id: pending.id, attempt: attempt);
      _streamCancel = cancel;
      _chatStage = null;
      pending
        ..state = PendingSendState.pending
        ..stalled = false
        ..error = null
        ..quotaError = null;
    });
    final text = pending.text;
    final suggestion = pending.suggestion;
    final sendSuggestionId =
        suggestion != null &&
        suggestion.contextFree &&
        (suggestion.catalogVersion != null ||
            ref.read(chatSuggestionIdsProvider));
    final startedAt = DateTime.now();
    if (sendSuggestionId && mounted) {
      setState(() => _chatStage = ChatStage.preparing);
    }
    try {
      final language = ref.read(replyLanguageProvider);
      final result = sendSuggestionId
          ? await _chatWithSuggestion(
              api,
              text,
              suggestion,
              language,
              pending.clientTurnId,
            )
          : cancel == null
          ? await api.chat(
              text,
              conversationId: _conversationId,
              language: language,
              clientTurnId: pending.clientTurnId,
            )
          : await api.streamChat(
              text,
              conversationId: _conversationId,
              language: language,
              clientTurnId: pending.clientTurnId,
              cancelToken: cancel,
              onStage: (stage) {
                if (mounted && !cancel.isCancelled) {
                  setState(() => _chatStage = stage);
                }
              },
            );
      if (!mounted || cancel?.isCancelled == true) return;
      if (sendSuggestionId) {
        // Reviewed suggestion hits return in ~16 ms; pace them through the
        // same preparing -> generating stages so replies feel natural.
        const minPrepareMs = 450;
        const minTotalMs = 1200;
        final elapsedMs = DateTime.now().difference(startedAt).inMilliseconds;
        if (elapsedMs < minPrepareMs) {
          await Future<void>.delayed(
            Duration(milliseconds: minPrepareMs - elapsedMs),
          );
          if (!mounted ||
              cancel?.isCancelled == true ||
              pending.attempt != attempt ||
              pending.state != PendingSendState.pending) {
            return;
          }
        }
        setState(() => _chatStage = ChatStage.generating);
        final totalElapsedMs =
            DateTime.now().difference(startedAt).inMilliseconds;
        if (totalElapsedMs < minTotalMs) {
          await Future<void>.delayed(
            Duration(milliseconds: minTotalMs - totalElapsedMs),
          );
          if (!mounted ||
              cancel?.isCancelled == true ||
              pending.attempt != attempt ||
              pending.state != PendingSendState.pending) {
            return;
          }
        }
      }
      if (!_pending.contains(pending) ||
          pending.state == PendingSendState.sent) {
        return;
      }
      pending.state = PendingSendState.sent;
      _pending.remove(pending);
      _accept(
        result,
        text,
        userTimestamp: pending.createdAt,
        fromTextChat: true,
      );
    } catch (error) {
      if (!mounted || pending.attempt != attempt) return;
      if (pending.state != PendingSendState.pending) return;
      final cancelled = error is DioException && CancelToken.isCancel(error);
      final QuotaExceededException? quotaError = error is QuotaExceededException
          ? error
          : error is ChatStreamError
          ? error.toQuotaExceeded()
          : null;
      if (quotaError?.usage != null) {
        ref
            .read(subscriptionControllerProvider)
            .updateUsageSnapshot(quotaError!.usage!);
      }
      final use24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
      setState(() {
        pending
          ..state = PendingSendState.failed
          ..stalled = false
          ..quotaError = quotaError
          ..error = cancelled
              ? 'Reply cancelled.'
              : quotaError != null
              ? quotaLimitMessage(quotaError, use24Hour: use24Hour)
              : requestError(error);
      });
    } finally {
      final active = _activeSend;
      if (mounted && active?.id == pending.id && active?.attempt == attempt) {
        _stallTimer?.cancel();
        setState(() {
          _busy = false;
          _activeSend = null;
          _streamCancel = null;
          _chatStage = null;
        });
      }
    }
  }

  /// The reviewed-answer path, with the ordinary Chat fallback when the
  /// Worker does not accept the suggestion field (400 from a strict schema).
  Future<Json> _chatWithSuggestion(
    WorkerApi api,
    String text,
    ChatSuggestion suggestion,
    String language,
    String clientTurnId,
  ) async {
    try {
      return await api.chatWithSuggestion(
        text,
        suggestionId: suggestion.id,
        catalogVersion:
            suggestion.catalogVersion ?? chatSuggestionCatalogVersion,
        conversationId: _conversationId,
        language: language,
        clientTurnId: clientTurnId,
      );
    } on DioException catch (error) {
      if (error.response?.statusCode != 400) rethrow;
      return api.chat(
        text,
        conversationId: _conversationId,
        language: language,
        clientTurnId: clientTurnId,
      );
    }
  }

  /// New chat (top menu): starts a fresh empty Home conversation with rotated
  /// starter questions. Any unsent draft in the composer is kept.
  void _newChat() {
    if (_busy || _voice.isRecording) return;
    _composerFocus.unfocus();
    setState(() {
      _conversationId = null;
      _mediaQuotaNotice = null;
      _pending.clear();
      _typingReplyIds.clear();
      _askedSuggestions.clear();
      ref.read(_messages.notifier).state = const [];
      _initStarters(rotateFallback: true);
    });
    ref.read(chatFocusedProvider.notifier).state = false;
  }

  /// Up to three follow-ups for the latest completed reply; none for crisis
  /// or safety replies, Photo study, offline replies, or while waiting.
  List<ChatSuggestion> _followUps(List<_Message> messages) {
    if (_busy || _pending.isNotEmpty || messages.isEmpty) return const [];
    final last = messages.last;
    if (_typingReplyIds.contains(last.id)) return const [];
    final details = last.details;
    if (last.fromUser || details == null) return const [];
    if (details['extractedText'] is String) return const [];
    final question =
        messages.length > 1 && messages[messages.length - 2].fromUser
        ? messages[messages.length - 2].text
        : '';
    final askedTexts = <String>{
      for (final m in messages)
        if (m.fromUser) m.text.trim().toLowerCase(),
    };
    return followUpSuggestions(
      reply: last.text,
      question: question,
      asked: _askedSuggestions,
      askedTexts: askedTexts,
      safety: details['crisis'] == true || details['safety'] == true,
    );
  }

  Future<void> _record() async {
    if (_busy || !_chatAllowed) return;
    final started = await _voice.start();
    if (!started && mounted) {
      final message = _voice.errorMessage;
      if (message != null) _showError(message);
    }
  }

  Future<void> _stopRecording() async {
    await _voice.stop();
    if (!mounted || _voice.hasPending) return;
    final message = _voice.errorMessage;
    if (message != null) _showError(message);
  }

  Future<void> _discardVoice() => _voice.discard();

  /// The voice-note preview shares one audio focus with read-aloud and Live
  /// Call: starting it stops a reply being read, and vice versa.
  Future<void> _previewVoice(Future<void> Function() action) async {
    if (!_voice.isPlaying) {
      await ref
          .read(audioFocusProvider)
          .claim('voice-note', _voice.stopPlayback);
    }
    await action();
  }

  _PendingMessage? get _waitingPending {
    final active = _activeSend;
    if (active == null) return null;
    for (final p in _pending) {
      if (p.id == active.id && p.state == PendingSendState.pending) return p;
    }
    return null;
  }

  bool get _waitingStalled => _waitingPending?.stalled ?? false;

  Future<void> _sendVoice(WorkerApi api) async {
    if (_busy || !_voice.canSend || !_chatAllowed) return;
    setState(() {
      _busy = true;
      _mediaQuotaNotice = null;
    });
    try {
      final sentAt = DateTime.now();
      await _voice.send((path) async {
        final result = await api.voice(
          path,
          conversationId: _conversationId,
          language: ref.read(replyLanguageProvider),
        );
        if (mounted) {
          _enterFocus();
          _accept(
            result,
            result['transcript'] as String? ?? 'Voice note',
            userTimestamp: sentAt,
          );
        }
      });
    } catch (error) {
      _showMediaOrApiError(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _photo(WorkerApi api, ImageSource source) async {
    if (_busy || _voice.isRecording || !_chatAllowed) return;
    setState(() {
      _busy = true;
      _mediaQuotaNotice = null;
    });
    try {
      final picked = await ImagePicker().pickImage(
        source: source,
        requestFullMetadata: false,
      );
      if (picked == null || !mounted) return;
      final bytes = await FlutterImageCompress.compressWithFile(
        picked.path,
        minWidth: 1600,
        minHeight: 1600,
        quality: 85,
        format: CompressFormat.jpeg,
      );
      if (bytes == null || bytes.isEmpty || bytes.length > 2000000) {
        _showError('Choose a readable photo under 2 MB after compression.');
        return;
      }
      if (!mounted) return;
      final sentAt = DateTime.now();
      final result = await api.vision(
        bytes,
        conversationId: _conversationId,
        language: ref.read(replyLanguageProvider),
      );
      if (!mounted) return;
      _conversationId = result['conversationId'] as String? ?? _conversationId;
      _enterFocus();
      _appendPhotoStudy(result, userTimestamp: sentAt);
    } catch (error) {
      _showMediaOrApiError(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _studySource(ImageSource source) async {
    final api = ref.read(workerApiProvider);
    if (api != null) await _photo(api, source);
  }

  void _appendPhotoStudy(Json result, {DateTime? userTimestamp}) {
    final sub = ref.read(subscriptionControllerProvider);
    sub.updateUsageFromReply(result['usage']);
    if (result['crisis'] == true) sub.noteChatCompleted(crisis: true);
    final state = ref.read(_messages.notifier);
    final now = DateTime.now();
    final replyAt = parseServerTimestamp(result['createdAt']) ?? now;
    final details = {
      ...result,
      'localId': now.microsecondsSinceEpoch,
    };
    state.state = [
      ...state.state,
      (
        id: _nextMessageId(),
        fromUser: true,
        text: 'Bible photo study',
        details: null,
        timestamp: userTimestamp ?? now,
      ),
      (
        id: _nextMessageId(),
        fromUser: false,
        text: result['reply'] as String? ?? '',
        details: details,
        timestamp: replyAt,
      ),
    ];
    _scrollToEnd();
  }

  void _accept(
    Json result,
    String label, {
    DateTime? userTimestamp,
    bool fromTextChat = false,
  }) {
    final sub = ref.read(subscriptionControllerProvider);
    sub.updateUsageFromReply(result['usage']);
    final isCrisis = result['crisis'] == true;
    if (fromTextChat) {
      sub.noteChatCompleted(crisis: isCrisis);
    } else if (isCrisis) {
      sub.noteChatCompleted(crisis: true);
    }
    final response = result['reply'] as String;
    _conversationId = result['conversationId'] as String;
    final replyTime =
        parseServerTimestamp(result['createdAt']) ?? DateTime.now();
    _append(
      label,
      response,
      details: result,
      userTimestamp: userTimestamp ?? DateTime.now(),
      replyTimestamp: replyTime,
    );
  }

  Future<void> _continueLastChat(WorkerApi api) async {
    if (_busy || _conversationId != null || !_chatAllowed) return;
    final generation = ref.read(chatHistoryClearedProvider);
    setState(() => _busy = true);
    try {
      final recent = await api.recentChat();
      if (!mounted || generation != ref.read(chatHistoryClearedProvider)) {
        return;
      }
      final id = recent['conversationId'] as String?;
      if (id == null) {
        _showError('No recent chat to continue.');
        return;
      }
      final messages = (recent['messages'] as List).cast<Json>().map<_Message>((
        message,
      ) {
        final fromUser = message['role'] == 'user';
        final ts = parseServerTimestamp(
          message['createdAt'] ?? message['created_at'],
        );
        return (
          id: _nextMessageId(),
          fromUser: fromUser,
          text: fromUser && message['modality'] == 'vision'
              ? 'Bible photo study'
              : message['content'] as String,
          details: fromUser ? null : {...message, 'conversationId': id},
          timestamp: ts,
        );
      }).toList();
      _conversationId = id;
      ref.read(_messages.notifier).state = messages;
      _enterFocus();
      _scrollToEnd(force: true);
    } catch (error) {
      _showError(requestError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _append(
    String userText,
    String reply, {
    Json? details,
    bool followNewest = false,
    DateTime? userTimestamp,
    DateTime? replyTimestamp,
  }) {
    final now = DateTime.now();
    final state = ref.read(_messages.notifier);
    final replyId = _nextMessageId();
    if (details?['crisis'] != true && reply.isNotEmpty) {
      _typingReplyIds.add(replyId);
    }
    state.state = [
      ...state.state,
      (
        id: _nextMessageId(),
        fromUser: true,
        text: userText,
        details: null,
        timestamp: userTimestamp ?? now,
      ),
      (
        id: replyId,
        fromUser: false,
        text: reply,
        details: details,
        timestamp: replyTimestamp ?? now,
      ),
    ];
    _scrollToEnd(force: followNewest);
  }

  void _scrollToEnd({bool force = false, bool jump = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        if (force || _isNearBottom) {
          if (jump || MediaQuery.disableAnimationsOf(context)) {
            _scroll.jumpTo(_scroll.position.maxScrollExtent);
            return;
          }
          _scroll.animateTo(
            _scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOut,
          );
        }
      }
    });
  }

  /// The call owns the microphone and the provider session while its screen is
  /// up; leaving that screen ends the call (see `LiveCallScreen`).
  void _openLiveCall({bool autoStart = false}) {
    // Dismiss any open Chat IME before pushing Live Call so residual bottom
    // viewInsets do not hold call controls open on entry.
    _composerFocus.unfocus();
    if (autoStart) {
      ref.read(liveCallResumeIdProvider.notifier).state = null;
      if (!ref.read(voiceContinuitySettingsProvider).enabled) {
        final controller = ref.read(liveCallControllerProvider);
        if (!controller.isActive && !controller.isConnecting) {
          unawaited(ref.read(audioFocusProvider).claim('live-call', () async {}));
          unawaited(controller.start());
        }
      }
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LiveCallScreen(autoStart: autoStart),
      ),
    );
  }

  /// Widest the feed and composer grow on tablets and in landscape.
  static const double _maxContentWidth = 720;

  Widget _messageTile(
    List<_Message> messages,
    int index, {
    required bool use24Hour,
  }) {
    final message = messages[index];
    final sameSpeaker =
        index > 0 && messages[index - 1].fromUser == message.fromUser;
    final gap = index == 0 ? 0.0 : (sameSpeaker ? 6.0 : 18.0);
    final timeLabel = message.timestamp == null
        ? null
        : formatLocalTime(message.timestamp!, use24Hour: use24Hour);
    final Widget child;
    if (!message.fromUser && message.details?['crisis'] == true) {
      child = CrisisReplyCard(guidance: message.text);
    } else if (!message.fromUser &&
        message.details?['extractedText'] is String) {
      child = PhotoStudyCard(
        key: ValueKey('photo-${message.details!['localId']}'),
        details: message.details!,
        onRetake: () => _studySource(ImageSource.camera),
        onChooseAnother: () => _studySource(ImageSource.gallery),
      );
    } else {
      final completed = !message.fromUser && message.details != null;
      final replyId = 'chat-${message.id}';
      final citations = ReplyCitation.fromDetails(
        message.details?['citations'],
      );
      final conversationId = message.details?['conversationId'] is String
          ? message.details!['conversationId'] as String
          : null;
      void openActions() => unawaited(
        ReplyActions.showMenu(
          context,
          replyId: replyId,
          text: message.text,
          source: ReplySource.chat,
          citations: citations,
          conversationId: conversationId,
          includeReadAloud: true,
        ),
      );
      child = Align(
        alignment: message.fromUser
            ? AlignmentDirectional.centerEnd
            : AlignmentDirectional.centerStart,
        child: ReplyBubble(
          text: message.text,
          details: message.details,
          fromUser: message.fromUser,
          timestampLabel: timeLabel,
          animateTyping: _typingReplyIds.contains(message.id),
          onTypingProgress: () => _scrollToEnd(jump: true),
          onTypingComplete: () {
            if (mounted && _typingReplyIds.remove(message.id)) {
              setState(() {});
              _scrollToEnd(jump: true);
            }
          },
          onLongPress: completed ? openActions : null,
          actions: completed
              ? _ReplyActionBar(
                  replyId: replyId,
                  text: message.text,
                  citations: citations,
                  onMore: openActions,
                )
              : null,
        ),
      );
    }
    return Padding(
      key: ValueKey('chat-message-${message.id}'),
      padding: EdgeInsets.only(top: gap),
      child: child,
    );
  }

  /// A submitted message that has not become a completed turn yet: shown at
  /// once, and kept with Retry if it failed.
  Widget _pendingTile(_PendingMessage pending, {required bool use24Hour}) {
    final failed = pending.state == PendingSendState.failed;
    return Padding(
      key: ValueKey('chat-pending-${pending.id}'),
      padding: const EdgeInsets.only(top: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: ReplyBubble(
              key: Key('pending-bubble-${pending.id}'),
              text: pending.text,
              details: null,
              fromUser: true,
              timestampLabel: formatLocalTime(
                pending.createdAt,
                use24Hour: use24Hour,
              ),
            ),
          ),
          if (failed)
            _SendFailedRow(
              key: Key('pending-failed-${pending.id}'),
              message: pending.error ?? 'Not sent.',
              isQuotaError: pending.quotaError != null,
              onRetry: _busy ? null : () => unawaited(_retry(pending)),
              onRemove: () => _removeFailed(pending),
              onHelp: pending.quotaError != null
                  ? () => unawaited(showHelpAndResourcesDialog(context))
                  : null,
              upgradeLabel: pending.quotaError?.code == 'credits_exhausted'
                  ? 'Upgrade to Companion Plus'
                  : 'Upgrade',
              onUpgrade:
                  pending.quotaError != null &&
                      pending.quotaError!.plan == 'free' &&
                      pending.quotaError!.offerEligible &&
                      ref.read(subscriptionControllerProvider).status?.safetySuppressed != true
                  ? () => unawaited(
                      showCompanionPlusPaywall(context, source: 'limit'),
                    )
                  : null,
              onBuyCredits:
                  pending.quotaError != null &&
                      pending.quotaError!.code == 'credits_exhausted' &&
                      pending.quotaError!.packsAvailable &&
                      ref.read(subscriptionControllerProvider).status?.safetySuppressed != true
                  ? () => unawaited(
                      showCreditPackSheet(context, source: 'limit'),
                    )
                  : null,
            ),
        ],
      ),
    );
  }

  List<Widget> _buildTimelineItems(
    List<_Message> messages, {
    required bool use24Hour,
  }) {
    final items = <Widget>[];
    final now = DateTime.now();
    DateTime? lastDay;
    if (messages.isNotEmpty && messages.first.timestamp == null) {
      items.add(const _DateSeparator(
        key: Key('chat-date-earlier'),
        label: 'Earlier conversation',
      ));
    }
    for (var i = 0; i < messages.length; i++) {
      final ts = messages[i].timestamp;
      if (ts != null && (lastDay == null || !isSameLocalDay(lastDay, ts))) {
        lastDay = ts;
        items.add(
          _DateSeparator(
            key: ValueKey('chat-date-${ts.year}-${ts.month}-${ts.day}'),
            label: formatChatDateSeparator(ts, now: now),
          ),
        );
      }
      items.add(_messageTile(messages, i, use24Hour: use24Hour));
    }
    for (final pending in _pending) {
      final ts = pending.createdAt;
      if (lastDay == null || !isSameLocalDay(lastDay, ts)) {
        lastDay = ts;
        items.add(
          _DateSeparator(
            key: ValueKey('chat-date-${ts.year}-${ts.month}-${ts.day}'),
            label: formatChatDateSeparator(ts, now: now),
          ),
        );
      }
      items.add(_pendingTile(pending, use24Hour: use24Hour));
    }
    return items;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(chatHistoryClearedProvider, (previous, next) {
      _conversationId = null;
      _typingReplyIds.clear();
      ref.read(_messages.notifier).state = const [];
    });
    ref.listen<String?>(chatDraftPrefillProvider, (previous, next) {
      if (next != null && next.isNotEmpty) {
        _composer.text = next;
        _composer.selection = TextSelection.collapsed(offset: next.length);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            ref.read(chatDraftPrefillProvider.notifier).state = null;
          }
        });
      }
    });
    ref.listen<bool>(chatFocusedProvider, (previous, next) {
      if (!next) {
        unawaited(ref.read(readAloudProvider).stop());
        if (previous == true && ref.read(selectedTabProvider) == AppTab.chat) {
          _maybeShowFirstChatOffer();
        }
      }
    });
    ref.listen<int>(selectedTabProvider, (previous, next) {
      if (next == AppTab.chat) {
        if (!ref.read(chatFocusedProvider)) _maybeShowFirstChatOffer();
        return;
      }
      unawaited(ref.read(readAloudProvider).stop());
      if (_voice.isRecording) unawaited(_voice.stop());
      unawaited(_voice.stopPlayback());
    });

    final messages = ref.watch(_messages);
    final api = ref.watch(workerApiProvider);
    final noticeSeen = ref.watch(firstUseNoticeSeenProvider);
    final liveCallEnabled = ref.watch(liveCallEnabledProvider);
    final focused = ref.watch(chatFocusedProvider);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final use24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final showNotice = !_noticeDismissed && noticeSeen.valueOrNull == false;
    final width = MediaQuery.sizeOf(context).width;
    final gutter = width > _maxContentWidth + 32
        ? (width - _maxContentWidth) / 2
        : 16.0;

    return ListenableBuilder(
      listenable: _voice,
      builder: (context, _) {
        final idle = !_busy && !_voice.isRecording && !_voice.isUploading;
        final actionsEnabled = idle && (api == null || _chatAllowed);
        final showVoiceControls = api != null && !_voice.hasPending;
        final chatOpen = api == null || _chatAllowed;
        final isEmptyLanding =
            !focused && messages.isEmpty && _pending.isEmpty && !_busy;
        final showStarters =
            chatOpen &&
            !focused &&
            !_busy &&
            _pending.isEmpty &&
            !_voice.hasPending &&
            !_voice.isRecording &&
            messages.every((m) => !m.fromUser);
        final followUps = _followUps(messages);
        final canNewChat = api != null && _chatAllowed && idle;
        final canContinueLast =
            api != null &&
            _chatAllowed &&
            idle &&
            _conversationId == null &&
            _pending.isEmpty;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _menu.bind(
            newChat: _newChat,
            continueLast: () {
              final current = ref.read(workerApiProvider);
              if (current != null) unawaited(_continueLastChat(current));
            },
            canNewChat: canNewChat,
            canContinueLast: canContinueLast,
          );
        });

        final timelineItems = _buildTimelineItems(
          messages,
          use24Hour: use24Hour,
        );
        final reduceMotion = MediaQuery.disableAnimationsOf(context);
        final ambientMotion = ref.watch(ambientMotionProvider);
        final sub = ref.watch(subscriptionControllerProvider);
        final billingStatus = sub.status;
        final safetySuppressed = billingStatus?.safetySuppressed == true;
        final creditsBalance = billingStatus?.usage?.credits;
        final isLowBalance =
            api != null &&
            billingStatus != null &&
            billingStatus.creditsEnabled &&
            !safetySuppressed &&
            creditsBalance != null &&
            ((billingStatus.isPro &&
                    creditsBalance.totalAvailable > 0 &&
                    creditsBalance.totalAvailable < 10) ||
                (!billingStatus.isPro &&
                    creditsBalance.totalAvailable >= 1 &&
                    creditsBalance.totalAvailable <= 2));
        if (!isLowBalance) {
          _lowBalanceHintActive = false;
        } else if (!_lowBalanceHintActive && !sub.lowBalanceHintShown) {
          sub.markLowBalanceHintShown();
          _lowBalanceHintActive = true;
        }

        final hasCrisisOnScreen = messages.any(
          (m) => !m.fromUser && m.details?['crisis'] == true,
        );

        return Column(
          children: [
            Expanded(
              child: AnimatedSwitcher(
                duration: reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 240),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) =>
                    softSwitcherTransition(
                      child,
                      animation,
                      beginOffset: const Offset(0, 0.03),
                      beginScale: 0.985,
                    ),
                child: isEmptyLanding
                    ? LayoutBuilder(
                        key: const ValueKey('chat-empty-landing'),
                        builder: (context, constraints) => SingleChildScrollView(
                          key: const Key('chat-feed'),
                          padding: EdgeInsets.fromLTRB(gutter, 16, gutter, 16),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minHeight: (constraints.maxHeight - 32).clamp(
                                0.0,
                                double.infinity,
                              ),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                RevealTransition(
                                  visible: showNotice,
                                  child: showNotice
                                      ? Padding(
                                          key: const ValueKey('notice-landing'),
                                          padding: const EdgeInsets.only(
                                            bottom: 20,
                                          ),
                                          child: FirstUseNoticeCard(
                                            signedIn: api != null,
                                            onDismiss: _dismissNotice,
                                          ),
                                        )
                                      : const SizedBox.shrink(),
                                ),
                                const CreditsIntroCard(),
                                const Center(
                                  child: CompanionMark(size: 56),
                                ),
                                const SizedBox(height: 16),
                                Text(
                                  'What’s on your heart?',
                                  key: const Key('home-greeting'),
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.headlineSmall?.copyWith(
                                    color: colors.onSurface,
                                  ),
                                ),
                                _HomeContinueReadingRow(),
                              ],
                            ),
                          ),
                        ),
                      )
                    : Stack(
                        key: const ValueKey('chat-active-feed'),
                        children: [
                          ListView(
                            key: const Key('chat-feed'),
                            controller: _scroll,
                            padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 20),
                            children: [
                              RevealTransition(
                                visible: !focused && showNotice,
                                child: !focused && showNotice
                                    ? Padding(
                                        key: const ValueKey('notice-feed'),
                                        padding: const EdgeInsets.only(
                                          bottom: 12,
                                        ),
                                        child: FirstUseNoticeCard(
                                          signedIn: api != null,
                                          onDismiss: _dismissNotice,
                                        ),
                                      )
                                    : const SizedBox.shrink(),
                              ),
                              if (!hasCrisisOnScreen)
                                const CreditsIntroCard(),
                              ...timelineItems,
                              RevealTransition(
                                visible: followUps.isNotEmpty,
                                beginOffset: const Offset(0, 0.05),
                                child: followUps.isNotEmpty
                                    ? Padding(
                                        key: ValueKey(
                                          'followups-${followUps.length}',
                                        ),
                                        padding: const EdgeInsets.only(top: 12),
                                        child: _SuggestionCarousel(
                                          key: const Key('followup-carousel'),
                                          label: 'Suggested follow-up questions',
                                          suggestions: followUps,
                                          enabled: actionsEnabled,
                                          onSelected: _sendSuggestion,
                                        ),
                                      )
                                    : const SizedBox.shrink(),
                              ),
                              RevealTransition(
                                visible: _busy && !_voice.isRecording,
                                alignment: AlignmentDirectional.centerStart,
                                child: _busy && !_voice.isRecording
                                    ? Padding(
                                        key: const ValueKey('waiting-glow'),
                                        padding: const EdgeInsets.only(top: 16),
                                        child: Align(
                                          alignment:
                                              AlignmentDirectional.centerStart,
                                          child: _WaitingGlow(
                                            stage: _chatStage,
                                            stalled: _waitingStalled,
                                            onCancel: _streamCancel != null
                                                ? _cancelTextReply
                                                : null,
                                            onStopWaiting: _waitingPending == null
                                                ? null
                                                : () => _stopWaiting(
                                                    _waitingPending!,
                                                  ),
                                          ),
                                        ),
                                      )
                                    : const SizedBox.shrink(),
                              ),
                            ],
                          ),
                          Positioned(
                            bottom: 12,
                            left: 0,
                            right: 0,
                            child: Center(
                              child: RevealTransition(
                                visible: _showScrollToBottom,
                                beginOffset: const Offset(0, 0.25),
                                child: _showScrollToBottom
                                    ? PressScale(
                                        key: const ValueKey('scroll-pill'),
                                        child: FloatingDrift(
                                          enabled: ambientMotion,
                                          amplitude: 2.2,
                                          horizontalAmplitude: 0.6,
                                          period: const Duration(
                                            milliseconds: 2600,
                                          ),
                                          child: FilledButton.tonalIcon(
                                            key: const Key(
                                              'chat-scroll-to-bottom',
                                            ),
                                            onPressed: () =>
                                                _scrollToEnd(force: true),
                                            icon: const Icon(
                                              Icons.arrow_downward,
                                              size: 16,
                                            ),
                                            label: const Text('Jump to newest'),
                                            style: FilledButton.styleFrom(
                                              backgroundColor:
                                                  colors.surfaceContainerHighest,
                                              foregroundColor: colors.primary,
                                              elevation: 3,
                                              shadowColor: colors.shadow
                                                  .withValues(alpha: 0.3),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 16,
                                                    vertical: 8,
                                                  ),
                                            ),
                                          ),
                                        ),
                                      )
                                    : const SizedBox.shrink(),
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
            ),
            // No strip or divider: the input floats on the page.
            Padding(
              padding: EdgeInsets.fromLTRB(gutter, 6, gutter, 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  RevealTransition(
                    visible: api != null && _voice.isRecording,
                    child: api != null && _voice.isRecording
                        ? _RecordingStatus(
                            key: const ValueKey('recording-status'),
                            label:
                                'Recording ${_voice.elapsedLabel} · '
                                '${_voice.remainingLabel} left',
                          )
                        : const SizedBox.shrink(),
                  ),
                  RevealTransition(
                    visible: api != null && _voice.hasPending,
                    child: api != null && _voice.hasPending
                        ? Padding(
                            key: const ValueKey('pending-voice'),
                            padding: const EdgeInsets.only(bottom: 10),
                            child: _PendingVoiceNote(
                              busy: _busy,
                              playback: _voice.playback,
                              playbackError: _voice.playbackError,
                              onTogglePlayback: () =>
                                  unawaited(_previewVoice(_voice.togglePlayback)),
                              onReplay: () =>
                                  unawaited(_previewVoice(_voice.replay)),
                              onSend: () => _sendVoice(api),
                              onDiscard: _discardVoice,
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                  RevealTransition(
                    visible: showStarters && _activeStarters.isNotEmpty,
                    beginOffset: const Offset(0, 0.06),
                    child: showStarters && _activeStarters.isNotEmpty
                        ? Padding(
                            key: const ValueKey('starters-wrap'),
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _SuggestionCarousel(
                              key: const Key('starter-carousel'),
                              label: 'Starter questions',
                              suggestions: _activeStarters,
                              enabled: actionsEnabled,
                              scrollController: _starterScroll,
                              onInteract: _markStarterInteracted,
                              onSelected: (s) {
                                _markStarterInteracted();
                                unawaited(_sendSuggestion(s));
                              },
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                  RevealTransition(
                    visible: api != null && _mediaQuotaNotice != null,
                    child: api != null && _mediaQuotaNotice != null
                        ? Padding(
                            key: const ValueKey('media-quota'),
                            padding: const EdgeInsets.only(bottom: 10),
                            child: _MediaQuotaCard(
                              key: const Key('media-limit-card'),
                              message: quotaLimitMessage(
                                _mediaQuotaNotice!,
                                use24Hour: use24Hour,
                              ),
                              upgradeLabel:
                                  _mediaQuotaNotice!.code == 'credits_exhausted'
                                  ? 'Upgrade to Companion Plus'
                                  : 'Upgrade',
                              onUpgrade:
                                  _mediaQuotaNotice!.plan == 'free' &&
                                      _mediaQuotaNotice!.offerEligible &&
                                      !safetySuppressed
                                  ? () => unawaited(
                                      showCompanionPlusPaywall(
                                        context,
                                        source: 'limit',
                                      ),
                                    )
                                  : null,
                              onBuyCredits:
                                  _mediaQuotaNotice!.code ==
                                          'credits_exhausted' &&
                                      _mediaQuotaNotice!.packsAvailable &&
                                      !safetySuppressed
                                  ? () => unawaited(
                                      showCreditPackSheet(
                                        context,
                                        source: 'limit',
                                      ),
                                    )
                                  : null,
                              onHelp: () =>
                                  unawaited(showHelpAndResourcesDialog(context)),
                              onDismiss: () =>
                                  setState(() => _mediaQuotaNotice = null),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                  RevealTransition(
                    visible: _lowBalanceHintActive && creditsBalance != null,
                    child: _lowBalanceHintActive && creditsBalance != null
                        ? Padding(
                            key: const Key('low-balance-credits-hint'),
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.info_outline,
                                  size: 16,
                                  color: colors.onSurfaceVariant,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    '${creditsBalance.totalAvailable} '
                                    '${creditsBalance.totalAvailable == 1 ? 'credit' : 'credits'} left',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                                if (canShowCreditPackSheet(sub))
                                  TextButton(
                                    key: const Key('low-balance-buy-credits'),
                                    onPressed: () {
                                      setState(
                                        () => _lowBalanceHintActive = false,
                                      );
                                      unawaited(
                                        showCreditPackSheet(
                                          context,
                                          source: 'low_balance',
                                        ),
                                      );
                                    },
                                    style: TextButton.styleFrom(
                                      minimumSize: const Size(0, 32),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                      ),
                                    ),
                                    child: const Text('Get more'),
                                  ),
                                IconButton(
                                  key: const Key('low-balance-dismiss'),
                                  tooltip: 'Dismiss hint',
                                  onPressed: () => setState(
                                    () => _lowBalanceHintActive = false,
                                  ),
                                  icon: const Icon(Icons.close, size: 16),
                                  constraints: const BoxConstraints(
                                    minWidth: 32,
                                    minHeight: 32,
                                  ),
                                  padding: EdgeInsets.zero,
                                ),
                              ],
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                  _ComposerBox(
                    controller: _composer,
                    focusNode: _composerFocus,
                    sendEnabled: actionsEnabled,
                    callAvailable: liveCallEnabled,
                    callEnabled: idle,
                    ambientMotion: ambientMotion,
                    onSend: _send,
                    onCall: () => _openLiveCall(autoStart: true),
                    leading: showVoiceControls && focused
                        ? _PhotoSourceMenu(
                            key: const ValueKey('photo-source-menu'),
                            enabled: actionsEnabled,
                            onSelected: (source) => _photo(api, source),
                          )
                        : null,
                    trailing: showVoiceControls
                        ? PressScale(
                            child: IconButton(
                              tooltip: _voice.isRecording
                                  ? 'Stop recording'
                                  : 'Record voice note',
                              onPressed: _voice.isRecording
                                  ? _stopRecording
                                  : actionsEnabled
                                  ? _record
                                  : null,
                              color: _voice.isRecording
                                  ? colors.error
                                  : colors.onSurfaceVariant,
                              icon: AnimatedSwitcher(
                                duration: reduceMotion
                                    ? Duration.zero
                                    : const Duration(milliseconds: 160),
                                transitionBuilder: (child, anim) =>
                                    ScaleTransition(scale: anim, child: child),
                                child: Icon(
                                  _voice.isRecording
                                      ? Icons.stop_circle_outlined
                                      : Icons.mic_none_rounded,
                                  key: ValueKey(_voice.isRecording),
                                ),
                              ),
                            ),
                          )
                        : null,
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// WhatsApp-style date separator pill for local calendar days.
class _DateSeparator extends StatelessWidget {
  const _DateSeparator({required this.label, super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: colors.surfaceContainerHigh.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: colors.onSurfaceVariant,
              fontWeight: FontWeight.w500,
              letterSpacing: 0.2,
            ),
          ),
        ),
      ),
    );
  }
}

/// Light green used for the waiting pulse and active reply reaction accent.
Color _softGreen(ColorScheme colors) => colors.brightness == Brightness.dark
    ? const Color(0xFF7FC8A0)
    : const Color(0xFF8FD3AE);

/// Small, polished indicator rendered directly in the assistant reply area
/// while waiting, then replaced cleanly by streamed/completed text with no
/// layout shift or prolonged animation.
class _WaitingGlow extends StatefulWidget {
  const _WaitingGlow({
    this.stage,
    this.stalled = false,
    this.onCancel,
    this.onStopWaiting,
  });

  final ChatStage? stage;
  final bool stalled;
  final VoidCallback? onCancel;
  final VoidCallback? onStopWaiting;

  @override
  State<_WaitingGlow> createState() => _WaitingGlowState();
}

class _WaitingGlowState extends State<_WaitingGlow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller
        ..stop()
        ..value = 0.5;
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final green = _softGreen(colors);
    final stageLabel = switch (widget.stage) {
      ChatStage.preparing => 'Preparing your reply…',
      ChatStage.generating => 'Writing your reply…',
      null => null,
    };
    final indicator = AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = Curves.easeInOut.transform(_controller.value);
        return SizedBox(
          height: 28,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                key: const Key('chat-waiting-bead'),
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  border: Border.all(color: green.withValues(alpha: 0.65)),
                  boxShadow: [
                    BoxShadow(
                      color: green.withValues(alpha: 0.28 + 0.35 * t),
                      blurRadius: 6 + 8 * t,
                      spreadRadius: 1 + 2 * t,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                width: 56,
                height: 6,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(3),
                  gradient: LinearGradient(
                    colors: [
                      green.withValues(alpha: 0.14 + 0.22 * t),
                      green.withValues(alpha: 0.42 - 0.18 * t),
                      green.withValues(alpha: 0.12 + 0.18 * t),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );

    return Semantics(
      key: const Key('chat-waiting'),
      label: widget.stalled
          ? 'Companion is replying. Taking longer than usual.'
          : 'Companion is replying',
      liveRegion: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ExcludeSemantics(child: indicator),
          if (widget.stalled) ...[
            const SizedBox(width: 10),
            Flexible(
              child: ExcludeSemantics(
                child: Text(
                  'Taking longer than usual.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            if (widget.onStopWaiting != null)
              TextButton(
                key: const Key('chat-stop-waiting'),
                onPressed: widget.onStopWaiting,
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                child: const Text('Stop waiting'),
              ),
          ] else if (stageLabel != null) ...[
            const SizedBox(width: 10),
            Flexible(
              child: ExcludeSemantics(
                child: Text(
                  stageLabel,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            if (widget.onCancel != null)
              TextButton(
                onPressed: widget.onCancel,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  minimumSize: const Size(48, 48),
                ),
                child: const Text('Cancel reply'),
              ),
          ],
        ],
      ),
    );
  }
}

/// Always-visible Share and three-dot overflow actions on each completed
/// assistant reply, plus active Like/Dislike or Stop-reading indicator.
class _ReplyActionBar extends ConsumerWidget {
  const _ReplyActionBar({
    required this.replyId,
    required this.text,
    required this.citations,
    required this.onMore,
  });

  final String replyId;
  final String text;
  final List<ReplyCitation> citations;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = Theme.of(context).colorScheme;
    final rating =
        ref.watch(replyRatingsProvider.select((m) => m[replyId])) ??
        ReplyRating.none;
    final reader = ref.watch(readAloudProvider);
    final playing = reader.isPlaying(replyId);
    final buttonStyle = IconButton.styleFrom(
      foregroundColor: colors.onSurfaceVariant,
      highlightColor: _softGreen(colors).withValues(alpha: 0.35),
      minimumSize: const Size(44, 44),
      visualDensity: VisualDensity.compact,
    );

    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final animDuration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 180);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        PressScale(
          child: IconButton(
            key: Key('reply-share-$replyId'),
            tooltip: 'Share',
            iconSize: 19,
            style: buttonStyle,
            onPressed: () => unawaited(
              ReplyActions.shareReply(context, text: text, citations: citations),
            ),
            icon: const Icon(Icons.share_outlined),
          ),
        ),
        PressScale(
          child: IconButton(
            key: Key('reply-more-$replyId'),
            tooltip: 'More actions',
            iconSize: 20,
            style: buttonStyle,
            onPressed: onMore,
            icon: const Icon(Icons.more_horiz),
          ),
        ),
        AnimatedSwitcher(
          duration: animDuration,
          transitionBuilder: (child, anim) =>
              ScaleTransition(scale: anim, child: child),
          child: rating == ReplyRating.none
              ? const SizedBox.shrink()
              : Semantics(
                  key: ValueKey('rating-badge-$rating'),
                  toggled: true,
                  child: PressScale(
                    child: IconButton(
                      key: Key('reply-rating-$replyId'),
                      tooltip: rating == ReplyRating.like
                          ? 'Remove like'
                          : 'Remove dislike',
                      iconSize: 18,
                      style: IconButton.styleFrom(
                        foregroundColor: colors.primary,
                        backgroundColor:
                            _softGreen(colors).withValues(alpha: 0.25),
                        minimumSize: const Size(44, 44),
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () {
                        final notifier = ref.read(
                          replyRatingsProvider.notifier,
                        );
                        notifier.state = toggleReplyRating(
                          notifier.state,
                          replyId,
                          rating,
                        );
                      },
                      icon: Icon(
                        rating == ReplyRating.like
                            ? Icons.thumb_up
                            : Icons.thumb_down,
                      ),
                    ),
                  ),
                ),
        ),
        AnimatedSwitcher(
          duration: animDuration,
          transitionBuilder: (child, anim) =>
              ScaleTransition(scale: anim, child: child),
          child: !playing
              ? const SizedBox.shrink()
              : PressScale(
                  key: const ValueKey('stop-speak-badge'),
                  child: IconButton(
                    key: Key('reply-stop-speak-$replyId'),
                    tooltip: 'Stop reading aloud',
                    iconSize: 19,
                    style: IconButton.styleFrom(
                      foregroundColor: colors.primary,
                      backgroundColor:
                          _softGreen(colors).withValues(alpha: 0.25),
                      minimumSize: const Size(44, 44),
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => unawaited(reader.stop()),
                    icon: const Icon(Icons.stop_rounded),
                  ),
                ),
        ),
      ],
    );
  }
}

/// Shown under a message that was not answered: what happened and the one
/// obvious next step.
class _SendFailedRow extends StatelessWidget {
  const _SendFailedRow({
    required this.message,
    required this.onRetry,
    required this.onRemove,
    this.isQuotaError = false,
    this.onHelp,
    this.upgradeLabel = 'Upgrade',
    this.onUpgrade,
    this.onBuyCredits,
    super.key,
  });

  final String message;
  final bool isQuotaError;
  final VoidCallback? onRetry;
  final VoidCallback onRemove;
  final VoidCallback? onHelp;
  final String upgradeLabel;
  final VoidCallback? onUpgrade;
  final VoidCallback? onBuyCredits;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final body = Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 4,
      children: [
        Icon(Icons.error_outline, size: 18, color: colors.error),
        Semantics(
          liveRegion: true,
          child: Text(
            'Not sent. $message',
            style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
          ),
        ),
        if (onUpgrade != null)
          TextButton(
            key: const Key('chat-limit-upgrade'),
            onPressed: onUpgrade,
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            child: Text(upgradeLabel),
          ),
        if (onBuyCredits != null)
          TextButton(
            key: const Key('chat-limit-buy-credits'),
            onPressed: onBuyCredits,
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            child: const Text('Buy credits'),
          ),
        if (onHelp != null)
          TextButton(
            key: const Key('chat-limit-help'),
            onPressed: onHelp,
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            child: const Text('Help & resources'),
          ),
        TextButton.icon(
          key: const Key('chat-retry'),
          onPressed: onRetry,
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('Retry'),
        ),
        IconButton(
          key: const Key('chat-remove-failed'),
          tooltip: 'Remove unsent message',
          onPressed: onRemove,
          icon: const Icon(Icons.close, size: 18),
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        ),
      ],
    );
    if (!isQuotaError) {
      return Padding(padding: const EdgeInsets.only(top: 4), child: body);
    }
    return Container(
      key: const Key('chat-limit-card'),
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 4),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: body,
    );
  }
}

class _MediaQuotaCard extends StatelessWidget {
  const _MediaQuotaCard({
    required this.message,
    required this.onHelp,
    required this.onDismiss,
    this.upgradeLabel = 'Upgrade',
    this.onUpgrade,
    this.onBuyCredits,
    super.key,
  });

  final String message;
  final String upgradeLabel;
  final VoidCallback? onUpgrade;
  final VoidCallback? onBuyCredits;
  final VoidCallback onHelp;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 6, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(
                    Icons.error_outline,
                    size: 18,
                    color: colors.error,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      message,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurface,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  key: const Key('media-limit-dismiss'),
                  tooltip: 'Dismiss limit message',
                  onPressed: onDismiss,
                  icon: const Icon(Icons.close, size: 18),
                  constraints: const BoxConstraints(
                    minWidth: 40,
                    minHeight: 40,
                  ),
                ),
              ],
            ),
            Wrap(
              spacing: 4,
              children: [
                if (onUpgrade != null)
                  TextButton(
                    key: const Key('media-limit-upgrade'),
                    onPressed: onUpgrade,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    child: Text(upgradeLabel),
                  ),
                if (onBuyCredits != null)
                  TextButton(
                    key: const Key('media-limit-buy-credits'),
                    onPressed: onBuyCredits,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    child: const Text('Buy credits'),
                  ),
                TextButton(
                  key: const Key('media-limit-help'),
                  onPressed: onHelp,
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                  child: const Text('Help & resources'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Live recording line above the composer: a red dot and elapsed/remaining.
class _RecordingStatus extends StatelessWidget {
  const _RecordingStatus({required this.label, super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 0, 6, 10),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: colors.error,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              key: const Key('voice-recording-status'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurface,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PhotoSourceMenu extends StatelessWidget {
  const _PhotoSourceMenu({
    required this.enabled,
    required this.onSelected,
    super.key,
  });

  final bool enabled;
  final ValueChanged<ImageSource> onSelected;

  @override
  Widget build(BuildContext context) => PopupMenuButton<ImageSource>(
    tooltip: 'Study a Bible photo',
    enabled: enabled,
    onSelected: onSelected,
    icon: const Icon(Icons.add_photo_alternate_outlined),
    itemBuilder: (_) => const [
      PopupMenuItem(value: ImageSource.camera, child: Text('Take a photo')),
      PopupMenuItem(value: ImageSource.gallery, child: Text('Choose a photo')),
    ],
  );
}

/// Review step for a stopped voice note: nothing uploads until Send is tapped.
class _PendingVoiceNote extends StatelessWidget {
  const _PendingVoiceNote({
    required this.busy,
    required this.onSend,
    required this.onDiscard,
    required this.onTogglePlayback,
    required this.onReplay,
    this.playback = VoiceNotePlayback.stopped,
    this.playbackError,
  });

  final bool busy;
  final VoidCallback onSend;
  final VoidCallback onDiscard;
  final VoidCallback onTogglePlayback;
  final VoidCallback onReplay;
  final VoiceNotePlayback playback;
  final String? playbackError;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      key: const Key('pending-voice-note'),
      color: colors.secondaryContainer,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.graphic_eq, color: colors.onSecondaryContainer),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Voice note ready',
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          color: colors.onSecondaryContainer,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        playbackError ??
                            'Listen back, then send it or discard it.',
                        key: const Key('voice-note-hint'),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: playbackError == null
                              ? colors.onSecondaryContainer
                              : colors.error,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Row(
              children: [
                IconButton.filledTonal(
                  key: const Key('voice-note-play'),
                  tooltip: playback == VoiceNotePlayback.playing
                      ? 'Pause voice note'
                      : 'Play voice note',
                  onPressed: busy ? null : onTogglePlayback,
                  icon: Icon(
                    playback == VoiceNotePlayback.playing
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                  ),
                ),
                IconButton(
                  key: const Key('voice-note-replay'),
                  tooltip: 'Replay voice note',
                  onPressed: busy ? null : onReplay,
                  icon: const Icon(Icons.replay_rounded),
                ),
                const Spacer(),
                TextButton(
                  onPressed: busy ? null : onDiscard,
                  child: const Text('Discard'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: busy ? null : onSend,
                  child: const Text('Send'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The one input: a lightweight multiline field with a clear focus ring and a
/// single action at its right edge. Empty (after trimming): Talk, which opens
/// the call screen. Any text: Send. Enter inserts a new line; only the
/// visible button sends.
class _ComposerBox extends StatefulWidget {
  const _ComposerBox({
    required this.controller,
    required this.focusNode,
    required this.sendEnabled,
    required this.callAvailable,
    required this.callEnabled,
    required this.onSend,
    required this.onCall,
    this.ambientMotion = false,
    this.leading,
    this.trailing,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool sendEnabled;

  /// The build offers Live Call (pilot flag); otherwise the button is Send.
  final bool callAvailable;
  final bool callEnabled;
  final bool ambientMotion;
  final VoidCallback onSend;
  final VoidCallback onCall;

  /// Attachments (Bible photo) in focused Chat.
  final Widget? leading;

  /// Voice note, just before the action button.
  final Widget? trailing;

  @override
  State<_ComposerBox> createState() => _ComposerBoxState();
}

class _ComposerBoxState extends State<_ComposerBox> {
  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocus);
  }

  @override
  void didUpdateWidget(_ComposerBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_onFocus);
      widget.focusNode.addListener(_onFocus);
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocus);
    super.dispose();
  }

  void _onFocus() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final focused = widget.focusNode.hasFocus;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final motion = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 160);
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: widget.controller,
      builder: (context, value, _) {
        final hasText = value.text.trim().isNotEmpty;
        final isCall = !hasText && widget.callAvailable;
        final enabled = isCall ? widget.callEnabled : widget.sendEnabled;
        return AnimatedContainer(
          key: const Key('chat-composer'),
          duration: motion,
          constraints: const BoxConstraints(minHeight: 52),
          decoration: BoxDecoration(
            color: theme.brightness == Brightness.dark
                ? colors.surfaceContainer
                : colors.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(26),
            border: Border.all(
              color: focused ? colors.primary : colors.outlineVariant,
              width: focused ? 1.6 : 1,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              AnimatedSwitcher(
                duration: motion,
                transitionBuilder: (child, anim) =>
                    ScaleTransition(scale: anim, child: child),
                child: widget.leading != null
                    ? Padding(
                        key: const ValueKey('leading-visible'),
                        padding: const EdgeInsets.only(left: 2, bottom: 2),
                        child: PressScale(child: widget.leading!),
                      )
                    : const SizedBox.shrink(),
              ),
              Expanded(
                child: TextField(
                  controller: widget.controller,
                  focusNode: widget.focusNode,
                  maxLength: 4000,
                  minLines: 1,
                  maxLines: 6,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  textCapitalization: TextCapitalization.sentences,
                  style: theme.textTheme.bodyLarge,
                  decoration: InputDecoration(
                    hintText: 'Ask anything…',
                    hintStyle: theme.textTheme.bodyLarge?.copyWith(
                      color: colors.onSurfaceVariant.withValues(alpha: 0.8),
                    ),
                    filled: false,
                    isDense: true,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    disabledBorder: InputBorder.none,
                    contentPadding: EdgeInsets.fromLTRB(
                      widget.leading != null ? 2 : 18,
                      15,
                      4,
                      15,
                    ),
                    counterText: '',
                  ),
                ),
              ),
              if (widget.trailing != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: widget.trailing,
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(2, 4, 4, 4),
                child: Semantics(
                  label: isCall ? 'Start voice conversation' : 'Send message',
                  child: PressScale(
                    enabled: enabled,
                    child: FloatingDrift(
                      enabled: widget.ambientMotion && isCall && enabled,
                      amplitude: 2.0,
                      horizontalAmplitude: 0.8,
                      period: const Duration(milliseconds: 2600),
                      child: IconButton.filled(
                        key: const Key('composer-action'),
                        tooltip: isCall
                            ? 'Start voice conversation'
                            : 'Send message',
                        onPressed: !enabled
                            ? null
                            : isCall
                            ? widget.onCall
                            : widget.onSend,
                        style: IconButton.styleFrom(
                          minimumSize: const Size.square(44),
                          fixedSize: const Size.square(44),
                          disabledBackgroundColor: colors.onSurface.withValues(
                            alpha: 0.10,
                          ),
                        ),
                        icon: AnimatedSwitcher(
                          duration: motion,
                          transitionBuilder: (child, animation) =>
                              ScaleTransition(scale: animation, child: child),
                          child: isCall
                              ? TalkWaveIcon(
                                  key: const ValueKey('talk'),
                                  size: 22,
                                  animate: widget.ambientMotion && enabled,
                                )
                              : const Icon(
                                  Icons.arrow_upward_rounded,
                                  key: ValueKey('send'),
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// A compact, horizontally scrolling row of question chips. Tapping one
/// sends it like a typed message.
class _SuggestionCarousel extends StatelessWidget {
  const _SuggestionCarousel({
    required this.label,
    required this.suggestions,
    required this.enabled,
    required this.onSelected,
    this.scrollController,
    this.onInteract,
    super.key,
  });

  final String label;
  final List<ChatSuggestion> suggestions;
  final bool enabled;
  final ValueChanged<ChatSuggestion> onSelected;
  final ScrollController? scrollController;
  final VoidCallback? onInteract;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      label: label,
      child: SizedBox(
        height: 44,
        child: Listener(
          onPointerDown: (_) => onInteract?.call(),
          child: NotificationListener<ScrollNotification>(
            onNotification: (_) {
              onInteract?.call();
              return false;
            },
            child: SingleChildScrollView(
              controller: scrollController,
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var index = 0; index < suggestions.length; index++) ...[
                    if (index > 0) const SizedBox(width: 8),
                    PressScale(
                      enabled: enabled,
                      child: ActionChip(
                        key: Key('suggestion-${suggestions[index].id}'),
                        label: Text(suggestions[index].text),
                        onPressed: enabled
                            ? () => onSelected(suggestions[index])
                            : null,
                        side: BorderSide(
                          color: colors.outlineVariant.withValues(alpha: 0.7),
                        ),
                        backgroundColor: Colors.transparent,
                        labelStyle: TextStyle(color: colors.onSurface),
                        shape: const StadiumBorder(),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HomeContinueReadingRow extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(bibleRepositoryProvider);
    final sync = ref.watch(bibleSyncProvider);
    final lastRead = sync.lastRead;
    if (!repo.isFeatureVisible || lastRead == null) {
      return const SizedBox.shrink();
    }
    final versionId = lastRead.versionId ?? 'BSB';
    final version = repo.catalog?.versionById(versionId);
    final bookName = version?.bookById(lastRead.book)?.name ?? lastRead.book;
    final abbr = version?.abbreviation ?? versionId;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accent = CompanionTheme.scriptureAccent(context);

    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Center(
        child: PressScale(
          child: InkWell(
            key: const Key('home-continue-reading'),
            borderRadius: BorderRadius.circular(CompanionTheme.radiusMd),
            onTap: () {
              ref.read(bibleTargetRefProvider.notifier).state = BibleRef(
                versionId: versionId,
                book: lastRead.book,
                chapter: lastRead.chapter,
                verse: lastRead.verse,
              );
              ref.read(selectedTabProvider.notifier).state = AppTab.bible;
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: colors.surfaceContainerLow,
                borderRadius: BorderRadius.circular(CompanionTheme.radiusMd),
                border: Border.all(
                  color: colors.outlineVariant.withValues(alpha: 0.7),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.menu_book_outlined, size: 16, color: accent),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'Continue reading · $bookName ${lastRead.chapter} ($abbr)',
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.onSurface,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: colors.onSurfaceVariant,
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
