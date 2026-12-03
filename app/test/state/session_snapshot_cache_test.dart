// The app-layer store behind the local session snapshot cache: persists the
// authoritative snapshot for (account, host, session), isolated per account,
// cleared on logout, bounded by LRU session count and a per-file size guard.
// The read returns the wire frame ready for `parseFollowFrame`.

import 'dart:io';

import 'package:xagent/state/session_snapshot_cache.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

SessionSnapshotEvent _snapshot({int records = 3}) => SessionSnapshotEvent(
  sessionId: 's1',
  header: SessionHeader(
    id: 's1',
    version: 4,
    createdAt: DateTime.fromMillisecondsSinceEpoch(1750000000000),
    isSeeded: false,
    origin: 'claude',
  ),
  cursor: records,
  events: [
    for (var i = 1; i <= records; i++)
      SessionLogEvent.fromJson({
        'seq': i,
        'time': 1750000000000 + i,
        'type': i == records ? 'turn/end' : 'user/message',
        'data': i == records ? {'turn': 1, 'reason': 'done'} : {'id': 'm$i', 'role': 'user', 'content': [{'type': 'text', 'text': 'hi $i'}], 'source': {'kind': 'user'}},
      }),
  ],
  hasMore: false,
  projections: const SessionProjections(-1, {'title': 'cached'}),
  assistantRevision: null,
  activeAttempt: null,
);

void main() {
  late Directory tmp;
  late SessionSnapshotCache cache;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('snapshot-cache-test-');
    cache = SessionSnapshotCache(Directory('${tmp.path}/root'));
  });

  tearDown(() => tmp.delete(recursive: true));

  test('write then read recovers the snapshot byte-equal on the folded fields', () async {
    await cache.write('acct-a', 'mac', 's1', _snapshot());
    final frame = await cache.read('acct-a', 'mac', 's1');
    expect(frame, isNotNull);
    final decoded = parseFollowFrame('s1', frame!) as SessionSnapshotEvent;
    expect(decoded.cursor, 3);
    expect(decoded.header.origin, 'claude');
    expect(decoded.projections.title, 'cached');
    expect(decoded.events.map((e) => e.seq), [1, 2, 3]);
    expect(decoded.events[0].data['id'], 'm1');
  });

  test('a missing snapshot reads null', () async {
    expect(await cache.read('acct-a', 'mac', 'nope'), isNull);
  });

  test('accounts are isolated: a different account cannot see the cache', () async {
    await cache.write('acct-a', 'mac', 's1', _snapshot());
    expect(await cache.read('acct-b', 'mac', 's1'), isNull);
    expect(await cache.read('acct-a', 'mac', 's1'), isNotNull);
  });

  test('hosts are isolated: a different host cannot see the cache', () async {
    await cache.write('acct-a', 'mac', 's1', _snapshot());
    expect(await cache.read('acct-a', 'nas', 's1'), isNull);
  });

  test('clearAccount drops only that account, leaving others intact', () async {
    await cache.write('acct-a', 'mac', 's1', _snapshot());
    await cache.write('acct-b', 'mac', 's1', _snapshot());
    await cache.clearAccount('acct-a');
    expect(await cache.read('acct-a', 'mac', 's1'), isNull);
    expect(await cache.read('acct-b', 'mac', 's1'), isNotNull);
  });

  test('LRU: writing beyond the session cap evicts the least-recently-used', () async {
    final small = SessionSnapshotCache(Directory('${tmp.path}/root'), maxSessions: 2);
    // Cap 2. Write s1, s2, then s1 again (refresh), then s3 → evicts s2.
    await small.write('acct-a', 'mac', 's1', _snapshot(records: 1));
    await small.write('acct-a', 'mac', 's2', _snapshot(records: 2));
    await small.write('acct-a', 'mac', 's1', _snapshot(records: 1));
    await small.write('acct-a', 'mac', 's3', _snapshot(records: 3));
    expect(await small.read('acct-a', 'mac', 's1'), isNotNull, reason: 'refreshed, still kept');
    expect(await small.read('acct-a', 'mac', 's3'), isNotNull, reason: 'just written');
    expect(await small.read('acct-a', 'mac', 's2'), isNull, reason: 'evicted as least recent');
  });

  test('size guard: an oversized snapshot is not written and reads null', () async {
    // A cap below the snapshot's own byte length skips the write entirely.
    final smallCap = SessionSnapshotCache(Directory('${tmp.path}/root'), maxBytes: 16);
    await smallCap.write('acct-a', 'mac', 's1', _snapshot());
    expect(await smallCap.read('acct-a', 'mac', 's1'), isNull, reason: 'oversized write was skipped');
    expect(await cache.read('acct-a', 'mac', 's1'), isNull, reason: 'no file landed under the shared root');
  });

  test('a corrupt or truncated file reads null without throwing', () async {
    await cache.write('acct-a', 'mac', 's1', _snapshot());
    final file = File('${tmp.path}/root/acct-a/mac/s1.json');
    await file.writeAsString('{"type":"snapshot","cursor":');
    expect(await cache.read('acct-a', 'mac', 's1'), isNull);
  });
}
