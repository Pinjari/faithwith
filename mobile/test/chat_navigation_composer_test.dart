// Top navigation, the single Call/Send composer control, newline behavior,
// back with the keyboard open, and starter/follow-up suggestions. MOCKED:
// fake Worker, fake Live Call session; widget tests only.
import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/chat_suggestions.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/companion_mark.dart';
import 'package:christian_companion_app/features/live_call_screen.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';
import 'support/live_call_fakes.dart';
import 'support/navigation_helpers.dart';

void main() {
  late FakeLiveCallMicrophone microphone;

  Future<_TopicWorker> pumpApp(
    WidgetTester tester, {
    bool liveCall = false,
    bool suggestionIds = false,
    bool noticeSeen = true,
    _TopicWorker? worker,
  }) async {
    final api = worker ?? _TopicWorker();
    microphone = FakeLiveCallMicrophone();
    final controller = LiveCallController(
      transportFactory: FakeLiveCallTransport.new,
      microphone: microphone,
      audio: FakeLiveCallAudioSink(),
      connectTimeout: const Duration(seconds: 1),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          workerApiProvider.overrideWith((ref) => api),
          firstUseNoticeStoreProvider.overrideWith(
            (ref) => InMemoryFirstUseNoticeStore(seen: noticeSeen),
          ),
          liveCallEnabledProvider.overrideWith((ref) => liveCall),
          liveCallControllerProvider.overrideWith((ref) => controller),
          chatSuggestionIdsProvider.overrideWithValue(suggestionIds),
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

  Finder action() => find.byKey(const Key('composer-action'));
  IconButton actionButton(WidgetTester tester) =>
      tester.widget<IconButton>(action());
  String composerText(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  group('top navigation', () {
    testWidgets('no bottom menu; Profile lives in the top-bar menu', (
      tester,
    ) async {
      await pumpApp(tester);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byTooltip('Profile'), findsNothing);
      expect(find.byTooltip('Menu'), findsOneWidget);
      expect(
        find.text('Companion'),
        findsNothing,
      ); // quiet header with no badge or Companion mark
      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).title,
        'Faith With',
      );
      expect(find.bySemanticsLabel('Faith With'), findsNothing);
      expect(find.byKey(const Key('home-greeting')), findsOneWidget);

      await tester.tap(find.byTooltip('Menu'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('floating-nav-menu')), findsOneWidget);
      for (final label in [
        'New chat',
        'Continue last chat',
        'Prayer Journal',
        'Profile',
        'Settings',
      ]) {
        expect(find.text(label).last, findsOneWidget, reason: label);
      }
      // Outside tap dismisses the floating menu (within the 800x600 test viewport).
      await tester.tapAt(const Offset(12, 300));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('floating-nav-menu')), findsNothing);

      // Reopen and dismiss via Back without leaving Home.
      await tester.tap(find.byTooltip('Menu'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('floating-nav-menu')), findsOneWidget);
      final dynamic app = tester.state(find.byType(WidgetsApp));
      expect(await app.didPopRoute(), isTrue);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('floating-nav-menu')), findsNothing);

      await tester.tap(find.byTooltip('Menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Prayer Journal').last);
      await tester.pumpAndSettle();
      expect(find.text('Prayer Journal'), findsOneWidget);

      // Settings opens its own destination (Preferences + Privacy), separate
      // from Profile (Account).
      await openMenuItem(tester, 'Settings');
      expect(find.byKey(const Key('settings-scroll')), findsOneWidget);
      expect(find.text('Preferences').hitTestable(), findsOneWidget);
      expect(find.text('Privacy'), findsOneWidget);

      // Profile shows identity & account actions without duplicated settings.
      await openMenuItem(tester, 'Profile');
      expect(find.byKey(const Key('profile-scroll')), findsOneWidget);
      expect(find.text('Account'), findsOneWidget);
      expect(find.byKey(const Key('settings-voice')), findsNothing);

      // Back from Profile returns to Home, never out of the app.
      expect(await app.didPopRoute(), isTrue);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home-greeting')), findsOneWidget);
      expect(find.byKey(const Key('shell-back-home')), findsNothing);
    });

    testWidgets('Continue last chat is offered only while it applies; New '
        'chat starts a separate conversation', (tester) async {
      final api = await pumpApp(tester);
      await tester.enterText(find.byType(TextField), 'Tell me about prayer');
      await tester.tap(find.byTooltip('Send message'));
      await tester.pumpAndSettle();
      expect(api.conversationIds, [null]);

      await tester.tap(find.byTooltip('Menu'));
      await tester.pumpAndSettle();
      expect(find.text('Continue last chat'), findsNothing);
      await tester.tap(find.text('New chat').last);
      await tester.pumpAndSettle();
      expect(find.text('Tell me about prayer'), findsNothing);

      await tester.enterText(find.byType(TextField), 'A new question');
      await tester.tap(find.byTooltip('Send message'));
      await tester.pumpAndSettle();
      expect(api.conversationIds, [null, null], reason: 'separate thread');
    });

    testWidgets('back with the keyboard open closes the keyboard first', (
      tester,
    ) async {
      await pumpApp(tester);
      await tester.enterText(find.byType(TextField), 'Hello');
      await tester.tap(find.byTooltip('Send message'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('chat-back-home')), findsOneWidget);

      await tester.showKeyboard(find.byType(TextField));
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      final dynamic app = tester.state(find.byType(WidgetsApp));
      expect(await app.didPopRoute(), isTrue);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('chat-back-home')),
        findsOneWidget,
        reason: 'still in the conversation',
      );
      expect(
        tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isFalse,
        reason: 'the keyboard closed instead',
      );

      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(await app.didPopRoute(), isTrue);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('chat-back-home')), findsNothing);
    });
  });

  group('one Call/Send control', () {
    testWidgets('empty or whitespace is Call; text is Send; Call opens the '
        'call screen and starts the microphone', (tester) async {
      final api = await pumpApp(tester, liveCall: true);
      expect(actionButton(tester).tooltip, 'Start voice conversation');
      expect(find.byType(TalkWaveIcon), findsWidgets);
      expect(find.byIcon(Icons.call_rounded), findsNothing);

      await tester.enterText(find.byType(TextField), '   \n  ');
      await tester.pump();
      expect(actionButton(tester).tooltip, 'Start voice conversation');

      await tester.enterText(find.byType(TextField), 'Hi');
      await tester.pump();
      expect(actionButton(tester).tooltip, 'Send message');

      await tester.enterText(find.byType(TextField), '');
      await tester.pump();
      expect(actionButton(tester).tooltip, 'Start voice conversation');
      await tester.tap(action());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(LiveCallScreen), findsOneWidget);
      expect(microphone.starts, 1);
      expect(api.chatCalls, 0);
    });

    testWidgets('without Live Call the control is Send; empty or whitespace '
        'never submits; Enter adds a line', (tester) async {
      final api = await pumpApp(tester);
      expect(actionButton(tester).tooltip, 'Send message');
      await tester.tap(action(), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(api.chatCalls, 0, reason: 'empty never submits');
      await tester.enterText(find.byType(TextField), '  \n ');
      await tester.pump();
      await tester.tap(action(), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(api.chatCalls, 0, reason: 'whitespace never submits');

      await tester.enterText(find.byType(TextField), 'Line one\nLine two');
      await tester.testTextInput.receiveAction(TextInputAction.newline);
      await tester.pumpAndSettle();
      expect(api.chatCalls, 0);
      expect(composerText(tester), 'Line one\nLine two');
      await tester.tap(action());
      await tester.pumpAndSettle();
      expect(api.chatCalls, 1);
      expect(api.messages.single, 'Line one\nLine two');
      expect(composerText(tester), isEmpty);
    });

    testWidgets('TalkBack label and large-text hint stay explicit', (
      tester,
    ) async {
      await pumpApp(tester, liveCall: true);
      expect(find.bySemanticsLabel('Start voice conversation'), findsWidgets);
      expect(
        tester.widget<TextField>(find.byType(TextField)).decoration!.hintText,
        'Ask anything…',
      );

      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(actionButton(tester).tooltip, 'Start voice conversation');
    });

    testWidgets('reduced motion: the Call/Send swap is instant', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await pumpApp(tester, liveCall: true);
      final switcher = tester.widget<AnimatedSwitcher>(
        find.descendant(of: action(), matching: find.byType(AnimatedSwitcher)),
      );
      expect(switcher.duration, Duration.zero);
    });
  });

  group('suggestions', () {
    test('catalog ids are unique and versioned; follow-ups match topics, '
        'skip asked ones and never appear for safety replies', () {
      final ids = chatSuggestionCatalog.map((s) => s.id).toList();
      expect(ids.toSet().length, ids.length);
      for (final id in ids) {
        expect(id, matches(RegExp(r'^[sf]\.[a-z0-9-]+\.[a-z0-9-]+\.v\d+$')));
      }
      expect(starterSuggestions().length, greaterThanOrEqualTo(4));

      final prayer = followUpSuggestions(
        reply: 'Prayer can begin with a few honest words.',
      );
      expect(prayer.length, inInclusiveRange(1, 3));
      expect(prayer.every((s) => s.topics.contains('prayer')), isTrue);
      final skip = followUpSuggestions(
        reply: 'Prayer can begin with a few honest words.',
        asked: {prayer.first.id},
      );
      expect(skip.map((s) => s.id), isNot(contains(prayer.first.id)));
      expect(
        followUpSuggestions(reply: 'Prayer helps.', safety: true),
        isEmpty,
      );
      expect(followUpSuggestions(reply: 'Here is a fixture.'), isEmpty);
    });

    testWidgets('a starter sends like a typed message and leaves the draft', (
      tester,
    ) async {
      final api = await pumpApp(tester);
      expect(find.byKey(const Key('starter-carousel')), findsOneWidget);
      final firstChipFinder = find
          .descendant(
            of: find.byKey(const Key('starter-carousel')),
            matching: find.byType(ActionChip),
          )
          .first;
      final firstChip = tester.widget<ActionChip>(firstChipFinder);
      final chipText = (firstChip.label as Text).data!;
      await tester.enterText(find.byType(TextField), 'My own draft');
      await tester.tap(firstChipFinder);
      await tester.pumpAndSettle();
      expect(api.messages, [chipText]);
      expect(api.suggestionIds, isEmpty, reason: 'flag off: plain message');
      expect(find.text(chipText), findsOneWidget);
      expect(composerText(tester), 'My own draft');
      expect(find.byKey(const Key('starter-carousel')), findsNothing);
    });

    testWidgets('starters wait for consent', (tester) async {
      await pumpApp(tester, noticeSeen: false);
      expect(find.byKey(const Key('starter-carousel')), findsNothing);
    });

    testWidgets('with the flag, a context-free suggestion carries its id and '
        'falls back to ordinary Chat on a 400', (tester) async {
      final worker = _TopicWorker()
        ..suggestionFailure = DioException(
          requestOptions: RequestOptions(path: '/v1/chat'),
          type: DioExceptionType.badResponse,
          response: Response<dynamic>(
            requestOptions: RequestOptions(path: '/v1/chat'),
            statusCode: 400,
          ),
        );
      final api = await pumpApp(tester, suggestionIds: true, worker: worker);
      final firstChipFinder = find
          .descendant(
            of: find.byKey(const Key('starter-carousel')),
            matching: find.byType(ActionChip),
          )
          .first;
      final chipKey = tester.widget<ActionChip>(firstChipFinder).key as ValueKey;
      final starterId = (chipKey.value as String).replaceFirst('suggestion-', '');
      final chipText = (tester.widget<ActionChip>(firstChipFinder).label as Text).data!;
      await tester.tap(firstChipFinder);
      await tester.pumpAndSettle();
      expect(api.suggestionIds, [starterId]);
      expect(api.messages, [chipText], reason: 'fallback answered');
      expect(find.textContaining('temporarily unavailable'), findsNothing);
    });

    testWidgets('follow-ups: up to three under a matching reply, none for a '
        'crisis reply; context-bound ones never carry an id', (tester) async {
      final api = await pumpApp(tester, suggestionIds: true);
      await tester.enterText(find.byType(TextField), 'How do I pray?');
      await tester.tap(find.byTooltip('Send message'));
      await tester.pumpAndSettle();
      final carousel = find.byKey(const Key('followup-carousel'));
      expect(carousel, findsOneWidget);
      final chips = find.descendant(
        of: carousel,
        matching: find.byType(ActionChip),
      );
      expect(chips.evaluate().length, inInclusiveRange(1, 3));

      const contextBound = 'f.prayer.short-example.v1';
      await tester.tap(find.byKey(const Key('suggestion-$contextBound')));
      await tester.pumpAndSettle();
      expect(api.messages.last, chatSuggestionById(contextBound)!.text);
      expect(api.suggestionIds, isEmpty);
      expect(api.conversationIds.last, 'test-conversation');

      await tester.enterText(find.byType(TextField), 'crisis');
      await tester.tap(find.byTooltip('Send message'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('followup-carousel')), findsNothing);
    });
  });
}

/// Replies that talk about prayer when asked about it, so topic matching has
/// something real to match; records what was sent.
class _TopicWorker extends FakeWorkerApi {
  final List<String> messages = [];
  final List<String?> conversationIds = [];

  @override
  Future<Json> chat(
    String message, {
    String? conversationId,
    String? mood,
    String? language,
    String? clientTurnId,
  }) async {
    messages.add(message);
    conversationIds.add(conversationId);
    final base = await super.chat(
      message,
      conversationId: conversationId,
      mood: mood,
      language: language,
      clientTurnId: clientTurnId,
    );
    if (base['crisis'] == true) return base;
    final prayer = message.toLowerCase().contains('pray');
    return {
      ...base,
      'reply': prayer
          ? 'Prayer can begin with a few honest words to God.'
          : FakeWorkerApi.normalReply,
    };
  }
}
