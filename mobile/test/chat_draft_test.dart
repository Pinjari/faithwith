import 'dart:async';

import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';
import 'support/navigation_helpers.dart';

void main() {
  Future<FakeWorkerApi> pumpChat(
    WidgetTester tester, {
    _StreamWorker? streaming,
    FakeWorkerApi? worker,
  }) async {
    final api = streaming ?? worker ?? FakeWorkerApi();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          workerApiProvider.overrideWith((ref) => api),
          streamTextChatProvider.overrideWithValue(streaming != null),
          firstUseNoticeStoreProvider.overrideWith(
            (ref) => InMemoryFirstUseNoticeStore(seen: true),
          ),
          onboardingStoreProvider.overrideWith(
            (ref) => InMemoryOnboardingStore(completed: true),
          ),
          onboardingPreferencesStoreProvider.overrideWith(
            (ref) => InMemoryOnboardingPreferencesStore(),
          ),
        ],
        child: const CompanionApp(),
      ),
    );
    await tester.pumpAndSettle();
    return api;
  }

  String composerText(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  testWidgets(
    'Continue last chat restores messages and sends in the same conversation',
    (tester) async {
      final api = _RecentChatWorker();
      await pumpChat(tester, worker: api);
      expect(find.text('Continue last chat'), findsNothing);
      expect(api.recentCalls, 0);
      await openMenuItem(tester, 'Continue last chat');
      expect(api.recentCalls, 1);
      expect(find.text('The earlier reply.'), findsOneWidget);
      await tester.enterText(
        find.byType(TextField),
        'Continue our conversation.',
      );
      await tester.tap(find.byTooltip('Send message'));
      await tester.pumpAndSettle();
      expect(api.sentConversationId, 'saved-conversation');
      expect(find.text('Continue last chat'), findsNothing);
    },
  );

  testWidgets(
    'live reply status shows genuine progress; failures and cancellations '
    'keep the submitted text with Retry and never touch a newer draft',
    (tester) async {
      final api = _StreamWorker();
      await pumpChat(tester, streaming: api);
      const draft = 'A quiet moment today.';
      await tester.enterText(find.byType(TextField), draft);
      await tester.tap(find.byTooltip('Send message'));
      await tester.pump();
      // Immediate: the bubble, an empty field, focused Chat, the waiting bead.
      expect(find.text(draft), findsOneWidget);
      expect(composerText(tester), isEmpty);
      expect(find.byKey(const Key('chat-back-home')), findsOneWidget);
      expect(find.byKey(const Key('top-menu')), findsOneWidget);
      expect(find.byKey(const Key('chat-waiting-bead')), findsOneWidget);
      expect(find.text('Preparing your reply…'), findsOneWidget);
      api.onStage!(ChatStage.generating);
      await tester.pump();
      expect(find.text('Writing your reply…'), findsOneWidget);
      api.completion!.completeError(const ChatStreamError(503));
      await tester.pumpAndSettle();
      expect(find.textContaining('temporarily unavailable'), findsOneWidget);
      expect(find.text(draft), findsOneWidget);
      expect(find.byKey(const Key('chat-waiting-bead')), findsNothing);

      // Retry, then cancel: still kept, no resend.
      await tester.tap(find.byKey(const Key('chat-retry')));
      await tester.pump();
      expect(api.calls, 2);
      await tester.tap(find.text('Cancel reply'));
      await tester.pumpAndSettle();
      expect(api.token!.isCancelled, isTrue);
      expect(find.textContaining('Reply cancelled'), findsOneWidget);
      expect(api.calls, 2, reason: 'a cancellation never resends');

      // A newer draft is never overwritten by a retry or its reply.
      await tester.enterText(find.byType(TextField), 'A newer draft');
      await tester.tap(find.byKey(const Key('chat-retry')));
      await tester.pump();
      expect(api.calls, 3);
      final originalTurnId = api.chatTurnIds.first;
      expect(originalTurnId, isNotNull);
      expect(api.chatTurnIds, List.filled(3, originalTurnId));
      api.completion!.complete({
        'reply': FakeWorkerApi.normalReply,
        'conversationId': 'c1',
      });
      await tester.pumpAndSettle();
      expect(find.text(FakeWorkerApi.normalReply), findsOneWidget);
      expect(find.text(draft), findsOneWidget, reason: 'reconciled, no copy');
      expect(find.byKey(const Key('chat-retry')), findsNothing);
      expect(composerText(tester), 'A newer draft');

      // Back to Home: the Home cards return; there is no bottom menu.
      await tester.tap(find.byKey(const Key('chat-back-home')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('chat-back-home')), findsNothing);
      expect(find.byType(NavigationBar), findsNothing);

      // Visiting Journal keeps the conversation, the reply in flight and
      // the draft.
      await tester.enterText(find.byType(TextField), 'Second question');
      await tester.tap(find.byTooltip('Send message'));
      await tester.pump();
      expect(api.chatTurnIds.last, isNot(originalTurnId));
      await tester.enterText(find.byType(TextField), 'Unsent draft');
      // A reply is in flight (its progress animates), so settle by time.
      await tester.tap(find.byTooltip('Menu'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Prayer Journal').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Prayer Journal'), findsOneWidget);
      expect(api.token!.isCancelled, isFalse);
      api.completion!.complete({
        'reply': 'The second reply.',
        'conversationId': 'c1',
      });
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell-back-home')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('chat-back-home')),
        findsOneWidget,
        reason: 'still the focused conversation',
      );
      await tester.scrollUntilVisible(
        find.text('The second reply.'),
        200,
        scrollable: chatFeedScrollable(),
      );
      expect(find.text('Second question'), findsOneWidget);
      expect(composerText(tester), 'Unsent draft');
      expect(api.calls, 4);
    },
  );

  testWidgets('a failed send keeps the text with Retry; rapid taps send once', (
    tester,
  ) async {
    final api = await pumpChat(tester);
    api.chatFailure = DioException(
      requestOptions: RequestOptions(path: '/v1/chat'),
      type: DioExceptionType.badResponse,
      response: Response<dynamic>(
        requestOptions: RequestOptions(path: '/v1/chat'),
        statusCode: 503,
        data: {'error': 'Service unavailable'},
      ),
    );

    const draft = 'I am grateful for a quiet morning.';
    await tester.enterText(find.byType(TextField), draft);
    final send = find.byTooltip('Send message');
    await tester.tap(send);
    await tester.tap(send, warnIfMissed: false);
    await tester.pumpAndSettle();

    expect(api.chatCalls, 1, reason: 'rapid double tap: once');
    expect(composerText(tester), isEmpty);
    expect(find.text(draft), findsOneWidget);
    expect(find.text(FakeWorkerApi.normalReply), findsNothing);
    expect(find.textContaining('temporarily unavailable'), findsOneWidget);

    api.chatFailure = null;
    await tester.tap(find.byKey(const Key('chat-retry')));
    await tester.pumpAndSettle();
    expect(api.chatCalls, 2);
    expect(find.text(FakeWorkerApi.normalReply), findsOneWidget);
    expect(find.text(draft), findsOneWidget);

    // Enter inserts a new line and never sends; the button sends.
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.textInputAction, TextInputAction.newline);
    expect(field.keyboardType, TextInputType.multiline);
    await tester.enterText(
      find.byType(TextField),
      '3 steps\nfor the next 24 hours',
    );
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pumpAndSettle();
    expect(api.chatCalls, 2);
    expect(composerText(tester), '3 steps\nfor the next 24 hours');
    await tester.tap(find.byTooltip('Send message'));
    await tester.pumpAndSettle();
    expect(api.chatCalls, 3);
    expect(composerText(tester), isEmpty);
    expect(find.text(FakeWorkerApi.normalReply), findsNWidgets(2));

    // Each completed reply exposes Share and the three-dot overflow menu,
    // plus long-press as a shortcut to the same actions.
    expect(find.byTooltip('Share'), findsNWidgets(2));
    expect(find.byTooltip('More actions'), findsNWidgets(2));
    await tester.longPress(find.text(FakeWorkerApi.normalReply).last);
    await tester.pumpAndSettle();
    expect(find.text('Read aloud'), findsOneWidget);
    expect(find.text('Report'), findsOneWidget);
    expect(find.text('Like'), findsOneWidget);
    await tester.tap(find.text('Like'));
    await tester.pumpAndSettle();
    expect(find.text('Remove like'), findsOneWidget);
    await tester.tap(find.text('Dislike'));
    await tester.pumpAndSettle();
    expect(find.text('Remove dislike'), findsOneWidget);
    expect(find.text('Remove like'), findsNothing);
  });
}

