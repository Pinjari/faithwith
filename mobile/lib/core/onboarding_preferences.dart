import 'dart:convert';
import 'dart:io' show File;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'worker_api.dart';

/// Everything the first-run story collects, in one small local record.
///
/// Written before any network call, so the choices survive a crash, an offline
/// start, or a failed sync. [pendingSync] means "saved on this device, still
/// owed to the account".
class OnboardingPreferences {
  const OnboardingPreferences({
    this.intents = const [],
    this.tradition,
    this.translation = 'BSB',
    this.firstThought,
    this.pendingSync = false,
    this.savedAt,
  });

  /// Stable intent keys from the scene-3 cards, in selection order.
  final List<String> intents;

  /// Tradition key (`protestant`, `catholic`, `orthodox`, `anglican`,
  /// `exploring`), or null when the user skipped the choice.
  final String? tradition;

  /// BSB, WEB, or KJV.
  final String translation;

  /// An optional spoken first thought, transcribed during onboarding.
  final String? firstThought;

  final bool pendingSync;
  final DateTime? savedAt;

  OnboardingPreferences copyWith({
    List<String>? intents,
    String? tradition,
    String? translation,
    String? firstThought,
    bool? pendingSync,
    DateTime? savedAt,
  }) => OnboardingPreferences(
    intents: intents ?? this.intents,
    tradition: tradition ?? this.tradition,
    translation: translation ?? this.translation,
    firstThought: firstThought ?? this.firstThought,
    pendingSync: pendingSync ?? this.pendingSync,
    savedAt: savedAt ?? this.savedAt,
  );

  Map<String, dynamic> toJson() => {
    'intents': intents,
    'tradition': tradition,
    'translation': translation,
    'firstThought': firstThought,
    'pendingSync': pendingSync,
    'savedAt': savedAt?.toIso8601String(),
  };

  static OnboardingPreferences fromJson(Map<String, dynamic> json) =>
      OnboardingPreferences(
        intents: [
          for (final value in (json['intents'] as List? ?? const []))
            if (value is String) value,
        ],
        tradition: json['tradition'] as String?,
        translation: json['translation'] as String? ?? 'BSB',
        firstThought: json['firstThought'] as String?,
        pendingSync: json['pendingSync'] as bool? ?? false,
        savedAt: DateTime.tryParse(json['savedAt'] as String? ?? ''),
      );
}

/// Local storage for [OnboardingPreferences].
abstract class OnboardingPreferencesStore {
  Future<OnboardingPreferences?> load();
  Future<void> save(OnboardingPreferences preferences);
}

/// Writes one JSON file in the app support directory.
///
/// Same robustness rules as the completion flag: a 2s bounded platform lookup
/// and an in-memory fallback, so a missing path_provider (widget tests, desktop
/// preview) degrades instead of blocking onboarding.
class FileOnboardingPreferencesStore implements OnboardingPreferencesStore {
  FileOnboardingPreferencesStore({
    this.fileName = 'onboarding_preferences.json',
  });

  final String fileName;
  OnboardingPreferences? _memory;

  Future<File?> _file() async {
    try {
      final directory = await getApplicationSupportDirectory().timeout(
        const Duration(seconds: 2),
      );
      if (!directory.existsSync()) directory.createSync(recursive: true);
      return File('${directory.path}/$fileName');
    } catch (_) {
      return null;
    }
  }

  @override
  Future<OnboardingPreferences?> load() async {
    final file = await _file();
    if (file == null) return _memory;
    try {
      if (!file.existsSync()) return _memory;
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<String, dynamic>) return _memory;
      return _memory = OnboardingPreferences.fromJson(decoded);
    } catch (_) {
      return _memory;
    }
  }

  @override
  Future<void> save(OnboardingPreferences preferences) async {
    _memory = preferences;
    final file = await _file();
    if (file == null) return;
    try {
      if (!file.parent.existsSync()) file.parent.createSync(recursive: true);
      file.writeAsStringSync(jsonEncode(preferences.toJson()));
    } catch (_) {
      // The in-memory copy still serves this launch.
    }
  }
}

/// Test/preview store that never touches the filesystem.
class InMemoryOnboardingPreferencesStore implements OnboardingPreferencesStore {
  InMemoryOnboardingPreferencesStore([this.value]);

  OnboardingPreferences? value;
  int saves = 0;

  @override
  Future<OnboardingPreferences?> load() async => value;

  @override
  Future<void> save(OnboardingPreferences preferences) async {
    value = preferences;
    saves++;
  }
}

final onboardingPreferencesStoreProvider = Provider<OnboardingPreferencesStore>(
  (ref) => FileOnboardingPreferencesStore(),
  dependencies: [],
);

/// Persists the story's choices locally, then pushes them to the account when
/// a signed-in Worker client exists.
///
/// The local write always happens first and always wins: if the profile call
/// fails (offline, expired token, Worker hiccup) the record keeps
/// `pendingSync: true` and is retried on a later launch. Nothing is ever lost
/// because the network was unavailable.
class OnboardingSyncService {
  OnboardingSyncService({required this.store, required this.api});

  final OnboardingPreferencesStore store;
  final WorkerApi? api;

  Future<OnboardingPreferences> save(OnboardingPreferences preferences) async {
    final local = preferences.copyWith(
      pendingSync: api != null,
      savedAt: DateTime.now().toUtc(),
    );
    await store.save(local);
    if (api == null) return local;
    return _push(local);
  }

  /// Retries a queued sync, if any. Safe to call on every app start.
  Future<void> flush() async {
    final queued = await store.load();
    if (queued == null || !queued.pendingSync || api == null) return;
    await _push(queued);
  }

  Future<OnboardingPreferences> _push(OnboardingPreferences pending) async {
    final api = this.api;
    if (api == null) return pending;
    try {
      final current = await api.profile();
      await api.saveProfile({
        ...current,
        'denomination': denominationFor(pending.tradition),
        'preferredTranslation': pending.translation,
      });
      final synced = pending.copyWith(pendingSync: false);
      await store.save(synced);
      return synced;
    } catch (_) {
      // Stays queued for the next launch; the local record is untouched.
      return pending;
    }
  }

  /// Maps a story pill to the profile's denomination vocabulary.
  static String denominationFor(String? tradition) => switch (tradition) {
    'protestant' || 'catholic' || 'orthodox' => tradition!,
    'anglican' => 'anglican',
    'exploring' => 'general',
    _ => 'general',
  };
}

final onboardingSyncServiceProvider = Provider<OnboardingSyncService>(
  (ref) => OnboardingSyncService(
    store: ref.watch(onboardingPreferencesStoreProvider),
    api: ref.watch(workerApiProvider),
  ),
  dependencies: [onboardingPreferencesStoreProvider, workerApiProvider],
);

/// Optional starter text selected at the end of onboarding, carried into the
/// Home composer without auto-sending.
final onboardingInitialDraftProvider = StateProvider<String?>(
  (ref) => null,
  dependencies: const [],
);
