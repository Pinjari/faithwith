import 'dart:convert';
import 'dart:io' show Directory, File, Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

/// Predefined questions shown as chips in Chat: starters on an empty Chat and
/// up to three follow-ups under a completed reply.
///
/// Ids are stable and never reused for a different question, so the Worker
/// can serve a reviewed public answer for an eligible id (see
/// `docs/12_CHAT_SUGGESTIONS.md`). The app never caches answers itself; it
/// only sends the id and catalog version next to the exact text. Anything
/// personal (the person's own words, generated replies, notes, prayers) is
/// never part of a suggestion and never leaves through this path.
@immutable
class ChatSuggestion {
  const ChatSuggestion({
    required this.id,
    required this.text,
    this.topics = const [],
    this.starter = false,
    this.contextFree = true,
    this.topic,
    this.weight = 1.0,
    this.catalogVersion,
  });

  /// Stable, versioned id such as `s.prayer.how-to-start.v1`.
  final String id;

  /// Exactly what is sent as the message.
  final String text;

  /// Lower-case keywords; a follow-up is offered when the latest reply (or
  /// the question it answered) mentions one of them.
  final List<String> topics;

  /// Offered on an empty Chat.
  final bool starter;

  /// The question reads the same without the conversation around it, so a
  /// reviewed public answer can stand in for a generated one. False means
  /// the Worker must always answer it in context through normal Chat.
  final bool contextFree;

  /// Coarse starter topic for diverse fallback rotation.
  final String? topic;

  /// Editorial selection weight for bundled fallback rotation.
  final double weight;

  /// Catalog version supplied by the server snapshot, or null for bundled.
  final String? catalogVersion;
}

/// Version of [chatSuggestionCatalog]; sent with an id so the Worker can
/// match the reviewed answer to the wording it was reviewed for.
const chatSuggestionCatalogVersion = '2026-11-24.1';

/// Maximum number of starter chips shown on an empty Chat.
const maxStarterSuggestions = 4;

final _suggestionIdPattern = RegExp(
  r'^[sf]\.[a-z0-9-]+\.[a-z0-9-]+\.v\d+$',
);

const chatSuggestionCatalog = <ChatSuggestion>[
  // ---- Starters ----
  ChatSuggestion(
    id: 's.prayer.how-to-start.v1',
    text: 'How do I start praying when I don’t know what to say?',
    topics: ['pray', 'prayer', 'praying'],
    starter: true,
    topic: 'prayer',
    weight: 1.3,
  ),
  ChatSuggestion(
    id: 's.bible.where-to-begin.v1',
    text: 'Where should I begin reading the Bible?',
    topics: ['bible', 'scripture', 'read', 'reading', 'gospel'],
    starter: true,
    topic: 'scripture',
    weight: 1.3,
  ),
  ChatSuggestion(
    id: 's.anxiety.verses.v1',
    text: 'What does the Bible say about worry and anxiety?',
    topics: ['worry', 'anxious', 'anxiety', 'fear', 'afraid', 'peace'],
    starter: true,
    topic: 'everyday',
    weight: 1.2,
  ),
  ChatSuggestion(
    id: 's.psalm23.meaning.v1',
    text: 'What does Psalm 23 mean?',
    topics: ['psalm', 'shepherd'],
    starter: true,
    topic: 'scripture',
    weight: 1.0,
  ),
  ChatSuggestion(
    id: 's.grace.meaning.v1',
    text: 'What is grace, in simple words?',
    topics: ['grace', 'forgive', 'forgiveness', 'mercy'],
    starter: true,
    topic: 'faith',
    weight: 1.1,
  ),
  ChatSuggestion(
    id: 's.gratitude.practice.v1',
    text: 'How can I practice gratitude this week?',
    topics: ['grateful', 'gratitude', 'thank', 'thankful'],
    starter: true,
    topic: 'everyday',
    weight: 1.0,
  ),
  // ---- Follow-ups (topic matched) ----
  ChatSuggestion(
    id: 'f.prayer.short-example.v1',
    text: 'Can you show me a short example of a prayer?',
    topics: ['pray', 'prayer', 'praying'],
    contextFree: false,
  ),
  ChatSuggestion(
    id: 'f.prayer.lords-prayer.v1',
    text: 'What is the Lord’s Prayer?',
    topics: ['pray', 'prayer', 'praying', 'jesus'],
  ),
  ChatSuggestion(
    id: 'f.prayer.daily-habit.v1',
    text: 'How can I make prayer a daily habit?',
    topics: ['pray', 'prayer', 'habit', 'daily', 'routine'],
  ),
  ChatSuggestion(
    id: 'f.bible.reading-plan.v1',
    text: 'Can you suggest a simple reading plan?',
    topics: ['bible', 'read', 'reading', 'gospel', 'scripture'],
  ),
  ChatSuggestion(
    id: 'f.bible.gospels.v1',
    text: 'What are the four Gospels?',
    topics: ['gospel', 'gospels', 'jesus', 'matthew', 'mark', 'luke', 'john'],
  ),
  ChatSuggestion(
    id: 'f.anxiety.philippians.v1',
    text: 'What does Philippians 4:6–7 say?',
    topics: ['worry', 'anxious', 'anxiety', 'peace', 'philippians'],
  ),
  ChatSuggestion(
    id: 'f.anxiety.next-step.v1',
    text: 'What is one small step I can take today?',
    topics: ['worry', 'anxious', 'anxiety', 'stress', 'tired', 'overwhelmed'],
    contextFree: false,
  ),
  ChatSuggestion(
    id: 'f.psalm23.author.v1',
    text: 'Who wrote the Psalms?',
    topics: ['psalm', 'psalms', 'david'],
  ),
  ChatSuggestion(
    id: 'f.grace.forgive-others.v1',
    text: 'How do I forgive someone who hurt me?',
    topics: ['forgive', 'forgiveness', 'grace', 'mercy', 'hurt'],
    contextFree: false,
  ),
  ChatSuggestion(
    id: 'f.gratitude.verse.v1',
    text: 'Is there a verse about giving thanks?',
    topics: ['grateful', 'gratitude', 'thank', 'thankful', 'thanks'],
  ),
  ChatSuggestion(
    id: 'f.general.explain-more.v1',
    text: 'Can you explain that more simply?',
    topics: ['means', 'meaning', 'covenant', 'trinity', 'sin', 'salvation'],
    contextFree: false,
  ),
];

