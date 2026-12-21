import 'dart:async';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xagent/state/idle_sync.dart';
import 'package:xagent/state/session_snapshot_cache.dart';

import '../plugins/support/fake_plugin_host.dart';

SessionLogEvent _msg(int seq, String text) => SessionLogEvent.fromJson({
  'seq': seq,
  'time': 1750000000000 + seq,
  'type': 'user/message',
  'data': {
    'id': 'm$seq',
    'role': 'user',
    'content': [
      {'type': 'text', 'text': text},
    ],
    'source': {'kind': 'user'},
  },
});

SessionSnapshotEvent _snap(
  String sessionId,
  List<int> seqs, {
  required int cursor,
  bool isResync = false,
}) => SessionSnapshotEvent(
  sessionId: sessionId,
  header: SessionHeader(
    id: sessionId,
    version: 4,
    createdAt: DateTime.fromMillisecondsSinceEpoch(1750000000000),
    isSeeded: false,
    origin: 'claude',
  ),
  cursor: cursor,
  events: [for (final s in seqs) _msg(s, 'msg-$s')],
  hasMore: false,
  projections: SessionProjections(cursor, {'title': 'Title $sessionId'}),
  assistantRevision: null,
  activeAttempt: null,
  isResync: isResync,
);

class _FakeWatchClient extends DshClient {
  _FakeWatchClient(this._responder) : super.withCarrier(FakePluginCarrier());

  final Stream<DshEvent> Function(String sessionId, WatchOptions options) _responder;
  final calls = <(String, WatchOptions)>[];

  @override
  Stream<DshEvent> watch(String sessionId, {WatchOptions options = const WatchOptions()}) {
    calls.add((sessionId, options));
    return _responder(sessionId, options);
  }
}

void main() {
  group('idleSyncTargets gate', () {
    final now = DateTime(2026, 12, 20, 12, 0);

    test('returns empty when disconnected, backgrounded, busy, pending, or throttled', () {
      expect(
        idleSyncTargets(
          connected: false,
          foreground: true,
          anyRunOnHost: false,
          anyPendingOnHost: false,
          recentSessionIds: const ['s1', 's2'],
          cachedSessionIds: const {},
          viewedSessions: const {},
          now: now,
          throttle: idleSyncThrottle,
          limit: 10,
        ),
        isEmpty,
      );
      expect(
        idleSyncTargets(
          connected: true,
          foreground: false,
          anyRunOnHost: false,
          anyPendingOnHost: false,
          recentSessionIds: const ['s1'],
          cachedSessionIds: const {},
          viewedSessions: const {},
          now: now,
          throttle: idleSyncThrottle,
          limit: 10,
        ),
        isEmpty,
      );
      expect(
        idleSyncTargets(
          connected: true,
          foreground: true,
          anyRunOnHost: true,
          anyPendingOnHost: false,
          recentSessionIds: const ['s1'],
          cachedSessionIds: const {},
          viewedSessions: const {},
          now: now,
          throttle: idleSyncThrottle,
          limit: 10,
        ),
        isEmpty,
      );
      expect(
        idleSyncTargets(
          connected: true,
          foreground: true,
          anyRunOnHost: false,
          anyPendingOnHost: true,
          recentSessionIds: const ['s1'],
          cachedSessionIds: const {},
          viewedSessions: const {},
          now: now,
          throttle: idleSyncThrottle,
          limit: 10,
        ),
        isEmpty,
      );
      expect(
        idleSyncTargets(
          connected: true,
          foreground: true,
          anyRunOnHost: false,
          anyPendingOnHost: false,
          recentSessionIds: const ['s1'],
          cachedSessionIds: const {},
          viewedSessions: const {},
          lastSync: now.subtract(const Duration(minutes: 2)),
          now: now,
          throttle: idleSyncThrottle,
          limit: 10,
        ),
        isEmpty,
      );
    });

    test('filters viewed and cached sessions and respects limit', () {
      final targets = idleSyncTargets(
        connected: true,
        foreground: true,
        anyRunOnHost: false,
        anyPendingOnHost: false,
        recentSessionIds: const ['s1', 's2', 's3', 's4', 's5'],
        cachedSessionIds: const {'s2'},
        viewedSessions: const {'s1'},
        lastSync: now.subtract(const Duration(minutes: 6)),
        now: now,
        throttle: idleSyncThrottle,
        limit: 2,
      );
      expect(targets, ['s3', 's4']);
    });
  });

  group('IdleSyncPass', () {
    late Directory tmp;
    late SessionSnapshotCache cache;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('idle-sync-pass-test-');
      cache = SessionSnapshotCache(Directory('${tmp.path}/root'));
    });

    tearDown(() async {
      cache.close();
      await tmp.delete(recursive: true);
    });

    test('saves first sync, appends incremental delta, skips upToDate, and yields on demand', () async {
      // Pre-seed s2 at cursor 2 (will be up-to-date) and s3 at cursor 2 (will receive delta 3..4).
      await cache.write('u1', 'mac', 's2', _snap('s2', [1, 2], cursor: 2));
      await cache.write('u1', 'mac', 's3', _snap('s3', [1, 2], cursor: 2));

      final client = _FakeWatchClient((id, options) {
        return switch (id) {
          's1' => Stream.value(_snap('s1', [1, 2], cursor: 2, isResync: false)),
          's2' => Stream.value(_snap('s2', const [], cursor: 2, isResync: true)),
          's3' => Stream.value(_snap('s3', [3, 4], cursor: 4, isResync: true)),
          's4' => Stream.value(_snap('s4', [1], cursor: 1, isResync: false)),
          _ => const Stream<DshEvent>.empty(),
        };
      });
      addTearDown(client.close);

      final pass = IdleSyncPass(cache, client, accountId: 'u1', hostId: 'mac');
      final outcomes = await pass.run(
        const ['s1', 's2', 's3', 's4'],
        yields: (id) => id == 's4',
      );

      expect(outcomes, [
        IdleSyncOutcome.saved,
        IdleSyncOutcome.upToDate,
        IdleSyncOutcome.saved,
      ]);
      expect(client.calls.map((c) => c.$1), ['s1', 's2', 's3'], reason: 'yielded before s4');
      expect(client.calls[0].$2.afterSeq, isNull);
      expect(client.calls[1].$2.afterSeq, 2);
      expect(client.calls[2].$2.afterSeq, 2);
      expect(client.calls[2].$2.activate, isFalse, reason: 'passive background reader never activates');

      final s1 = await cache.read('u1', 'mac', 's1');
      final s3 = await cache.read('u1', 'mac', 's3');
      expect(s1?.events.map((e) => e.seq), [1, 2]);
      expect(s3?.events.map((e) => e.seq), [1, 2, 3, 4]);
      expect(s3?.cursor, 4);
      expect(await cache.read('u1', 'mac', 's4'), isNull);
    });

    test('skips a stalled session when per-session budget is exhausted', () async {
      final client = _FakeWatchClient((id, _) {
        if (id == 'slow') return StreamController<DshEvent>().stream;
        return Stream.value(_snap(id, [1], cursor: 1, isResync: false));
      });
      addTearDown(client.close);

      final pass = IdleSyncPass(
        cache,
        client,
        accountId: 'u1',
        hostId: 'mac',
        sessionBudget: const Duration(milliseconds: 50),
      );
      final outcomes = await pass.run(const ['slow', 'fast']);
      expect(outcomes, [IdleSyncOutcome.budgetExhausted, IdleSyncOutcome.saved]);
      expect(await cache.read('u1', 'mac', 'fast'), isNotNull);
    });
  });
}
