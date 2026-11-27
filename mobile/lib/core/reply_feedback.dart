import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Per-reply Like / Dislike, kept on this device for the current app session.
///
/// Mutually exclusive and reversible: choosing the same rating again clears
/// it. There is no Worker endpoint for ratings yet (see the hand-off), so
/// nothing here leaves the phone.
enum ReplyRating { none, like, dislike }

final replyRatingsProvider = StateProvider<Map<String, ReplyRating>>(
  (ref) => const {},
);

/// Applies a tap on Like or Dislike to the current ratings.
Map<String, ReplyRating> toggleReplyRating(
  Map<String, ReplyRating> ratings,
  String replyId,
  ReplyRating tapped,
) {
  final current = ratings[replyId] ?? ReplyRating.none;
  final next = current == tapped ? ReplyRating.none : tapped;
  return {
    for (final entry in ratings.entries)
      if (entry.key != replyId) entry.key: entry.value,
    if (next != ReplyRating.none) replyId: next,
  };
}

/// A verified Scripture card attached to a reply.
class ReplyCitation {
  const ReplyCitation({
    required this.reference,
    required this.translation,
    this.excerpt,
  });

  final String reference;
  final String translation;
  final String? excerpt;

  /// Only citations the Worker returned with a reference are treated as
  /// verified; anything else in the payload is ignored.
  static List<ReplyCitation> fromDetails(Object? raw) {
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map &&
            item['reference'] is String &&
            (item['reference'] as String).trim().isNotEmpty)
          ReplyCitation(
            reference: (item['reference'] as String).trim(),
            translation: item['translation'] is String
                ? item['translation'] as String
                : 'BSB',
            excerpt: item['excerpt'] is String
                ? (item['excerpt'] as String).trim()
                : null,
          ),
    ];
  }
}

/// Exactly what Copy and Share hand over: the selected reply and its verified
/// citations, nothing else from the conversation.
String replyShareText(String reply, List<ReplyCitation> citations) {
  final buffer = StringBuffer(reply.trim());
  if (citations.isNotEmpty) {
    buffer.write('\n');
    for (final citation in citations) {
      buffer.write('\n${citation.reference} (${citation.translation})');
      final excerpt = citation.excerpt;
      if (excerpt != null && excerpt.isNotEmpty) {
        buffer.write('\n“$excerpt”');
      }
    }
  }
  return buffer.toString();
}

/// Why a reply is being reported. The codes form the proposed Worker contract.
enum ReplyReportReason {
  scripture('inaccurate_scripture', 'Misquotes or misuses Scripture'),
  harmful('harmful', 'Harmful or unsafe'),
  theology('theology', 'Theologically concerning'),
  unhelpful('unhelpful', 'Not helpful or off-topic'),
  other('other', 'Something else');

  const ReplyReportReason(this.code, this.label);

  final String code;
  final String label;
}

/// Where the reported reply was shown.
enum ReplySource {
  chat('chat', 'Chat'),
  liveCall('live_call', 'Live call');

  const ReplySource(this.code, this.label);

  final String code;
  final String label;
}

/// One report, exactly as the review step shows it and as it is sent. It
/// carries only the selected reply, its verified citation references, the
/// reason and the person's optional note: no other messages, no audio.
class ReplyReport {
  const ReplyReport({
    required this.source,
    required this.reason,
    required this.replyText,
    this.citations = const [],
    this.note,
    this.conversationId,
  });

  static const int maxNoteLength = 500;

  final ReplySource source;
  final ReplyReportReason reason;
  final String replyText;
  final List<ReplyCitation> citations;
  final String? note;
  final String? conversationId;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'source': source.code,
    'reason': reason.code,
    'reply': replyText,
    'citations': [
      for (final citation in citations)
        <String, String>{
          'reference': citation.reference,
          'translation': citation.translation,
        },
    ],
    if (note case final text? when text.trim().isNotEmpty)
      'note': text.trim().length > maxNoteLength
          ? text.trim().substring(0, maxNoteLength)
          : text.trim(),
    'conversationId': ?conversationId,
  };
}