/// Lookup by id (null for an unknown id).
ChatSuggestion? chatSuggestionById(String id) {
  for (final suggestion in chatSuggestionCatalog) {
    if (suggestion.id == id) return suggestion;
  }
  return null;
}

List<ChatSuggestion> starterSuggestions() =>
    chatSuggestionCatalog.where((s) => s.starter).toList(growable: false);

/// Weighted random selection without replacement from the bundled starters,
/// prioritizing topic variety and avoiding [excludeIds] when alternatives
/// remain.
List<ChatSuggestion> selectStarterFallback({
  math.Random? random,
  int limit = maxStarterSuggestions,
  Set<String> excludeIds = const {},
}) {
  final all = starterSuggestions();
  if (all.isEmpty || limit <= 0) return const [];
  final rng = random ?? math.Random();
  final freshPool = all.where((s) => !excludeIds.contains(s.id)).toList();
  final pool = freshPool.length >= limit ? freshPool : List.of(all);
  final selected = <ChatSuggestion>[];
  final usedTopics = <String>{};

  ChatSuggestion? pickWeighted(List<ChatSuggestion> candidates) {
    if (candidates.isEmpty) return null;
    final total = candidates.fold<double>(
      0,
      (sum, item) => sum + (item.weight > 0 ? item.weight : 1.0),
    );
    var roll = rng.nextDouble() * total;
    for (final candidate in candidates) {
      roll -= candidate.weight > 0 ? candidate.weight : 1.0;
      if (roll <= 0) return candidate;
    }
    return candidates.last;
  }

  while (selected.length < limit && pool.isNotEmpty) {
    final diverse = [
      for (final item in pool)
        if (item.topic == null || !usedTopics.contains(item.topic)) item,
    ];
    final next = pickWeighted(diverse.isNotEmpty ? diverse : pool);
    if (next == null) break;
    selected.add(next);
    pool.remove(next);
    if (next.topic != null) usedTopics.add(next.topic!);
  }
  return List<ChatSuggestion>.unmodifiable(selected);
}

/// Validated starter set from `GET /v1/chat/suggestions?kind=starter` (or a
/// locally persisted snapshot). Contains public suggestion metadata only.
@immutable
class StarterBatch {
  const StarterBatch({required this.catalogVersion, required this.items});

  final String catalogVersion;
  final List<ChatSuggestion> items;

  Map<String, dynamic> toJson() => {
    'catalogVersion': catalogVersion,
    'items': [
      for (final item in items) {'id': item.id, 'text': item.text},
    ],
  };
}

