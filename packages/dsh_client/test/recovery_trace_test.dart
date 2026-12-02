import 'package:dsh_client/src/recovery_trace.dart';
import 'package:test/test.dart';

void main() {
  test('stamps T0–T7 in order, one per association', () async {
    final trace = RecoveryTrace();
    trace.record(RecoveryPoint.t0Foreground);
    trace.record(RecoveryPoint.t1ProbeEnd);
    trace.record(RecoveryPoint.t2ChannelSelected);
    trace.record(RecoveryPoint.t3HandshakeDone);
    trace.record(RecoveryPoint.t4HostReady);
    trace.record(RecoveryPoint.t5SnapshotArrived);
    trace.record(RecoveryPoint.t6LatestRendered);
    trace.record(RecoveryPoint.t7HostAck, detail: 'send');
    final record = await trace.finalize();
    expect(record.t0, isNotNull);
    expect(record.t4, isNotNull);
    expect(record.t4!.difference(record.t0!).inMilliseconds, greaterThanOrEqualTo(0));
    expect(record.associationId, isNotEmpty);
    expect(record.stamps[RecoveryPoint.t7HostAck]?.$2, 'send');
  });

  test('stale callback from a prior generation does not override the current T4', () async {
    final trace = RecoveryTrace();
    trace.record(RecoveryPoint.t4HostReady, generation: 1, detail: 'stale-1');
    trace.record(RecoveryPoint.t4HostReady, generation: 2, detail: 'current-2');
    // A late callback from generation 1 arrives after generation 2 was stamped.
    trace.record(RecoveryPoint.t4HostReady, generation: 1, detail: 'stale-late');
    final record = await trace.finalize();
    // The current generation-2 stamp survives; the stale generation-1 calls do not override it.
    expect(record.stamps[RecoveryPoint.t4HostReady]?.$2, 'current-2');
  });

  test('finalize produces a record with all stamped points', () async {
    final trace = RecoveryTrace();
    trace.record(RecoveryPoint.t0Foreground);
    trace.record(RecoveryPoint.t4HostReady);
    final record = await trace.finalize();
    expect(record.stamps.keys.contains(RecoveryPoint.t0Foreground), isTrue);
    expect(record.stamps.keys.contains(RecoveryPoint.t4HostReady), isTrue);
    expect(record.stamps.keys.contains(RecoveryPoint.t5SnapshotArrived), isFalse);
  });
}
