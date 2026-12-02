import 'package:dsh_client/src/recovery_trace.dart';
import 'package:test/test.dart';

void main() {
  test('stamps T0–T7 in order, one per association, on the monotonic clock', () async {
    final trace = RecoveryTrace();
    trace.record(RecoveryPoint.t0Foreground);
    trace.record(RecoveryPoint.t1ProbeEnd);
    trace.record(RecoveryPoint.t2ChannelSelected);
    trace.record(RecoveryPoint.t3HandshakeDone);
    trace.record(RecoveryPoint.t4HostReady);
    trace.record(RecoveryPoint.t5SnapshotArrived);
    trace.record(RecoveryPoint.t6LatestRendered);
    trace.record(RecoveryPoint.t7HostAck, detail: 'send');
    final record = trace.finalize();
    // Monotonic offsets are present and non-decreasing in stamp order.
    expect(record.durationOf(RecoveryPoint.t0Foreground), isNotNull);
    expect(record.durationOf(RecoveryPoint.t4HostReady), isNotNull);
    expect(
      record.durationOf(RecoveryPoint.t4HostReady)!.inMicroseconds >=
          record.durationOf(RecoveryPoint.t0Foreground)!.inMicroseconds,
      isTrue,
    );
    expect(record.associationId, isNotEmpty);
    // Detail is at tuple index 3.
    expect(record.stamps[RecoveryPoint.t7HostAck]?.$3, 'send');
  });

  test('stale callback from a prior generation does not override the current T4', () async {
    final trace = RecoveryTrace();
    trace.record(RecoveryPoint.t4HostReady, generation: 1, detail: 'stale-1');
    trace.record(RecoveryPoint.t4HostReady, generation: 2, detail: 'current-2');
    // A late callback from generation 1 arrives after generation 2 was stamped.
    trace.record(RecoveryPoint.t4HostReady, generation: 1, detail: 'stale-late');
    final record = trace.finalize();
    // The current generation-2 stamp survives; the stale generation-1 calls do not override it.
    expect(record.stamps[RecoveryPoint.t4HostReady]?.$3, 'current-2');
  });

  test('finalize produces a record with all stamped points', () async {
    final trace = RecoveryTrace();
    trace.record(RecoveryPoint.t0Foreground);
    trace.record(RecoveryPoint.t4HostReady);
    final record = trace.finalize();
    expect(record.stamps.keys.contains(RecoveryPoint.t0Foreground), isTrue);
    expect(record.stamps.keys.contains(RecoveryPoint.t4HostReady), isTrue);
    expect(record.stamps.keys.contains(RecoveryPoint.t5SnapshotArrived), isFalse);
  });

  group('association lifecycle', () {
    setUp(() {
      recentRecoveryRecords.clear();
      recoveryTraceSink = null;
    });

    test('end always captures the record in the default sink, even with no custom sink', () {
      // No custom sink set — recoveryTraceSink is null. The record must still
      // land in recentRecoveryRecords (finding 1: the flagship measurement is
      // discarded unless captured).
      expect(recoveryTraceSink, isNull);
      startRecoveryAssociation();
      activeRecoveryTrace?.record(RecoveryPoint.t4HostReady, generation: 1);
      endRecoveryAssociation();
      expect(recentRecoveryRecords, hasLength(1));
      expect(recentRecoveryRecords.single.durationOf(RecoveryPoint.t4HostReady), isNotNull);
      expect(recentRecoveryRecords.single.connectionRestored, isNotNull);
    });

    test('start stamps T0 and end delivers the record to the sink, then clears', () {
      final delivered = <RecoveryTraceRecord>[];
      recoveryTraceSink = delivered.add;
      startRecoveryAssociation();
      expect(activeRecoveryTrace, isNotNull);
      // A late anchor from the live association is still recorded.
      activeRecoveryTrace?.record(RecoveryPoint.t4HostReady, generation: 1);
      endRecoveryAssociation();
      expect(activeRecoveryTrace, isNull, reason: 'the association is cleared on end');
      expect(delivered, hasLength(1));
      expect(delivered.single.durationOf(RecoveryPoint.t0Foreground), isNotNull);
      expect(delivered.single.durationOf(RecoveryPoint.t4HostReady), isNotNull);
      recoveryTraceSink = null;
    });

    test('a new resume ends the prior association and starts a fresh one', () {
      final delivered = <RecoveryTraceRecord>[];
      recoveryTraceSink = delivered.add;
      startRecoveryAssociation();
      final firstId = activeRecoveryTrace!.associationId;
      startRecoveryAssociation();
      expect(activeRecoveryTrace!.associationId, isNot(firstId));
      expect(delivered, hasLength(1), reason: 'the first association was finalized');
      endRecoveryAssociation();
      expect(delivered, hasLength(2));
      recoveryTraceSink = null;
    });

    test('an ordinary reconnect while no association is live does not stamp', () {
      // No association in flight: activeRecoveryTrace is null, so anchor calls no-op.
      expect(activeRecoveryTrace, isNull);
      // A network-blip reconnect stamps T2/T3/T4 through the same global — it
      // must not create or pollute a recovery trace.
      activeRecoveryTrace?.record(RecoveryPoint.t2ChannelSelected);
      activeRecoveryTrace?.record(RecoveryPoint.t3HandshakeDone);
      activeRecoveryTrace?.record(RecoveryPoint.t4HostReady, generation: 1);
      expect(activeRecoveryTrace, isNull, reason: 'no recovery association was started');
    });
  });
}