/// Validates and parses the Worker's `GET /v1/chat/suggestions?kind=starter`
/// payload. Returns `null` when malformed or containing zero usable starters.
StarterBatch? parseStarterSuggestionsResponse(dynamic raw) {
  if (raw is! Map) return null;
  final version = raw['catalogVersion'];
  if (version is! String) return null;
  final trimmedVersion = version.trim();
  if (trimmedVersion.isEmpty || trimmedVersion.length > 32) return null;
  final rawItems = raw['items'];
  if (rawItems is! List) return null;

  final seenIds = <String>{};
  final seenTexts = <String>{};
  final parsed = <ChatSuggestion>[];
  for (final entry in rawItems) {
    if (entry is! Map) continue;
    final id = entry['id'];
    final text = entry['text'];
    if (id is! String || text is! String) continue;
    final cleanId = id.trim();
    final cleanText = text.trim();
    if (cleanId.isEmpty ||
        cleanId.length > 80 ||
        !_suggestionIdPattern.hasMatch(cleanId)) {
      continue;
    }
    if (cleanText.isEmpty || cleanText.length > 240) continue;
    final lowerText = cleanText.toLowerCase();
    if (!seenIds.add(cleanId) || !seenTexts.add(lowerText)) continue;
    parsed.add(
      ChatSuggestion(
        id: cleanId,
        text: cleanText,
        starter: true,
        contextFree: true,
        catalogVersion: trimmedVersion,
      ),
    );
    if (parsed.length >= maxStarterSuggestions) break;
  }
  if (parsed.isEmpty) return null;
  return StarterBatch(
    catalogVersion: trimmedVersion,
    items: List<ChatSuggestion>.unmodifiable(parsed),
  );
}

/// Last valid public starter snapshot store (never caches answers or private
/// user text).
abstract class StarterSnapshotStore {
  StarterBatch? get cached;
  Future<StarterBatch?> load();
  Future<void> save(StarterBatch batch);
}

class FileStarterSnapshotStore implements StarterSnapshotStore {
  FileStarterSnapshotStore({
    this.fileName = 'chat_starters_snapshot.json',
    Future<Directory?> Function()? directory,
  }) : _directory = directory;

  final String fileName;
  final Future<Directory?> Function()? _directory;
  StarterBatch? _cached;

  @override
  StarterBatch? get cached => _cached;

  Future<File?> _file() async {
    if (_directory == null && Platform.environment['FLUTTER_TEST'] == 'true') {
      return null;
    }
    try {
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

  @override
  Future<StarterBatch?> load() async {
    if (_cached != null) return _cached;
    final file = await _file();
    if (file == null) return _cached;
    try {
      if (!file.existsSync()) return _cached;
      final decoded = jsonDecode(file.readAsStringSync());
      return _cached = parseStarterSuggestionsResponse(decoded);
    } catch (_) {
      return _cached;
    }
  }

  @override
  Future<void> save(StarterBatch batch) async {
    _cached = batch;
    final file = await _file();
    if (file == null) return;
    try {
      if (!file.parent.existsSync()) file.parent.createSync(recursive: true);
      file.writeAsStringSync(jsonEncode(batch.toJson()));
    } catch (_) {}
  }
}

class InMemoryStarterSnapshotStore implements StarterSnapshotStore {
  InMemoryStarterSnapshotStore([this._cached]);

  StarterBatch? _cached;
  int saves = 0;

  @override
  StarterBatch? get cached => _cached;

  @override
  Future<StarterBatch?> load() async => _cached;

  @override
  Future<void> save(StarterBatch batch) async {
    _cached = batch;
    saves++;
  }
}

final starterSnapshotStoreProvider = Provider<StarterSnapshotStore>(
  (ref) => FileStarterSnapshotStore(),
  dependencies: const [],
);

final starterRandomProvider = Provider<math.Random>(
  (ref) => math.Random(),
  dependencies: const [],
);

/// Up to [limit] follow-ups whose topics appear in [reply] (weighted) or in
/// [question]. Never offered for crisis or safety replies; never repeats
/// one already asked ([asked] ids or [askedTexts]) or the question just
/// answered. Empty when nothing matches, so the carousel hides instead of
/// showing filler.
List<ChatSuggestion> followUpSuggestions({
  required String reply,
  String question = '',
  Set<String> asked = const {},
  Set<String> askedTexts = const {},
  bool safety = false,
  int limit = 3,
}) {
  if (safety) return const [];
  final replyWords = _words(reply);
  final questionWords = _words(question);
  final normalizedQuestion = question.trim().toLowerCase();
  final scored = <(ChatSuggestion, int, int)>[];
  for (var i = 0; i < chatSuggestionCatalog.length; i++) {
    final suggestion = chatSuggestionCatalog[i];
    if (suggestion.starter) continue;
    if (asked.contains(suggestion.id)) continue;
    final lower = suggestion.text.trim().toLowerCase();
    if (lower == normalizedQuestion || askedTexts.contains(lower)) continue;
    var score = 0;
    for (final topic in suggestion.topics) {
      if (replyWords.contains(topic)) score += 2;
      if (questionWords.contains(topic)) score += 1;
    }
    if (score > 0) scored.add((suggestion, score, i));
  }
  // Highest score first; catalog order breaks ties so results are stable.
  scored.sort((a, b) {
    final byScore = b.$2.compareTo(a.$2);
    return byScore != 0 ? byScore : a.$3.compareTo(b.$3);
  });
  return [for (final s in scored.take(limit)) s.$1];
}

Set<String> _words(String text) => text
    .toLowerCase()
    .split(RegExp(r'[^a-z0-9]+'))
    .where((w) => w.isNotEmpty)
    .toSet();
