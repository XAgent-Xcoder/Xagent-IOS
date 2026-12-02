import 'dart:async';

/// The trace for the recovery association in progress on this device.
///
/// [startRecoveryAssociation] (the foreground-resume handler) creates it;
/// every other anchor stamps through it. [endRecoveryAssociation] finalizes
/// it, delivers the record to [recoveryTraceSink], and clears the active
/// trace so subsequent ordinary reconnects (network blips while the app is in
/// the foreground) stop stamping the finished recovery. Null while no
/// association is in flight — anchor calls then no-op.
RecoveryTrace? activeRecoveryTrace;

/// Where a finished association's record goes. The app's orchestrator sets
/// this to a log sink; tests set it to a capture list. Null delivers only to
/// [recentRecoveryRecords]. The measurement is taken either way; delivery is a
/// separate concern.
void Function(RecoveryTraceRecord record)? recoveryTraceSink;

/// The last [maxRecentRecoveryRecords] finished associations, oldest first.
/// The app (or a debug surface) reads this to report T4−T0, T6−T0, T7−T0.
/// Always populated by [endRecoveryAssociation] regardless of the sink.
final List<RecoveryTraceRecord> recentRecoveryRecords = [];
const int maxRecentRecoveryRecords = 32;

void _defaultSink(RecoveryTraceRecord record) {
  recentRecoveryRecords.add(record);
  if (recentRecoveryRecords.length > maxRecentRecoveryRecords) {
    recentRecoveryRecords.removeAt(0);
  }
}

/// Begin a new recovery association. Returns the fresh trace so the T0 anchor
/// can stamp it immediately. Any live association is ended first (a new resume
/// discards the previous, uninteracted one).
RecoveryTrace startRecoveryAssociation() {
  if (activeRecoveryTrace != null) endRecoveryAssociation();
  final trace = RecoveryTrace()..record(RecoveryPoint.t0Foreground);
  activeRecoveryTrace = trace;
  return trace;
}

/// End the active association: finalize, deliver, clear. A no-op when no
/// association is in flight. The caller (the T7 anchor, the background hook,
/// or a new resume) does not keep the returned record — delivery to
/// [recoveryTraceSink] is what persists it.
RecoveryTraceRecord? endRecoveryAssociation() {
  final trace = activeRecoveryTrace;
  if (trace == null) return null;
  activeRecoveryTrace = null;
  final record = trace.finalize();
  _defaultSink(record); // always captured, even with no custom sink
  recoveryTraceSink?.call(record);
  return record;
}

/// One point on the T0–T7 recovery timeline. The eight points are defined
/// by the spec's "measurement points and metrics correspondence" table;
/// a skipped phase is simply absent from [RecoveryTraceRecord.stamps].
enum RecoveryPoint {
  t0Foreground,
  t1ProbeEnd,
  t2ChannelSelected,
  t3HandshakeDone,
  t4HostReady,
  t5SnapshotArrived,
  t6LatestRendered,
  t7HostAck,
}

/// A monotonic-clock recorder for one foreground-recovery association.
///
/// Each stamp carries the [Stopwatch.elapsed] at record time (the authoritative
/// value for durations — immune to wall-clock drift and NTP adjustments, as the
/// spec's "record T0–T7 on the phone's monotonic clock" requires) and a wall
/// clock for correlation with logs. [generation] distinguishes the current
/// recovery attempt from an earlier one whose callbacks may arrive late: a
/// point stamped by a later generation is not overwritten by an earlier one.
/// `null` generation means last-write-wins (points outside the mux
/// generation, e.g. T0/T7).
class RecoveryTrace {
  final String associationId;
  final Stopwatch _clock;

  /// point → (monotonic offset, wall clock, detail, generation).
  final Map<RecoveryPoint, (Duration, DateTime, String?, int)> _stamps = {};

  RecoveryTrace()
      : associationId =
            DateTime.now().microsecondsSinceEpoch.toRadixString(36),
        _clock = Stopwatch()..start();

  void record(RecoveryPoint point, {String? detail, int? generation}) {
    final existing = _stamps[point];
    if (existing != null && generation != null && existing.$4 > generation) {
      return;
    }
    _stamps[point] = (_clock.elapsed, DateTime.now(), detail, generation ?? 0);
  }

  /// Read a stamp's (monotonic offset, wall clock, detail, generation).
  (Duration, DateTime, String?, int)? stamp(RecoveryPoint point) => _stamps[point];

  /// Freeze the clock and produce the immutable record. Durations are taken
  /// from the monotonic offsets, so `record.delta(a, b)` is exact even if the
  /// wall clock moved during the association.
  RecoveryTraceRecord finalize() {
    _clock.stop();
    return RecoveryTraceRecord(
      associationId: associationId,
      stamps: Map.unmodifiable(_stamps),
    );
  }
}

/// An immutable record of one recovery association's timestamps.
class RecoveryTraceRecord {
  final String associationId;
  final Map<RecoveryPoint, (Duration, DateTime, String?, int)> stamps;
  const RecoveryTraceRecord({
    required this.associationId,
    required this.stamps,
  });

  /// Monotonic offset of [point], or null if it was never stamped.
  Duration? durationOf(RecoveryPoint point) => stamps[point]?.$1;

  /// The monotonic span from [from] to [to]; null if either was not stamped.
  Duration? delta(RecoveryPoint from, RecoveryPoint to) {
    final a = durationOf(from);
    final b = durationOf(to);
    if (a == null || b == null) return null;
    return b - a;
  }

  /// Monotonic offset from the association start (T0) to T4 — the "connection
  /// restored" duration the spec's first phase measures. Null until T4 is
  /// stamped.
  Duration? get connectionRestored => delta(RecoveryPoint.t0Foreground, RecoveryPoint.t4HostReady);

  /// Wall-clock moment of a stamp, for correlation with logs.
  DateTime? wallClockOf(RecoveryPoint point) => stamps[point]?.$2;
}
