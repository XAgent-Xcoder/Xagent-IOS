// The app-layer store behind the local session snapshot cache: persists the
// authoritative snapshot for (account, host, session), isolated per account,
// cleared on logout, bounded by LRU session count and a per-file size guard.
// The read returns the validated snapshot, already parsed by the cache.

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

  tearDown(() async {
    cache.close();
    await tmp.delete(recursive: true);
  });

  test('write then read recovers the snapshot byte-equal on the folded fields', () async {
    await cache.write('acct-a', 'mac', 's1', _snapshot());
    final snapshot = await cache.read('acct-a', 'mac', 's1');
    expect(snapshot, isA<SessionSnapshotEvent>());
    final decoded = snapshot!;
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

  test('a corrupt or truncated database reads null without throwing and recovers on write', () async {
    await cache.write('acct-a', 'mac', 's1', _snapshot());
    cache.close();
    final file = File('${tmp.path}/root/acct-a.db');
    await file.writeAsString('not-a-valid-sqlite-database-header');
    expect(await cache.read('acct-a', 'mac', 's1'), isNull);
    // Subsequent write recreates the database cleanly.
    await cache.write('acct-a', 'mac', 's1', _snapshot(records: 2));
    final recovered = await cache.read('acct-a', 'mac', 's1');
    expect(recovered?.events.map((e) => e.seq), [1, 2]);
  });

  test('appendEvents incrementally persists live events across reopen', () async {
    await cache.write('acct-a', 'mac', 's1', _snapshot(records: 2));
    final extra = [
      SessionLogEvent.fromJson({
        'seq': 3,
        'time': 1750000000003,
        'type': 'user/message',
        'data': {
          'id': 'm3',
          'role': 'user',
          'content': [{'type': 'text', 'text': 'hi 3'}],
          'source': {'kind': 'user'},
        },
      }),
      SessionLogEvent.fromJson({
        'seq': 4,
        'time': 1750000000004,
        'type': 'turn/end',
        'data': {'turn': 2, 'reason': 'done'},
      }),
    ];
    await cache.appendEvents('acct-a', 'mac', 's1', extra, cursor: 4);
    cache.close();

    final reopened = SessionSnapshotCache(Directory('${tmp.path}/root'));
    addTearDown(reopened.close);
    final loaded = await reopened.read('acct-a', 'mac', 's1');
    expect(loaded, isNotNull);
    expect(loaded!.cursor, 4);
    expect(loaded.events.map((e) => e.seq), [1, 2, 3, 4]);
    expect(loaded.events[2].data['id'], 'm3');
  });

  test('fresh window snapshot merges with persisted older history instead of wiping it', () async {
    // Initial snapshot holds seq 4..5 with hasMore=true.
    final initial = SessionSnapshotEvent(
      sessionId: 's1',
      header: _snapshot().header,
      cursor: 5,
      events: [
        for (var i = 4; i <= 5; i++)
          SessionLogEvent.fromJson({
            'seq': i,
            'time': 1750000000000 + i,
            'type': 'user/message',
            'data': {
              'id': 'm$i',
              'role': 'user',
              'content': [{'type': 'text', 'text': 'hi $i'}],
              'source': {'kind': 'user'},
            },
          }),
      ],
      hasMore: true,
      projections: const SessionProjections(-1, {'title': 'merged'}),
      assistantRevision: null,
      activeAttempt: null,
    );
    await cache.write('acct-a', 'mac', 's1', initial);

    // User scrolls back (loadOlder) and persists seq 1..3 with hasMore=false.
    await cache.appendEvents(
      'acct-a',
      'mac',
      's1',
      [
        for (var i = 1; i <= 3; i++)
          SessionLogEvent.fromJson({
            'seq': i,
            'time': 1750000000000 + i,
            'type': 'user/message',
            'data': {
              'id': 'm$i',
              'role': 'user',
              'content': [{'type': 'text', 'text': 'hi $i'}],
              'source': {'kind': 'user'},
            },
          }),
      ],
      hasMore: false,
    );

    // Next cold start reconnect receives a new narrow window seq 5..6 (hasMore=true).
    final nextWindow = SessionSnapshotEvent(
      sessionId: 's1',
      header: _snapshot().header,
      cursor: 6,
      events: [
        for (var i = 5; i <= 6; i++)
          SessionLogEvent.fromJson({
            'seq': i,
            'time': 1750000000000 + i,
            'type': 'user/message',
            'data': {
              'id': 'm$i',
              'role': 'user',
              'content': [{'type': 'text', 'text': 'hi $i'}],
              'source': {'kind': 'user'},
            },
          }),
      ],
      hasMore: true,
      projections: const SessionProjections(-1, {'title': 'merged'}),
      assistantRevision: null,
      activeAttempt: null,
    );
    await cache.write('acct-a', 'mac', 's1', nextWindow);

    final loaded = await cache.read('acct-a', 'mac', 's1');
    expect(loaded, isNotNull);
    expect(loaded!.cursor, 6);
    expect(loaded.hasMore, isFalse, reason: 'older persisted history already reached seq 1');
    expect(loaded.events.map((e) => e.seq), [1, 2, 3, 4, 5, 6]);
  });

  test('deleteSession removes only the target session', () async {
    await cache.write('acct-a', 'mac', 's1', _snapshot(records: 2));
    await cache.write('acct-a', 'mac', 's2', _snapshot(records: 3));
    await cache.deleteSession('acct-a', 'mac', 's1');
    expect(await cache.read('acct-a', 'mac', 's1'), isNull);
    expect(await cache.read('acct-a', 'mac', 's2'), isNotNull);
  });

  test('tail-window read caps events and sets hasMore when older rows remain in SQLite', () async {
    await cache.write('acct-a', 'mac', 's1', _snapshot(records: 10));
    final tail = await cache.read('acct-a', 'mac', 's1', maxTailEvents: 3);
    expect(tail, isNotNull);
    expect(tail!.events.map((e) => e.seq), [8, 9, 10]);
    expect(tail.hasMore, isTrue, reason: 'seq 1..7 remain in SQLite');

    final page1 = await cache.pageBefore('acct-a', 'mac', 's1', beforeSeq: 8, maxEvents: 3);
    expect(page1, isNotNull);
    expect(page1!.events.map((e) => e.seq), [5, 6, 7]);
    expect(page1.hasMore, isTrue);

    final page2 = await cache.pageBefore('acct-a', 'mac', 's1', beforeSeq: 5, maxEvents: 10);
    expect(page2, isNotNull);
    expect(page2!.events.map((e) => e.seq), [1, 2, 3, 4]);
    expect(page2.hasMore, isFalse, reason: 'reached seq 1 and meta.has_more is false');

    expect(await cache.pageBefore('acct-a', 'mac', 's1', beforeSeq: 1), isNull);
  });

  test('credentials are masked before hitting SQLite', () async {
    final secretSnap = SessionSnapshotEvent(
      sessionId: 's1',
      header: _snapshot().header,
      cursor: 1,
      events: [
        SessionLogEvent.fromJson({
          'seq': 1,
          'time': 1750000000001,
          'type': 'user/message',
          'data': {
            'id': 'm1',
            'role': 'user',
            'content': [
              {'type': 'text', 'text': 'key=sk-ant-secret12345678 token=ghp_1234567890abcdef1234'},
            ],
            'source': {'kind': 'user'},
          },
        }),
      ],
      hasMore: false,
      projections: const SessionProjections(1, {'title': 'Bearer abcdefghijklmnop1234'}),
      assistantRevision: null,
      activeAttempt: null,
    );
    await cache.write('acct-a', 'mac', 's1', secretSnap);
    final loaded = await cache.read('acct-a', 'mac', 's1');
    expect(loaded, isNotNull);
    final text = ((loaded!.events.single.data['content'] as List).first as Map)['text'] as String;
    expect(text, contains('[已脱敏]'));
    expect(text, isNot(contains('sk-ant-secret12345678')));
    expect(text, isNot(contains('ghp_1234567890abcdef1234')));
    expect(loaded.projections.title, 'Bearer [已脱敏]');
  });

  test('contiguity guard buffers high-seq gap until bridge arrives, without advancing cursor', () async {
    await cache.write('acct-a', 'mac', 's1', _snapshot(records: 2));
    // Simulate snapshotFirst tail window [5, 6] arriving before gap [3, 4].
    SessionLogEvent msg(int seq) => SessionLogEvent.fromJson({
      'seq': seq,
      'time': 1750000000000 + seq,
      'type': 'user/message',
      'data': {
        'id': 'm$seq',
        'role': 'user',
        'content': [
          {'type': 'text', 'text': 'hi $seq'},
        ],
        'source': {'kind': 'user'},
      },
    });
    await cache.appendEvents('acct-a', 'mac', 's1', [msg(5), msg(6)], cursor: 6);

    // SQLite must still hold only [1, 2] with cursor=2 (no permanent hole).
    final beforeBridge = await cache.read('acct-a', 'mac', 's1');
    expect(beforeBridge!.cursor, 2);
    expect(beforeBridge.events.map((e) => e.seq), [1, 2]);

    // Gap fill [3, 4] lands: buffered [5, 6] flush contiguously and cursor reaches 6.
    await cache.appendEvents('acct-a', 'mac', 's1', [msg(3), msg(4)]);
    final afterBridge = await cache.read('acct-a', 'mac', 's1');
    expect(afterBridge!.cursor, 6);
    expect(afterBridge.events.map((e) => e.seq), [1, 2, 3, 4, 5, 6]);
  });

  test('deleteHost drops only that host and default retention caps are raised', () async {
    expect(cache.maxSessions, 256);
    expect(cache.maxBytes, 64 * 1024 * 1024);

    await cache.write('ssh', 'box-1', 's1', _snapshot(records: 2));
    await cache.write('ssh', 'box-2', 's1', _snapshot(records: 2));
    await cache.deleteHost('ssh', 'box-1');
    expect(await cache.read('ssh', 'box-1', 's1'), isNull);
    expect(await cache.read('ssh', 'box-2', 's1'), isNotNull);
  });
}
