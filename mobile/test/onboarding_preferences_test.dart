import 'dart:io';

import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// A Worker that cannot answer: simulates an offline or expired-token start.
class UnreachableWorker extends FakeWorkerApi {
  @override
  Future<Json> profile() async => throw const SocketException('offline');

  @override
  Future<void> saveProfile(Json profile) async =>
      throw const SocketException('offline');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('preferences round-trip through JSON', () {
    final saved = OnboardingPreferences(
      intents: const ['anxiety', 'habit'],
      tradition: 'anglican',
      translation: 'WEB',
      firstThought: 'I want to sleep without dread.',
      savedAt: DateTime.utc(2026, 11, 23, 9, 30),
    );
    final restored = OnboardingPreferences.fromJson(saved.toJson());

    expect(restored.intents, saved.intents);
    expect(restored.tradition, 'anglican');
    expect(restored.translation, 'WEB');
    expect(restored.firstThought, 'I want to sleep without dread.');
    expect(restored.savedAt, saved.savedAt);
    expect(restored.pendingSync, isFalse);
  });

  test('missing or extra JSON fields fall back safely', () {
    final restored = OnboardingPreferences.fromJson(const {});
    expect(restored.intents, isEmpty);
    expect(restored.translation, 'BSB');
    expect(restored.tradition, isNull);
    expect(restored.pendingSync, isFalse);
  });

  test('local record is written before the account sync', () async {
    final store = InMemoryOnboardingPreferencesStore();
    final api = FakeWorkerApi();
    final sync = OnboardingSyncService(store: store, api: api);

    final result = await sync.save(
      const OnboardingPreferences(
        intents: ['confess'],
        tradition: 'catholic',
        translation: 'KJV',
      ),
    );

    expect(store.saves, greaterThanOrEqualTo(1));
    expect(store.value, isNotNull);
    expect(api.savedProfiles, hasLength(1));
    expect(api.savedProfiles.single['denomination'], 'catholic');
    expect(api.savedProfiles.single['preferredTranslation'], 'KJV');
    expect(result.pendingSync, isFalse);
    // Unrelated profile fields are preserved from the current profile.
    expect(api.savedProfiles.single['preferredLanguage'], 'en');
  });

  test(
    'a failed sync stays queued and is retried on the next launch',
    () async {
      final store = InMemoryOnboardingPreferencesStore();
      final offline = UnreachableWorker();

      final queued = await OnboardingSyncService(store: store, api: offline)
          .save(
            const OnboardingPreferences(
              intents: ['scripture'],
              tradition: 'protestant',
              translation: 'BSB',
            ),
          );
      expect(
        queued.pendingSync,
        isTrue,
        reason: 'the local record is saved but still owed to the account',
      );

      // A later launch with a working connection flushes the queue.
      final api = FakeWorkerApi();
      await OnboardingSyncService(store: store, api: api).flush();
      expect(api.savedProfiles, hasLength(1));
      expect(api.savedProfiles.single['denomination'], 'protestant');
      expect(store.value?.pendingSync, isFalse);
    },
  );

  test('flush is a no-op when nothing is queued', () async {
    final store = InMemoryOnboardingPreferencesStore();
    final api = FakeWorkerApi();
    await OnboardingSyncService(store: store, api: api).flush();
    expect(api.savedProfiles, isEmpty);
  });

  test('offline-first installs never claim a sync they cannot make', () async {
    final store = InMemoryOnboardingPreferencesStore();
    final result = await OnboardingSyncService(
      store: store,
      api: null,
    ).save(const OnboardingPreferences(intents: ['habit']));
    expect(result.pendingSync, isFalse);
    expect(store.value?.intents, ['habit']);
  });

  test('tradition pills map onto the profile vocabulary', () {
    expect(OnboardingSyncService.denominationFor('protestant'), 'protestant');
    expect(OnboardingSyncService.denominationFor('catholic'), 'catholic');
    expect(OnboardingSyncService.denominationFor('orthodox'), 'orthodox');
    expect(OnboardingSyncService.denominationFor('anglican'), 'anglican');
    expect(OnboardingSyncService.denominationFor('exploring'), 'general');
    expect(OnboardingSyncService.denominationFor(null), 'general');
  });

  test('file store writes and reads the record', () async {
    // path_provider is unavailable under `flutter test`, so this exercises the
    // in-memory fallback path: save then load must round-trip without throwing.
    final store = FileOnboardingPreferencesStore(
      fileName:
          'test_onboarding_preferences_${DateTime.now().microsecondsSinceEpoch}.json',
    );
    await store.save(
      const OnboardingPreferences(
        intents: ['anxiety'],
        tradition: 'orthodox',
        translation: 'WEB',
      ),
    );
    final loaded = await store.load();
    expect(loaded, isNotNull);
    expect(loaded!.tradition, 'orthodox');
    expect(loaded.translation, 'WEB');
  });
}
