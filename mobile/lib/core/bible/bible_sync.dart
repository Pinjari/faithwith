import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../worker_api.dart';
import 'bible_models.dart';
import 'bible_store.dart';

/// Pending target reference to jump to when opening or viewing the Bible tab.
final bibleTargetRefProvider = StateProvider<BibleRef?>(
  (ref) => null,
  dependencies: [],
);

/// Optional pre-filled draft for the Chat composer (e.g. "Ask Noah" from Bible).
final chatDraftPrefillProvider = StateProvider<String?>(
  (ref) => null,
  dependencies: [],
);

class BibleSyncController extends ChangeNotifier {
  BibleSyncController({
    required BibleStore store,
    WorkerApi? api,
  }) : _store = store,
       _api = api;

  final BibleStore _store;
  final WorkerApi? _api;

  List<BibleAnnotation> _annotations = const [];
  BibleReadingState _state = const BibleReadingState();
  List<BiblePlan> _plans = const [];
  List<BiblePlanProgress> _planProgress = const [];
  List<String> _recentSearches = const [];
  BiblePendingSync _pending = const BiblePendingSync();
  final Set<String> _sessionReadChapters = {};
  Timer? _debounce;
  bool _loaded = false;
  bool _syncing = false;
  bool _disposed = false;

  bool get loaded => _loaded;
  List<BibleAnnotation> get annotations =>
      _annotations.where((a) => !a.deleted).toList(growable: false);
  BibleReadingState get state => _state;
  BibleReaderSettings get settings => _state.settings;
  BibleRef? get lastRead => _state.lastRead;
  List<BibleHistoryEntry> get history => _state.history;
  bool get offlineOfferSeen => _state.offlineOfferSeen;
  List<BiblePlan> get plans => _plans;
  List<BiblePlanProgress> get planProgress => _planProgress;
  List<String> get recentSearches => _recentSearches;

  BiblePlanProgress? get activePlanProgress =>
      _planProgress.isNotEmpty ? _planProgress.first : null;

  BiblePlan? get activePlan {
    final prog = activePlanProgress;
    if (prog == null) return null;
    for (final p in _plans) {
      if (p.id == prog.planId) return p;
    }
    return null;
  }

