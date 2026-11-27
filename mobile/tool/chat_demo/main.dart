// MOCKED Chat + Profile demo for screen recordings (2026-11-24 pass).
//
// A fake Worker answers after ~2.5 s with fixed text; nothing reaches a real
// service. Device text-to-speech is real (read-aloud), voice previews show
// their true state in this build (no authentic samples bundled).
//
// Nothing here ships: it lives outside lib/ and is never imported by the app.
// Building it overwrites app-debug.apk; rebuild the real APK afterwards.
import 'dart:async';

import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_voice.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../test/support/fakes.dart';

class _SlowDemoWorker extends FakeWorkerApi {
  @override
  Future<Json> chat(
    String message, {
    String? conversationId,
    String? mood,
    String? language,
    String? clientTurnId,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 2500));
    return {
      'conversationId': 'demo-conversation',
      'reply':
          'MOCKED reply. When you feel anxious, it can help to slow down and '
          'name what is weighing on you. You do not have to carry it alone.',
      'crisis': false,
      'suggestedPrayer': null,
      'citations': <Json>[
        {
          'reference': 'Philippians 4:6',
          'translation': 'BSB',
          'excerpt': 'Be anxious for nothing, but in everything, by prayer '
              'and petition, with thanksgiving, present your requests to God.',
        },
      ],
    };
  }
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    ProviderScope(
      overrides: [
        workerApiProvider.overrideWith((ref) => _SlowDemoWorker()),
        streamTextChatProvider.overrideWithValue(false),
        liveCallEnabledProvider.overrideWith((ref) => true),
        liveCallVoiceStoreProvider.overrideWith(
          (ref) => InMemoryLiveCallVoiceStore(),
        ),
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
}
