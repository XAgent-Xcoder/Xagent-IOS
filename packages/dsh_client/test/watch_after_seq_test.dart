import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

import 'support/fake_dsh.dart';
import 'support/history_fill_harness.dart' show historyFrame;

Map<String, Object?> _eventMap(int seq) => (historyFrame(seq)['event'] as Map).cast<String, Object?>();

Map<String, Object?> _snapshotFrame({
  required int cursor,
  required List<int> seqs,
  bool hasMore = true,
}) => {
  'type': 'snapshot',
  'header': {'id': 's1', 'version': 4, 'createdAt': 1750000000000, 'isSeeded': false},
  'cursor': cursor,
  'records': [
    for (final seq in seqs) {'event': _eventMap(seq)},
  ],
  'hasMore': hasMore,
  'projections': {'asOfSeq': cursor, 'values': <String, Object?>{}},
};

void main() {
  test('afterSeq resumes incrementally, emits isResync=true, and fills only [afterSeq+1, firstSeq)', () async {
    final host = await FakeDsh.start();
    final pageRequests = <Map<String, Object?>>[];
    Map<String, Object?>? followReq;

    host.handlers['session/page'] = (body) {
      final req = body['request'] as Map<String, Object?>;
      pageRequests.add(req);
      return {
        'ok': true,
        'value': {
          'records': [
            for (final seq in [6, 7, 8]) {'event': _eventMap(seq)},
          ],
          'hasMore': true,
        },
      };
    };
    host.onOpen = (socket, streamId, endpoint, payload) {
      if (endpoint != 'session/follow') return;
      followReq = ((payload['args'] as Map?)?['request'] as Map?)?.cast<String, Object?>();
      socket.item(streamId, _snapshotFrame(cursor: 10, seqs: [9, 10]));
    };

    final client = await DshClient.connect(baseUri: host.baseUri, token: FakeDsh.token);
    addTearDown(() async {
      await client.close();
      await host.close();
    });

    final received = <DshEvent>[];
    final filledAll = Completer<void>();
    final sub = client
        .watch(
          's1',
          options: const WatchOptions(
            afterSeq: 5,
            sendAfterSeq: false,
            snapshotFirst: true,
            turnWindow: TurnWindow(1, 1),
            maxMessages: 20,
          ),
        )
        .listen((event) {
          received.add(event);
          final seqs = received.whereType<SessionLogEvent>().map((e) => e.seq).toSet();
          if (seqs.containsAll(const {6, 7, 8}) && !filledAll.isCompleted) {
            filledAll.complete();
          }
        });
    addTearDown(sub.cancel);

    await filledAll.future.timeout(const Duration(seconds: 5));
    expect(followReq?.containsKey('afterSeq'), isFalse, reason: 'legacy Host safety: sendAfterSeq defaults false');
    final snap = received.whereType<SessionSnapshotEvent>().single;
    expect(snap.isResync, isTrue, reason: 'cursor >= afterSeq merges without wiping SQLite history');
    expect(snap.events.map((e) => e.seq), [9, 10]);
    expect(pageRequests, hasLength(1));
    expect(pageRequests.single['beforeSeq'], 9);
    expect(received.whereType<SessionLogEvent>().map((e) => e.seq), [6, 7, 8]);
  });

  test('sendAfterSeq=true includes afterSeq on session/follow request', () async {
    final host = await FakeDsh.start();
    Map<String, Object?>? followReq;
    host.onOpen = (socket, streamId, endpoint, payload) {
      if (endpoint != 'session/follow') return;
      followReq = ((payload['args'] as Map?)?['request'] as Map?)?.cast<String, Object?>();
      socket.item(streamId, _snapshotFrame(cursor: 5, seqs: const []));
    };

    final client = await DshClient.connect(baseUri: host.baseUri, token: FakeDsh.token);
    addTearDown(() async {
      await client.close();
      await host.close();
    });

    final gotSnap = Completer<SessionSnapshotEvent>();
    final sub = client
        .watch(
          's1',
          options: const WatchOptions(afterSeq: 5, sendAfterSeq: true),
        )
        .listen((event) {
          if (event is SessionSnapshotEvent && !gotSnap.isCompleted) gotSnap.complete(event);
        });
    addTearDown(sub.cancel);

    final snap = await gotSnap.future.timeout(const Duration(seconds: 5));
    expect(followReq?['afterSeq'], 5);
    expect(snap.isResync, isTrue);
    expect(snap.events, isEmpty, reason: 'no changes since afterSeq=5');
  });

  test('diverged Host cursor behind afterSeq falls back to full replacement (isResync=false)', () async {
    final host = await FakeDsh.start();
    host.onOpen = (socket, streamId, endpoint, args) {
      if (endpoint != 'session/follow') return;
      socket.item(streamId, _snapshotFrame(cursor: 2, seqs: [1, 2], hasMore: false));
    };

    final client = await DshClient.connect(baseUri: host.baseUri, token: FakeDsh.token);
    addTearDown(() async {
      await client.close();
      await host.close();
    });

    final gotSnap = Completer<SessionSnapshotEvent>();
    final sub = client
        .watch(
          's1',
          options: const WatchOptions(afterSeq: 10),
        )
        .listen((event) {
          if (event is SessionSnapshotEvent && !gotSnap.isCompleted) gotSnap.complete(event);
        });
    addTearDown(sub.cancel);

    final snap = await gotSnap.future.timeout(const Duration(seconds: 5));
    expect(snap.isResync, isFalse, reason: 'Host cursor 2 < cached afterSeq 10 must replace stale cache');
    expect(snap.cursor, 2);
    expect(snap.events.map((e) => e.seq), [1, 2]);
  });
}