class _StreamWorker extends FakeWorkerApi {
  CancelToken? token;
  void Function(ChatStage)? onStage;
  Completer<Json>? completion;
  int calls = 0;

  @override
  Future<Json> streamChat(
    String message, {
    String? conversationId,
    String? mood,
    String? language,
    String? clientTurnId,
    required CancelToken cancelToken,
    required void Function(ChatStage) onStage,
  }) {
    calls++;
    chatTurnIds.add(clientTurnId);
    token = cancelToken;
    this.onStage = onStage;
    completion = Completer<Json>();
    onStage(ChatStage.preparing);
    return Future.any([
      completion!.future,
      cancelToken.whenCancel.then<Json>((error) => throw error),
    ]);
  }
}

class _RecentChatWorker extends FakeWorkerApi {
  int recentCalls = 0;
  String? sentConversationId;

  @override
  Future<Json> recentChat() async {
    recentCalls++;
    return {
      'conversationId': 'saved-conversation',
      'messages': [
        {'role': 'user', 'content': 'My earlier message.'},
        {'role': 'assistant', 'content': 'The earlier reply.'},
      ],
    };
  }

  @override
  Future<Json> chat(
    String message, {
    String? conversationId,
    String? mood,
    String? language,
    String? clientTurnId,
  }) {
    sentConversationId = conversationId;
    return super.chat(
      message,
      conversationId: conversationId,
      mood: mood,
      language: language,
      clientTurnId: clientTurnId,
    );
  }
}
