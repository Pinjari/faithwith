/// Local-time formatting for server UTC timestamps and in-session Chat events.
const _months = <String>[
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

final _sqliteUtc = RegExp(
  r'^(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2}):(\d{2})(?:\.(\d+))?$',
);

/// Parses a server or local timestamp into device local time.
///
/// SQLite `datetime('now')` omits a timezone suffix even though it is UTC;
/// treating bare `YYYY-MM-DD HH:MM:SS` strings as UTC prevents local-offset
/// drift across time zones.
DateTime? parseServerTimestamp(Object? raw) {
  if (raw is DateTime) return raw.toLocal();
  if (raw is int) {
    return DateTime.fromMillisecondsSinceEpoch(raw, isUtc: true).toLocal();
  }
  if (raw is! String) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final sqlite = _sqliteUtc.firstMatch(trimmed);
  if (sqlite != null) {
    final micros = sqlite.group(7);
    final ms = micros == null
        ? 0
        : int.parse(micros.padRight(3, '0').substring(0, 3));
    return DateTime.utc(
      int.parse(sqlite.group(1)!),
      int.parse(sqlite.group(2)!),
      int.parse(sqlite.group(3)!),
      int.parse(sqlite.group(4)!),
      int.parse(sqlite.group(5)!),
      int.parse(sqlite.group(6)!),
      ms,
    ).toLocal();
  }
  return DateTime.tryParse(trimmed)?.toLocal();
}

bool isSameLocalDay(DateTime a, DateTime b) {
  final la = a.toLocal();
  final lb = b.toLocal();
  return la.year == lb.year && la.month == lb.month && la.day == lb.day;
}

/// Human-friendly date separator label in device local time.
String formatChatDateSeparator(DateTime timestamp, {DateTime? now}) {
  final local = timestamp.toLocal();
  final ref = (now ?? DateTime.now()).toLocal();
  final today = DateTime(ref.year, ref.month, ref.day);
  final target = DateTime(local.year, local.month, local.day);
  final days = today.difference(target).inDays;
  if (days == 0) return 'Today';
  if (days == 1) return 'Yesterday';
  if (local.year == ref.year) {
    return '${_months[local.month - 1]} ${local.day}';
  }
  return '${_months[local.month - 1]} ${local.day}, ${local.year}';
}

/// Compact local time-of-day label for message rows.
String formatLocalTime(DateTime timestamp, {bool use24Hour = false}) {
  final local = timestamp.toLocal();
  final min = local.minute.toString().padLeft(2, '0');
  if (use24Hour) {
    return '${local.hour.toString().padLeft(2, '0')}:$min';
  }
  final hour12 = local.hour % 12 == 0 ? 12 : local.hour % 12;
  final period = local.hour < 12 ? 'AM' : 'PM';
  return '$hour12:$min $period';
}

/// Compact date + local time summary (e.g., for saved voice continuity).
String formatTimestampSummary(
  DateTime timestamp, {
  DateTime? now,
  bool use24Hour = false,
}) {
  final day = formatChatDateSeparator(timestamp, now: now);
  final time = formatLocalTime(timestamp, use24Hour: use24Hour);
  return '$day, $time';
}
