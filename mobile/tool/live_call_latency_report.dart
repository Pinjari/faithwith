// Summarizes Live Call `turn_timing` debug lines from a device log.
//
//   adb logcat -d | grep 'live_call:' > call.log
//   ./.tooling/flutter/bin/dart run tool/live_call_latency_report.dart call.log
//
// The log lines are content-free (event names, ids, millisecond gaps, route).
// Prints per turn kind: sample count, median and worst pause-to-audible time,
// median first interim, and every slow (> 2.5 s) or failed sample with the
// fields that attribute its delay.
import 'dart:io';

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('usage: dart run tool/live_call_latency_report.dart <log>');
    exit(64);
  }
  final samples = <Map<String, String>>[];
  for (final line in File(args.first).readAsLinesSync()) {
    final at = line.indexOf('live_call: turn_timing');
    if (at < 0) continue;
    final fields = <String, String>{};
    for (final pair in line.substring(at).split(' ')) {
      final eq = pair.indexOf('=');
      if (eq > 0) fields[pair.substring(0, eq)] = pair.substring(eq + 1);
    }
    // Experiment builds (LIVE_CALL_INTERRUPT_ASSIST) report as their own
    // mode, e.g. `auto+cancel`, so they never blend into the baseline.
    final assist = fields['assist'];
    if (assist != null && assist != 'off') {
      fields['mode'] = '${fields['mode'] ?? '?'}+$assist';
    }
    samples.add(fields);
  }
  if (samples.isEmpty) {
    stdout.writeln('No turn_timing lines found.');
    return;
  }
  // `transcript_after_eos_ms` is signed (words may arrive before the pause);
  // everything else uses -1 for unknown and is never negative.
  int? n(Map<String, String> s, String key) {
    final v = int.tryParse(s[key] ?? '');
    if (v == null) return null;
    if (key == 'transcript_after_eos_ms') return v == -1 ? null : v;
    return v < 0 ? null : v;
  }

  int? median(List<int> values) {
    if (values.isEmpty) return null;
    values.sort();
    return values[values.length ~/ 2];
  }

  // Sustained-call view: per mode, the first two turns against later turns.
  stdout.writeln(
    'mode    turns     n  audible  med_first_shown  med_eos_to_packet  '
    'med_packet_to_audible  med_eos_to_audible  stalled/no_reply',
  );
  String phase(Map<String, String> s) =>
      (int.tryParse(s['turn'] ?? s['utterance_id'] ?? '') ?? 0) <= 2
      ? 'turns1-2'
      : 'turns3+';
  final groups = <String, List<Map<String, String>>>{};
  for (final s in samples) {
    groups.putIfAbsent('${s['mode'] ?? '?'}|${phase(s)}', () => []).add(s);
  }
  for (final key in groups.keys.toList()..sort()) {
    final g = groups[key]!;
    final parts = key.split('|');
    String med(String field) =>
        median([for (final s in g) ?n(s, field)])?.toString() ?? '-';
    stdout.writeln(
      '${parts[0].padRight(7)} ${parts[1].padRight(8)} '
      '${g.length.toString().padLeft(3)}  '
      '${g.where((s) => s['outcome'] == 'audible').length.toString().padLeft(7)}  '
      '${med('first_interim_shown_ms').padLeft(15)}  '
      '${med('gap_eos_to_first_reply_audio_ms').padLeft(17)}  '
      '${med('gap_first_reply_audio_to_audible_ms').padLeft(21)}  '
      '${med('gap_eos_to_audible_ms').padLeft(18)}  '
      '${g.where((s) => s['outcome'] != 'audible').length}',
    );
  }
  stdout.writeln('');

  // Gap breakdown, early (turns 1-2) vs late (3+), per mode: each stage of a
  // request in order, so growth can be pinned to one stage.
  const stages = <(String, String)>[
    ('detect_ms', 'onset -> local speech detected'),
    ('first_hearing_shown_ms', 'onset -> Hearing you shown'),
    ('first_frame_ms', 'onset -> first frame sent'),
    ('mic_gap_max_ms', 'max capture gap in request'),
    ('gap_last_frame_to_eos_ms', 'last frame sent -> local end'),
    ('activity_end_write_ms', 'onset -> activityEnd write'),
    ('first_interim_ms', 'onset -> first valid transcript'),
    (
      'gap_activity_end_write_to_first_interim_ms',
      'activityEnd write -> first transcript',
    ),
    ('first_final_transcript_ms', 'onset -> first final transcript'),
    ('first_interim_field_ms', 'onset -> first interim-field transcript'),
    ('transcript_after_eos_ms', 'local end -> first transcript (signed)'),
    ('gap_interim_received_to_shown_ms', 'transcript -> drawn'),
    (
      'gap_cutoff_to_provider_interrupt_ms',
      'local cutoff -> provider interrupted',
    ),
    ('interrupt_ack_ms', 'activityStart -> interrupted (manual)'),
    ('assist_cancel_ms', 'onset -> client cancel sent (experiment)'),
    (
      'gap_assist_cancel_to_provider_interrupt_ms',
      'client cancel -> provider interrupted',
    ),
    ('assist_stream_end_ms', 'onset -> audioStreamEnd sent (experiment)'),
    ('gap_eos_to_first_reply_audio_ms', 'local end -> first reply packet'),
    (
      'gap_provider_interrupt_to_first_reply_audio_ms',
      'interrupted -> first reply packet',
    ),
    ('client_hold_ms', 'packet -> released to player (client hold)'),
    ('gap_first_reply_audio_to_audible_ms', 'packet -> audible'),
    ('gap_eos_to_audible_ms', 'local end -> audible'),
    ('gap_eos_to_first_model_text_ms', 'local end -> companion words'),
    ('gap_model_text_to_shown_ms', 'companion words -> drawn'),
    ('stale_audio_ms', 'cancelled reply audio still received'),
  ];
  for (final mode
      in samples.map((s) => s['mode'] ?? '?').toSet().toList()..sort()) {
    stdout.writeln('Stage medians, mode=$mode (n = samples with the value)');
    stdout.writeln(
      '${'stage'.padRight(44)} ${'turns1-2'.padLeft(12)} '
      '${'turns3+'.padLeft(12)} ${'delta'.padLeft(7)}',
    );
    for (final (key, label) in stages) {
      List<int> values(bool early) => [
        for (final s in samples)
          if ((s['mode'] ?? '?') == mode && (phase(s) == 'turns1-2') == early)
            ?n(s, key),
      ];
      final early = values(true);
      final late = values(false);
      if (early.isEmpty && late.isEmpty) continue;
      final e = median(List.of(early));
      final l = median(List.of(late));
      String cell(int? v, int count) => v == null ? '-' : '$v (n=$count)';
      stdout.writeln(
        '${label.padRight(44)} ${cell(e, early.length).padLeft(12)} '
        '${cell(l, late.length).padLeft(12)} '
        '${(e == null || l == null ? '-' : '${l - e}').padLeft(7)}',
      );
    }
    stdout.writeln('');
  }

  final kinds = samples.map((s) => s['kind'] ?? '?').toSet().toList()..sort();
  stdout.writeln(
    'kind            n  audible  median_eos_to_audible  worst  median_first_interim',
  );
  for (final kind in kinds) {
    final group = samples.where((s) => (s['kind'] ?? '?') == kind).toList();
    final audible = [
      for (final s in group)
        if (s['outcome'] == 'audible') ?n(s, 'gap_eos_to_audible_ms'),
    ];
    final interim = [for (final s in group) ?n(s, 'first_interim_ms')];
    final worst = audible.isEmpty ? null : (audible.toList()..sort()).last;
    stdout.writeln(
      '${kind.padRight(14)} ${group.length.toString().padLeft(2)}  '
      '${audible.length.toString().padLeft(7)}  '
      '${(median(List.of(audible))?.toString() ?? '-').padLeft(21)}  '
      '${(worst?.toString() ?? '-').padLeft(5)}  '
      '${(median(interim)?.toString() ?? '-').padLeft(20)}',
    );
  }
  stdout.writeln('\nSlow (> 2500 ms) or failed samples:');
  const keys = [
    'outcome',
    'mode',
    'turn',
    'kind',
    'route',
    'utterance_id',
    'first_interim_ms',
    'eos_ms',
    'gap_eos_to_first_reply_audio_ms',
    'client_hold_ms',
    'gap_first_reply_audio_to_audible_ms',
    'gap_eos_to_audible_ms',
    'provider_interrupt_ms',
    'stale_audio_ms',
    'last_stale_audio_ms',
    'cancelled_turn_complete_ms',
    'interrupt_ack_ms',
    'mic_gap_max_ms',
    'bytes_sent',
    'first_final_transcript_ms',
    'first_interim_field_ms',
    'gap_cutoff_to_provider_interrupt_ms',
    'assist_cancel_ms',
    'gap_assist_cancel_to_provider_interrupt_ms',
  ];
  for (final s in samples) {
    final total = n(s, 'gap_eos_to_audible_ms');
    if (s['outcome'] == 'audible' && total != null && total <= 2500) continue;
    stdout.writeln(keys.map((k) => '$k=${s[k] ?? '-'}').join(' '));
  }
}