  Future<void> init({bool syncAfterLoad = true}) async {
    _annotations = await _store.readAnnotations();
    _state = await _store.readState();
    final plansCache = await _store.readPlans();
    _plans = plansCache.plans;
    _planProgress = plansCache.progress;
    _recentSearches = await _store.readRecentSearches();
    _pending = await _store.readPendingSync();
    if (_disposed) return;
    _loaded = true;
    _notify();
    if (syncAfterLoad && _api != null) {
      unawaited(syncNow());
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _scheduleSync() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 2), () {
      if (!_disposed) unawaited(syncNow());
    });
  }

  List<BibleAnnotation> annotationsForChapter(String book, int chapter) =>
      _annotations
          .where((a) => !a.deleted && a.book == book && a.chapter == chapter)
          .toList(growable: false);

  Future<void> upsertHighlight({
    required String versionId,
    required String book,
    required int chapter,
    required int verseStart,
    required int verseEnd,
    required BibleHighlightColor color,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    // Reuse existing highlight on exact same range if present.
    BibleAnnotation? existing;
    for (final a in _annotations) {
      if (!a.deleted &&
          a.kind == BibleAnnotationKind.highlight &&
          a.book == book &&
          a.chapter == chapter &&
          a.verseStart == verseStart &&
          a.verseEnd == verseEnd) {
        existing = a;
        break;
      }
    }
    final item = BibleAnnotation(
      id: existing?.id ?? _newUuidV4(),
      kind: BibleAnnotationKind.highlight,
      book: book,
      chapter: chapter,
      verseStart: verseStart,
      verseEnd: verseEnd,
      versionId: versionId,
      color: color,
      updatedAt: now,
      deleted: false,
    );
    await _saveAnnotationLocal(item);
  }

  Future<void> toggleBookmark({
    required String versionId,
    required String book,
    required int chapter,
    required int verseStart,
    required int verseEnd,
  }) async {
    BibleAnnotation? existing;
    for (final a in _annotations) {
      if (!a.deleted &&
          a.kind == BibleAnnotationKind.bookmark &&
          a.book == book &&
          a.chapter == chapter &&
          a.verseStart == verseStart &&
          a.verseEnd == verseEnd) {
        existing = a;
        break;
      }
    }
    if (existing != null) {
      await deleteAnnotation(existing.id);
      return;
    }
    final item = BibleAnnotation(
      id: _newUuidV4(),
      kind: BibleAnnotationKind.bookmark,
      book: book,
      chapter: chapter,
      verseStart: verseStart,
      verseEnd: verseEnd,
      versionId: versionId,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      deleted: false,
    );
    await _saveAnnotationLocal(item);
  }

  Future<BibleAnnotation> upsertNote({
    String? existingId,
    required String versionId,
    required String book,
    required int chapter,
    required int verseStart,
    required int verseEnd,
    required String note,
  }) async {
    final trimmed = note.length > 2000 ? note.substring(0, 2000) : note;
    final item = BibleAnnotation(
      id: existingId ?? _newUuidV4(),
      kind: BibleAnnotationKind.note,
      book: book,
      chapter: chapter,
      verseStart: verseStart,
      verseEnd: verseEnd,
      versionId: versionId,
      note: trimmed,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      deleted: false,
    );
    await _saveAnnotationLocal(item);
    return item;
  }

  Future<void> deleteAnnotation(String id) async {
    final idx = _annotations.indexWhere((a) => a.id == id);
    if (idx < 0) return;
    final tombstone = _annotations[idx].copyWith(
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      deleted: true,
    );
    await _saveAnnotationLocal(tombstone);
  }

  Future<void> restoreAnnotation(BibleAnnotation item) async {
    final restored = item.copyWith(
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      deleted: false,
    );
    await _saveAnnotationLocal(restored);
  }

  Future<void> _saveAnnotationLocal(BibleAnnotation item) async {
    final list = List<BibleAnnotation>.from(_annotations);
    final idx = list.indexWhere((a) => a.id == item.id);
    if (idx >= 0) {
      list[idx] = item;
    } else {
      list.add(item);
    }
    _annotations = list;
    await _store.writeAnnotations(list);

    final outbox = List<BibleAnnotation>.from(_pending.annotations);
    outbox.removeWhere((a) => a.id == item.id);
    outbox.add(item);
    _pending = _pending.copyWith(annotations: outbox);
    await _store.writePendingSync(_pending);
    _notify();
    _scheduleSync();
  }

  Future<void> updateSettings(BibleReaderSettings settings) async {
    _state = _state.copyWith(settings: settings);
    await _store.writeState(_state);
    _pending = _pending.copyWith(stateDirty: true);
    await _store.writePendingSync(_pending);
    _notify();
    _scheduleSync();
  }

  Future<void> updateLastRead(BibleRef ref) async {
    _state = _state.copyWith(lastRead: ref);
    await _store.writeState(_state);
    _pending = _pending.copyWith(stateDirty: true);
    await _store.writePendingSync(_pending);
    _notify();
    _scheduleSync();
  }

  Future<void> markOfflineOfferSeen() async {
    if (_state.offlineOfferSeen) return;
    _state = _state.copyWith(offlineOfferSeen: true);
    await _store.writeState(_state);
    _notify();
  }

  /// Marks a chapter as read once per session, updates lastRead, appends to
  /// history (max 50), and ticks any active reading plan day.
  Future<void> markChapterRead(
    String versionId,
    String book,
    int chapter, {
    int? verse,
  }) async {
    final ref = BibleRef(
      versionId: versionId,
      book: book,
      chapter: chapter,
      verse: verse ?? 1,
    );
    final sessionKey = '$versionId/$book/$chapter';
    final alreadyInSession = _sessionReadChapters.contains(sessionKey);
    _sessionReadChapters.add(sessionKey);

    final now = DateTime.now().millisecondsSinceEpoch;
    var history = List<BibleHistoryEntry>.from(_state.history);
    if (!alreadyInSession) {
      history.removeWhere(
        (h) => h.versionId == versionId && h.book == book && h.chapter == chapter,
      );
      history.insert(
        0,
        BibleHistoryEntry(
          versionId: versionId,
          book: book,
          chapter: chapter,
          readAt: now,
        ),
      );
      if (history.length > 50) {
        history = history.sublist(0, 50);
      }
      final pendingHistory = List<BibleHistoryEntry>.from(_pending.history)
        ..add(
          BibleHistoryEntry(
            versionId: versionId,
            book: book,
            chapter: chapter,
            readAt: now,
          ),
        );
      _pending = _pending.copyWith(history: pendingHistory, stateDirty: true);
    } else {
      _pending = _pending.copyWith(stateDirty: true);
    }

    _state = _state.copyWith(lastRead: ref, history: history);
    await _store.writeState(_state);
    await _store.writePendingSync(_pending);

    // Tick active reading plan if this chapter belongs to its current day.
    await _maybeTickActivePlan(book, chapter);

    _notify();
    _scheduleSync();
  }

  Future<void> _maybeTickActivePlan(String book, int chapter) async {
    final plan = activePlan;
    final progress = activePlanProgress;
    if (plan == null || progress == null) return;
    final nextDay = _nextIncompleteDay(plan, progress);
    if (nextDay == null || nextDay < 1 || nextDay > plan.readings.length) return;
    final dayReadings = plan.readings[nextDay - 1];
    final matchesToday = dayReadings.any(
      (r) => r.book == book && r.chapter == chapter,
    );
    if (!matchesToday) return;

    // Check if all chapters in today's reading have been read in this session
    // or in history since the plan started.
    final allRead = dayReadings.every(
      (r) =>
          _sessionReadChapters.any(
            (key) => key.endsWith('/${r.book}/${r.chapter}'),
          ) ||
          _state.history.any((h) => h.book == r.book && h.chapter == r.chapter),
    );
    if (!allRead) return;

    final updatedDays = [...progress.completedDays, nextDay]..sort();
    final updated = progress.copyWith(
      completedDays: updatedDays.toSet().toList()..sort(),
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    await _savePlanProgressLocal(updated);
  }

  int? _nextIncompleteDay(BiblePlan plan, BiblePlanProgress progress) {
    final completed = progress.completedDays.toSet();
    for (var d = 1; d <= plan.days; d++) {
      if (!completed.contains(d)) return d;
    }
    return null;
  }

  int? nextPlanDay(BiblePlan plan, BiblePlanProgress progress) =>
      _nextIncompleteDay(plan, progress);

  Future<void> startOrRestartPlan(String planId) async {
    final today = DateTime.now().toIso8601String().substring(0, 10);
    final progress = BiblePlanProgress(
      planId: planId,
      startedOn: today,
      completedDays: const [],
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    await _savePlanProgressLocal(progress);
    _scheduleSync();
  }

  Future<void> completePlanDay(String planId, int day) async {
    final existing = _planProgress.where((p) => p.planId == planId).firstOrNull;
    if (existing == null) return;
    if (existing.completedDays.contains(day)) return;
    final updated = existing.copyWith(
      completedDays: [...existing.completedDays, day]..sort(),
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    await _savePlanProgressLocal(updated);
    _scheduleSync();
  }

  Future<void> stopPlan(String planId) async {
    final list = List<BiblePlanProgress>.from(_planProgress)
      ..removeWhere((p) => p.planId == planId);
    _planProgress = list;
    await _store.writePlans(BiblePlansCache(plans: _plans, progress: list));
    final deleted = List<String>.from(_pending.deletedPlanIds);
    if (!deleted.contains(planId)) deleted.add(planId);
    final pendingUpdates = List<BiblePlanProgress>.from(_pending.planProgress)
      ..removeWhere((p) => p.planId == planId);
    _pending = _pending.copyWith(
      deletedPlanIds: deleted,
      planProgress: pendingUpdates,
    );
    await _store.writePendingSync(_pending);
    _notify();
    _scheduleSync();
  }

  Future<void> _savePlanProgressLocal(BiblePlanProgress progress) async {
    final list = List<BiblePlanProgress>.from(_planProgress)
      ..removeWhere((p) => p.planId == progress.planId)
      ..insert(0, progress);
    _planProgress = list;
    await _store.writePlans(BiblePlansCache(plans: _plans, progress: list));
    final pendingUpdates = List<BiblePlanProgress>.from(_pending.planProgress)
      ..removeWhere((p) => p.planId == progress.planId)
      ..add(progress);
    final deleted = List<String>.from(_pending.deletedPlanIds)
      ..remove(progress.planId);
    _pending = _pending.copyWith(
      planProgress: pendingUpdates,
      deletedPlanIds: deleted,
    );
    await _store.writePendingSync(_pending);
    _notify();
  }

  Future<void> clearHistory() async {
    _state = _state.copyWith(history: const []);
    await _store.writeState(_state);
    _pending = _pending.copyWith(history: const [], stateDirty: true);
    await _store.writePendingSync(_pending);
    _notify();
    _scheduleSync();
  }

  Future<void> addRecentSearch(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    final list = List<String>.from(_recentSearches)
      ..removeWhere((q) => q.toLowerCase() == trimmed.toLowerCase())
      ..insert(0, trimmed);
    _recentSearches = list.take(10).toList(growable: false);
    await _store.writeRecentSearches(_recentSearches);
    _notify();
  }

  Future<void> clearRecentSearches() async {
    _recentSearches = const [];
    await _store.writeRecentSearches(const []);
    _notify();
  }

  /// Syncs outbox and pulls latest server state:
  /// - Annotations: push outbox, pull since watermark, merge LWW by updatedAt,
  ///   tombstones remove locally.
  /// - State & History: push if dirty, else pull.
  /// - Plans & Plan progress: fetch plans, push/pull progress.
  Future<void> syncNow() async {
    final api = _api;
    if (api == null || _syncing) return;
    _syncing = true;
    try {
      // 1. Annotations
      if (_pending.annotations.isNotEmpty) {
        final toPush = List<BibleAnnotation>.from(_pending.annotations);
        for (var i = 0; i < toPush.length; i += 200) {
          final chunk = toPush.sublist(i, min(i + 200, toPush.length));
          final res = await api.syncBibleAnnotations(chunk);
          _mergeAnnotations(res.items);
          _pending = _pending.copyWith(
            annotationWatermark: max(_pending.annotationWatermark, res.serverTime),
          );
        }
        _pending = _pending.copyWith(annotations: const []);
        await _store.writePendingSync(_pending);
      }
      final pulled = await api.bibleAnnotations(
        since: _pending.annotationWatermark,
      );
      if (pulled.items.isNotEmpty) {
        _mergeAnnotations(pulled.items);
      }
      if (pulled.serverTime > _pending.annotationWatermark) {
        _pending = _pending.copyWith(annotationWatermark: pulled.serverTime);
        await _store.writePendingSync(_pending);
      }
      await _store.writeAnnotations(_annotations);

      // 2. Reading state & history
      if (_pending.stateDirty) {
        await api.saveBibleState(_state);
        _pending = _pending.copyWith(stateDirty: false);
        await _store.writePendingSync(_pending);
      } else {
        final remoteState = await api.bibleState();
        final mergedLastRead = _state.lastRead ?? remoteState.lastRead;
        final mergedHistory = _state.history.isNotEmpty
            ? _state.history
            : remoteState.history;
        final mergedSettings = _state.lastRead == null && remoteState.lastRead != null
            ? remoteState.settings
            : _state.settings;
        _state = _state.copyWith(
          lastRead: mergedLastRead,
          history: mergedHistory,
          settings: mergedSettings,
        );
        await _store.writeState(_state);
      }

      if (_pending.history.isNotEmpty) {
        for (final h in _pending.history) {
          await api.addBibleHistory(h.versionId, h.book, h.chapter);
        }
        _pending = _pending.copyWith(history: const []);
        await _store.writePendingSync(_pending);
      }

      // 3. Plans & progress
      try {
        final remotePlans = await api.biblePlans();
        if (remotePlans.isNotEmpty) _plans = remotePlans;
      } catch (_) {}

      for (final planId in List<String>.from(_pending.deletedPlanIds)) {
        await api.deleteBiblePlanProgress(planId);
      }
      if (_pending.deletedPlanIds.isNotEmpty) {
        _pending = _pending.copyWith(deletedPlanIds: const []);
        await _store.writePendingSync(_pending);
      }

      for (final prog in List<BiblePlanProgress>.from(_pending.planProgress)) {
        await api.saveBiblePlanProgress(prog);
      }
      if (_pending.planProgress.isNotEmpty) {
        _pending = _pending.copyWith(planProgress: const []);
        await _store.writePendingSync(_pending);
      }

      try {
        final remoteProg = await api.biblePlanProgress();
        if (remoteProg.isNotEmpty || _planProgress.isEmpty) {
          _planProgress = remoteProg;
        }
      } catch (_) {}

      await _store.writePlans(
        BiblePlansCache(plans: _plans, progress: _planProgress),
      );
      _notify();
    } catch (_) {
      // Network or transient error: keep outbox for next retry.
    } finally {
      _syncing = false;
    }
  }

  void _mergeAnnotations(List<BibleAnnotation> incoming) {
    final map = <String, BibleAnnotation>{
      for (final a in _annotations) a.id: a,
    };
    for (final item in incoming) {
      final existing = map[item.id];
      if (existing == null || item.updatedAt >= existing.updatedAt) {
        if (item.deleted) {
          map.remove(item.id);
        } else {
          map[item.id] = item;
        }
      }
    }
    // Also purge any local tombstones that are already synced.
    map.removeWhere((_, a) => a.deleted);
    _annotations = map.values.toList(growable: false);
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    super.dispose();
  }
}

String _newUuidV4() {
  final rng = Random.secure();
  final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  String hex(int start, int end) => bytes
      .sublist(start, end)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}

final bibleSyncProvider = ChangeNotifierProvider<BibleSyncController>((ref) {
  final store = ref.watch(bibleStoreProvider);
  final api = ref.watch(workerApiProvider);
  final controller = BibleSyncController(store: store, api: api);
  unawaited(controller.init());
  return controller;
}, dependencies: [bibleStoreProvider, workerApiProvider]);
