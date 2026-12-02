import 'dart:async';

/// The trace for the recovery association in progress on this device.
///
/// Set by the foreground-resume handler (the T0 site); every other anchor
/// stamps through it. Null when no recovery is in flight — anchors then
/// no-op, so this is safe to call from any code path. The orchestrator that
/// clears it (after T7 or on app background) is a follow-up; until then a
/// stale trace simply accumulates stamps for one association.
RecoveryTrace? activeRecoveryTrace;

/// One point on the T0–T7 recovery timeline. The eight points are defined
/// by the spec's "measurement points and metrics correspondence" table;
/// a skipped phase is simply absent from [RecoveryTrace.stamps].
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
/// Stamps are kept per [RecoveryPoint]. [generation] distinguishes the
/// current recovery attempt from an earlier one whose callbacks may arrive
/// late: a point stamped by a later generation is not overwritten by an
/// earlier one. `null` generation means "no generation tracking" — the first
/// stamp wins and later stamps replace it (used for points outside the
/// mux generation, e.g. T0/T7).
class RecoveryTrace {
  final String associationId;
  final Stopwatch _clock;

  /// point → (wall-clock, detail, generation).
  final Map<RecoveryPoint, (DateTime, String?, int)> _stamps = {};

  RecoveryTrace()
      : associationId =
            DateTime.now().microsecondsSinceEpoch.toRadixString(36),
        _clock = Stopwatch()..start();

  /// Record [point]. [generation] is the mux generation number (T4 only) or
  /// omitted. [detail] is free text — the operation kind at T7, the channel
  /// path at T2, etc.
  ///
  /// Without a generation, stamps are last-write-wins. With one, a stale
  /// callback from a lower generation never replaces a stamp from a higher
  /// generation (an earlier attempt's late `ready` can't clobber the current
  /// one).
  void record(RecoveryPoint point, {String? detail, int? generation}) {
    final existing = _stamps[point];
    if (existing != null && generation != null && existing.$3 > generation) {
      return;
    }
    _stamps[point] = (DateTime.now(), detail, generation ?? 0);
  }

  /// Read a stamp's (wall-clock, detail, generation) without copying.
  /// Null if the point was never stamped.
  (DateTime, String?, int)? stamp(RecoveryPoint point) => _stamps[point];

  Future<RecoveryTraceRecord> finalize() async {
    _clock.stop();
    return RecoveryTraceRecord(
      associationId: associationId,
      stamps: Map.unmodifiable(_stamps),
    );
  }
}

/// An immutable record of one recovery attempt's timestamps.
class RecoveryTraceRecord {
  final String associationId;
  final Map<RecoveryPoint, (DateTime, String?, int)> stamps;
  const RecoveryTraceRecord({
    required this.associationId,
    required this.stamps,
  });

  DateTime? get t0 => stamps[RecoveryPoint.t0Foreground]?.$1;
  DateTime? get t4 => stamps[RecoveryPoint.t4HostReady]?.$1;
}
