// The drawer's session list, like the chat transcript, must survive a
// disconnect. The sessionsProvider collapses to an empty list when the relay
// mux is reconnecting (readListLiveConnectionProvider → null). This store
// persists the last-known list per (account, host) so the drawer can show the
// cached conversations during a disconnect or cold start, and replace them with
// the authoritative list when the connection lands.
//
// The wire format is the session/list response shape, so readListCacheProvider
// can stamp cached rows and the host's in-place events (SessionAddedEvent,
// SessionStatusEvent, …) can update them without a fresh RPC.

import 'dart:io';

import 'package:xagent/state/session_list_cache.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tmp;
  late SessionListCache cache;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('session-list-cache-test-');
    cache = SessionListCache(Directory('${tmp.path}/root'));
  });

  tearDown(() => tmp.delete(recursive: true));

  List<SessionSummary> makeRows(int n) => [
    for (var i = 1; i <= n; i++)
      SessionSummary(
        sessionId: 's$i',
        updatedAt: DateTime.fromMillisecondsSinceEpoch(1750000000000 + i * 1000),
        running: i == n,
        blank: false,
        agentAvailable: true,
        projections: SessionProjections(1, {'title': 'Chat $i'}),
      ),
  ];

  test('write then read recovers the list with titles and ordering', () async {
    await cache.write('acct-a', 'mac', makeRows(4));
    final read = await cache.read('acct-a', 'mac');
    expect(read, isNotNull);
    expect(read!.length, 4);
    expect(read.map((s) => s.sessionId), ['s1', 's2', 's3', 's4']);
    expect(read[0].title, 'Chat 1');
    expect(read.last.running, isTrue, reason: 'the newest row is running');
    // Store preserves the write order (s1..s4 as given); the host's newest-first
    // sort is a UI concern, not a cache concern.
    expect(read.map((s) => s.updatedAt.millisecondsSinceEpoch),
        [1750000001000, 1750000002000, 1750000003000, 1750000004000]);
  });

  test('a missing list reads null', () async {
    expect(await cache.read('acct-a', 'mac'), isNull);
  });

  test('accounts are isolated: a different account cannot see the list', () async {
    await cache.write('acct-a', 'mac', makeRows(3));
    expect(await cache.read('acct-b', 'mac'), isNull);
    expect(await cache.read('acct-a', 'mac'), isNotNull);
  });

  test('hosts are isolated: a different host cannot see the list', () async {
    await cache.write('acct-a', 'mac', makeRows(3));
    expect(await cache.read('acct-a', 'nas'), isNull);
  });

  test('clearAccount drops only that account, leaving others intact', () async {
    await cache.write('acct-a', 'mac', makeRows(3));
    await cache.write('acct-b', 'mac', makeRows(2));
    await cache.clearAccount('acct-a');
    expect(await cache.read('acct-a', 'mac'), isNull);
    expect(await cache.read('acct-b', 'mac'), isNotNull);
  });

  test('size guard: an oversized list is not written and reads null', () async {
    final smallCap = SessionListCache(Directory('${tmp.path}/root'), maxBytes: 16);
    await smallCap.write('acct-a', 'mac', makeRows(3));
    expect(await smallCap.read('acct-a', 'mac'), isNull, reason: 'oversized write was skipped');
  });

  test('a corrupt or truncated file reads null without throwing', () async {
    await cache.write('acct-a', 'mac', makeRows(3));
    final file = File('${tmp.path}/root/acct-a/mac.json');
    await file.writeAsString('{"sessions":[{"sessionId":"s1",');
    expect(await cache.read('acct-a', 'mac'), isNull);
  });

  test('in-place session updates rewrite the list without a fresh read', () async {
    await cache.write('acct-a', 'mac', makeRows(3));
    // A new session is created while connected: the cache should learn of it.
    final updated = [...makeRows(3), makeRows(1).last.copyWith(updatedAt: DateTime.now(), running: false)];
    await cache.write('acct-a', 'mac', updated);
    final read = await cache.read('acct-a', 'mac');
    expect(read!.map((s) => s.sessionId), ['s1', 's2', 's3', 's1'], reason: 'the new row was appended');
    // A session is deleted: the row is gone from the next write.
    final deleted = read.where((s) => s.sessionId != 's3').toList();
    await cache.write('acct-a', 'mac', deleted);
    final afterDelete = await cache.read('acct-a', 'mac');
    expect(afterDelete!.map((s) => s.sessionId), ['s1', 's2', 's1']);
  });
}
