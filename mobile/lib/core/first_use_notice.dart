import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

/// Remembers whether the first-use safety notice was acknowledged.
///
/// Kept behind a small interface so tests (and the offline preview) can supply
/// an in-memory implementation instead of touching platform storage.
abstract class FirstUseNoticeStore {
  Future<bool> seen();
  Future<void> markSeen();
}

/// Persists the acknowledgement as a file in the app support directory.
///
/// Uses only the existing `path_provider` dependency. If platform storage is
/// unavailable (widget tests, desktop preview) it degrades to an in-memory
/// flag instead of throwing, so the notice never blocks the offline preview.
class FileFirstUseNoticeStore implements FirstUseNoticeStore {
  FileFirstUseNoticeStore({this.fileName = 'first_use_notice_seen'});

  final String fileName;

  bool _seenInMemory = false;

  Future<File?> _file() async {
    try {
      // Bounded so a stalled platform channel can never leave the notice
      // permanently unresolved; the in-memory flag is used instead.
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
  Future<bool> seen() async {
    if (_seenInMemory) return true;
    final file = await _file();
    if (file == null) return _seenInMemory;
    try {
      return file.existsSync() || _seenInMemory;
    } catch (_) {
      return _seenInMemory;
    }
  }

  @override
  Future<void> markSeen() async {
    _seenInMemory = true;
    final file = await _file();
    if (file == null) return;
    try {
      if (!file.parent.existsSync()) file.parent.createSync(recursive: true);
      file.writeAsStringSync('seen');
    } catch (_) {
      // Acknowledgement stays in memory for this launch.
    }
  }
}

/// Test/preview implementation that never touches the filesystem.
class InMemoryFirstUseNoticeStore implements FirstUseNoticeStore {
  InMemoryFirstUseNoticeStore({bool seen = false}) : _seen = seen;

  bool _seen;

  @override
  Future<bool> seen() async => _seen;

  @override
  Future<void> markSeen() async => _seen = true;
}

final firstUseNoticeStoreProvider = Provider<FirstUseNoticeStore>(
  (ref) => FileFirstUseNoticeStore(),
  dependencies: [],
);

final firstUseNoticeSeenProvider = FutureProvider<bool>(
  (ref) => ref.watch(firstUseNoticeStoreProvider).seen(),
  dependencies: [firstUseNoticeStoreProvider],
);
