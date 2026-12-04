// Task 5 acceptance: liveActivity/track integration.
// ① trackLiveActivity calls the new unified endpoint; an older Host that
//    refuses it (METHOD_NOT_ALLOWED) falls back to managedAgent/trackLiveActivity.
// ② Sticky card-switch: peek a new session's snapshot without tearing down the
//    current card, then start() with the pre-fetched snapshot.
import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xagent/notify/host_live_activity.dart';

void main() {
  group('trackLiveActivity endpoint', () {
    test('calls liveActivity/track first and parses source', () async {
      final carrier = _StubCarrier()
        ..on('liveActivity/track', (_) => {
          'runRef': 'r1',
          'state': 'running',
          'revision': 1,
          'occurredAt': 1700000000,
          'source': 'dsh',
        });
      final client = _stubClient(carrier);
      final snapshot = await trackLiveActivity(client, 's1');
      expect(carrier.calls.single, 'liveActivity/track');
      expect(snapshot.runRef, 'r1');
      expect(snapshot.source, 'dsh', reason: 'the new endpoint reports the Host source');
    });

    test('an older Host refusing liveActivity/track falls back to managedAgent', () async {
      final carrier = _StubCarrier()
        ..on('liveActivity/track', (_) => throw const DshRemoteException('METHOD_NOT_ALLOWED', 'not available', {}))
        ..on('managedAgent/trackLiveActivity', (_) => {
          'runRef': 'r2',
          'state': 'running',
          'revision': 1,
          'occurredAt': 1700000000,
          // Old Hosts do not report a source.
        });
      final client = _stubClient(carrier);
      final snapshot = await trackLiveActivity(client, 's1');
      expect(carrier.calls, ['liveActivity/track', 'managedAgent/trackLiveActivity']);
      expect(snapshot.runRef, 'r2');
      expect(snapshot.source, isNull, reason: 'the fallback path has no source field');
    });

    test('TURN_NOT_ACTIVE surfaces as the no-active-turn error, not a fallback', () async {
      final carrier = _StubCarrier()
        ..on('liveActivity/track', (_) => throw const DshRemoteException('TURN_NOT_ACTIVE', 'no turn', {}));
      final client = _stubClient(carrier);
      expect(
        () => trackLiveActivity(client, 's1'),
        throwsA(isA<DshRemoteException>().having((e) => e.code, 'code', 'TURN_NOT_ACTIVE')),
        reason: 'TURN_NOT_ACTIVE is a valid answer (no active turn), not a missing endpoint',
      );
      expect(carrier.calls, ['liveActivity/track'], reason: 'no fallback: the turn is simply inactive');
    });
  });

  group('sticky card-switch', () {
    test('peek does not tear down the tracked card; start uses the peeked snapshot', () async {
      final fetched = <String>[];
      final activeTurns = <String, String>{'sA': 'runA'};
      final terminalTurns = <String, bool>{};
      final tracker = _StickyTracker(fetched, activeTurns, terminalTurns);
      // Start tracking A.
      expect(await tracker.start(host: 'relay:abc', sessionId: 'sA'), isTrue);
      expect(tracker.isTracking, isTrue);

      // B is a historical idle session: peek reports no active turn. A's card
      // stays up.
      expect(await tracker.peek('sB'), isNull, reason: 'B has no active turn');
      expect(tracker.isTracking, isTrue, reason: 'A is still tracked after a B peek that found nothing');
      expect(fetched, ['sA', 'sB'], reason: 'the peek did a real fetch for sB');

      // Now B starts a turn (the Host has one). The peek returns a snapshot.
      activeTurns['sB'] = 'runB';
      final b = await tracker.peek('sB');
      expect(b, isNotNull);
      expect(b!.runRef, 'runB');
      expect(tracker.isTracking, isTrue, reason: 'A is still tracked while B is being peeked');

      // Commit: start with the peeked snapshot. A's card ends, B's begins.
      // preFetched reuses the peek's result, so start does NOT fetch a third
      // time for sB.
      expect(await tracker.start(host: 'relay:abc', sessionId: 'sB', preFetched: b), isTrue);
      expect(tracker.activeRunRef, 'runB');
      // start(sA) fetched sA; the first peek(sB) fetched sB (found nothing);
      // the second peek(sB) fetched sB again (found the new turn). start(sB,
      // preFetched:) must NOT fetch a third time — it reuses the peek's snapshot.
      expect(fetched, ['sA', 'sB', 'sB'], reason: 'two peeks fetched sB twice; preFetched reuses, no third fetch');
    });

    test('peek that finds a terminal run is reported, not torn down', () async {
      final fetched = <String>[];
      final activeTurns = <String, String>{'sA': 'runA'};
      final terminalTurns = <String, bool>{'sA': true};
      final tracker = _StickyTracker(fetched, activeTurns, terminalTurns);
      expect(await tracker.start(host: 'relay:abc', sessionId: 'sA'), isTrue);
      // A's own turn is terminal. A peek of A returns the terminal snapshot but
      // does not tear A down (peek is read-only).
      final snap = await tracker.peek('sA');
      expect(snap, isNotNull);
      expect(snap!.isTerminal, isTrue);
      expect(tracker.isTracking, isTrue, reason: 'peek never stops the tracked card');
    });
  });
}

/// A carrier whose `call` dispatches by endpoint. `on` registers a handler;
/// a handler that throws models an endpoint refusal (METHOD_NOT_ALLOWED, etc.).
class _StubCarrier extends DshCarrier {
  final calls = <String>[];
  final _handlers = <String, Object? Function(Map<String, Object?>)>{};

  void on(String endpoint, Object? Function(Map<String, Object?>) handler) => _handlers[endpoint] = handler;

  @override
  String get kind => 'stub';

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    calls.add(endpoint);
    final handler = _handlers[endpoint];
    if (handler == null) {
      return const RpcError(DshRemoteException('gateway/not-found', 'no handler', {}));
    }
    try {
      return RpcOk(handler(args));
    } on DshRemoteException catch (error) {
      return RpcError(error);
    }
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) async => throw UnimplementedError('no mux in this test');

  @override
  Future<void> close() async {}
}

DshClient _stubClient(_StubCarrier carrier) => DshClient.withCarrier(carrier);

/// A LiveActivityTracker that reports which sessions have active turns.
class _StickyTracker extends LiveActivityTracker {
  _StickyTracker(this.fetched, this.activeTurns, this.terminalTurns)
    : super(
        fetchSnapshot: (sid) async {
          fetched.add(sid);
          final run = activeTurns[sid];
          if (run == null) throw const DshRemoteException('TURN_NOT_ACTIVE', 'no active turn', {});
          return LiveSnapshot(
            runRef: run,
            state: terminalTurns[sid] == true ? 'done' : 'running',
            revision: 1,
            occurredAt: 1700000000,
            source: 'dsh',
          );
        },
        hostLive: ({required String host, required String sessionId, required LiveSnapshot snapshot}) {},
        hostLiveEnd: () {},
        registerToken: (a, b, c) async {},
        endSubscription: (a, b, c) async {},
      );

  final List<String> fetched;
  final Map<String, String> activeTurns;
  final Map<String, bool> terminalTurns;
}
