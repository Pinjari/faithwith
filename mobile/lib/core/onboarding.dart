import 'dart:io' show Directory, File;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

/// Remembers whether the first-run onboarding was completed or skipped.
///
/// Completion is stored the same way as the first-use notice (see
/// `first_use_notice.dart`): a small flag file in the app support directory,
/// behind a testable interface with an in-memory fallback. It survives
/// restarts, so onboarding is a strictly one-time path and returning users
/// land directly on their existing Companion screen.
abstract class OnboardingStore {
  Future<bool> completed();
  Future<void> markCompleted();
  bool get isExistingInstall => false;
}

/// Persists completion as a file in the app support directory.
///
/// Uses only the existing `path_provider` dependency. If platform storage is
/// unavailable (widget tests, desktop preview) it degrades to an in-memory
/// flag instead of throwing, so onboarding never blocks the offline preview.
/// Same bounded lookup and fallback rules as `FileFirstUseNoticeStore`.
///
/// The story arrived after the beta had already been used. An existing install
/// has no completion flag, so the presence of any [legacyMarkerNames] file from
/// the previous build is treated as "already introduced": the flag is written
/// and the returning user keeps the exact path they had. A genuinely fresh
/// install has neither file and still sees the story.
class FileOnboardingStore implements OnboardingStore {
  FileOnboardingStore({
    this.fileName = 'onboarding_complete',
    this.newAccountOfferFileName = 'new_account_offer_pending',
    this.legacyMarkerNames = const ['first_use_notice_seen'],
    Future<Directory?> Function()? directory,
  }) : _directory = directory;

  final String fileName;
  final String newAccountOfferFileName;

  /// Files written by the pre-onboarding build that prove prior use.
  final List<String> legacyMarkerNames;
  final Future<Directory?> Function()? _directory;

  bool _completedInMemory = false;
  bool _existingInstall = false;
  bool _completedDuringThisLaunch = false;

  @override
  bool get isExistingInstall => _existingInstall && !_completedDuringThisLaunch;

  Future<File?> _file() async {
    try {
      // Bounded so a stalled platform channel can never leave onboarding
      // permanently unresolved; the in-memory flag is used instead.
      final directory =
          await (_directory != null
                  ? _directory()
                  : getApplicationSupportDirectory())
              .timeout(const Duration(seconds: 2));
      if (directory == null) return null;
      if (!directory.existsSync()) directory.createSync(recursive: true);
      return File('${directory.path}/$fileName');
    } catch (_) {
      return null;
    }
  }

  bool _hasLegacyMarker(File file) {
    final parent = file.parent;
    for (final name in legacyMarkerNames) {
      try {
        if (File('${parent.path}/$name').existsSync()) return true;
      } catch (_) {
        // An unreadable directory simply is not a legacy marker.
      }
    }
    return false;
  }

  bool _hasNewAccountOfferMarker(File file) {
    try {
      return File('${file.parent.path}/$newAccountOfferFileName').existsSync();
    } catch (_) {
      return false;
    }
  }

  void _writeNewAccountOfferMarker(File file) {
    try {
      File(
        '${file.parent.path}/$newAccountOfferFileName',
      ).writeAsStringSync('1');
    } catch (_) {}
  }

  @override
  Future<bool> completed() async {
    final file = await _file();
    if (file == null) return _completedInMemory;
    try {
      if (_completedInMemory) return true;
      if (file.existsSync()) {
        // Pre-paywall installs have `onboarding_complete` without the
        // `new_account_offer_pending` marker and never see the first-Chat offer.
        if (!_hasNewAccountOfferMarker(file)) _existingInstall = true;
        return true;
      }
      if (_hasLegacyMarker(file)) {
        _existingInstall = true;
        await markCompleted(fromLegacyMigration: true);
        return true;
      }
      return false;
    } catch (_) {
      return _completedInMemory;
    }
  }

  @override
  Future<void> markCompleted({bool fromLegacyMigration = false}) async {
    _completedInMemory = true;
    if (!fromLegacyMigration) _completedDuringThisLaunch = true;
    final file = await _file();
    if (file == null) return;
    try {
      if (!file.parent.existsSync()) file.parent.createSync(recursive: true);
      if (!fromLegacyMigration && !file.existsSync()) {
        _writeNewAccountOfferMarker(file);
      }
      file.writeAsStringSync('done');
    } catch (_) {
      // Completion stays in memory for this launch.
    }
  }
}

/// Test/preview implementation that never touches the filesystem.
class InMemoryOnboardingStore implements OnboardingStore {
  InMemoryOnboardingStore({bool completed = false, bool existingInstall = false})
    : _completed = completed,
      _existingInstall = existingInstall;

  bool _completed;
  final bool _existingInstall;

  @override
  bool get isExistingInstall => _existingInstall;

  /// True once `markCompleted` ran in this process; lets tests prove that a
  /// returning launch never rewrites the completion flag.
  bool get marked => _marked;
  bool _marked = false;

  @override
  Future<bool> completed() async => _completed;

  @override
  Future<void> markCompleted() async {
    _completed = true;
    _marked = true;
  }
}

final onboardingStoreProvider = Provider<OnboardingStore>(
  (ref) => FileOnboardingStore(),
  dependencies: [],
);

/// Resolves once per launch: `true` when onboarding is already done, so the
/// app shell renders immediately; `false` means first run.
final onboardingCompletedProvider = FutureProvider<bool>(
  (ref) => ref.watch(onboardingStoreProvider).completed(),
  dependencies: [onboardingStoreProvider],
);
