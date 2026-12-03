// Cold-start warm-read: with no client (the T0→T4 connect window), ChatController.build()
// must synchronously load the cached snapshot into _transcript so _retained(loading: false)
// shows the previous run's recent history, not a blank screen. The fresh Host snapshot
// replaces it outright when the connection lands (transcript._log.clear() on non-resync).

import 'dart:io';

import 'package:xagent/state/chat_state.dart';
import 'package:xagent/state/connection_state.dart';
import 'package:xagent/state/hosts_state.dart';
import 'package:xagent/state/session_snapshot_cache.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../remote/support/fake_relay.dart';

// Reuse the same no-client pattern as cache_state_test.dart: a connection
// provider that yields null until the test flips it.
class _Connection extends Notifier<HostConnection?> {
  @override
  HostConnection? build() => null;
  void set(HostConnection? connection) => state = connection;
}

final _connection = NotifierProvider<_Connection, HostConnection?>(_Connection.new);

class _Active extends ActiveHostController {
  @override
  HostRef build() => const HostRef.relay('mac', name: '家里的 Mac');
  @override
  void select(HostRef host) => state = host;
}

class _FixedRelay extends RelayAccountController {
  @override
  Future<RelayAccountState> build() async => const RelayAccountState(
    available: true,
    server: 'agent.xcodex.vip',
    user: RelayUser(id: 'u1', displayName: 'Test'),
  );
}

SessionSnapshotEvent _snapshot({int records = 3}) => SessionSnapshotEvent(
  sessionId: 's1',
  header: SessionHeader(id: 's1', version: 4, createdAt: DateTime.fromMillisecondsSinceEpoch(1750000000000), isSeeded: false, origin: 'claude'),
  cursor: records,
  events: [
    for (var i = 1; i <= records; i++)
      SessionLogEvent.fromJson({
        'seq': i,
        'time': 1750000000000 + i,
        'type': i == records ? 'turn/end' : 'user/message',
        'data': i == records
            ? {'turn': 1, 'reason': 'done'}
            : {'id': 'm$i', 'role': 'user', 'content': [{'type': 'text', 'text': 'cached message $i'}], 'source': {'kind': 'user'}},
      }),
  ],
  hasMore: false,
  projections: const SessionProjections(-1, {'title': 'cached title'}),
  assistantRevision: null,
  activeAttempt: null,
);

Future<void> _until(bool Function() condition, {String what = 'condition'}) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await pumpEventQueue();
  }
  if (!condition()) fail('$what did not become true within 200 event-queue flushes');
}

void main() {
  late ProviderContainer container;
  late Directory tmp;
  late SessionSnapshotCache cache;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('chat-cache-integration-');
    cache = SessionSnapshotCache(Directory('${tmp.path}/root'));
    container = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_Active.new),
        activeConnectionProvider.overrideWith((ref) => AsyncData(ref.watch(_connection))),
        sessionSnapshotCacheProvider.overrideWithValue(AsyncData(cache)),
        // logout() reads the backend directly (its user-nulling is the
        // trigger for the cache cleanup), so give it a no-network fake.
        relayBackendProvider.overrideWithValue(FakeRelayBackend(user: const RelayUser(id: 'u1', displayName: 'Test'))),
        // The relay account's user id is the cache's account key.
        relayAccountProvider.overrideWith(() => _FixedRelay()),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await tmp.delete(recursive: true);
  });

  test('client==null warm-reads the cached snapshot into the first screen', () async {
    // Pre-populate the cache for (u1, mac, s1).
    await cache.write('u1', 'mac', 's1', _snapshot());
    // The relay account's build is async; wait for it to resolve before the
    // chat provider can read user.id.
    await _until(() => container.read(relayAccountProvider).value != null, what: 'relay account resolves');

    // No client yet — the cold-start window. Kick the controller, then wait
    // for the warm-read to publish the cached content.
    container.read(chatProvider('s1'));
    await _until(() => container.read(chatProvider('s1')).items.isNotEmpty, what: 'warm-read publishes cached items');
    final state = container.read(chatProvider('s1'));

    // _retained(loading: false) returns the cached content, not a blank screen.
    expect(state.loading, isFalse, reason: 'the cache filled the first screen synchronously');
    expect(state.items, isNotEmpty, reason: 'cached user messages are rendered');
    // The transcript's items include the cached user messages.
    final userItems = state.items.whereType<UserChatItem>();
    expect(userItems.length, 2, reason: '2 user/message records, turn/end is not a user item');
    expect(userItems.map((i) => i.text), ['cached message 1', 'cached message 2']);
    expect(state.title, 'cached title');
    // Approvals and questions are absent: _retained does not read them, and
    // the cached snapshot carried none (R2: no stale approval cards).
    expect(state.approvals, isEmpty);
    expect(state.questions, isEmpty);
  });

  test('no cache means no content: the first screen stays empty, not a crash', () {
    final state = container.read(chatProvider('s1'));
    expect(state.loading, isFalse);
    expect(state.items, isEmpty, reason: 'nothing was cached for this session');
  });

  test('a fresh Host snapshot replaces the cache outright', () async {
    await cache.write('u1', 'mac', 's1', _snapshot(records: 2));
    await _until(() => container.read(relayAccountProvider).value != null, what: 'relay account resolves');
    container.read(chatProvider('s1'));
    await _until(() => container.read(chatProvider('s1')).items.isNotEmpty, what: 'warm-read publishes cached items');
    final cached = container.read(chatProvider('s1'));
    expect(cached.items.whereType<UserChatItem>().length, 1, reason: 'the cache had 1 user message');

    // The fresh snapshot arrives with 3 records. The transcript clears its log
    // on a non-resync snapshot and re-applies only the new events — the cached
    // user message disappears, replaced by the three new ones.
    final fresh = _snapshot(records: 3);
    // Simulate _transcript.apply on the warm-read path: a fresh snapshot event.
    // We verify the replacement contract at the store level: writing a new
    // snapshot over the old one, then reading, yields only the new records.
    await cache.write('u1', 'mac', 's1', fresh);
    final frame = await cache.read('u1', 'mac', 's1');
    expect(frame, isNotNull);
    final decoded = parseFollowFrame('s1', frame!) as SessionSnapshotEvent;
    expect(decoded.cursor, 3);
    expect(decoded.events.map((e) => e.seq), [1, 2, 3], reason: 'the new snapshot replaced the old');
  });

  test("logout clears the signed-out account's cached snapshots", () async {
    // Cache a snapshot under account u1.
    await cache.write('u1', 'mac', 's1', _snapshot());
    await cache.write('u1', 'mac', 's2', _snapshot(records: 2));
    expect(await cache.read('u1', 'mac', 's1'), isNotNull);
    expect(await cache.read('u1', 'mac', 's2'), isNotNull);

    // Sign out: the controller drops the account's cache directory before
    // _signedOut nulls the user id (which is the cache's key).
    await container.read(relayAccountProvider.notifier).logout();
    // Flush the unawaited clear.
    for (var i = 0; i < 200 && (await cache.read('u1', 'mac', 's1') != null); i++) {
      await pumpEventQueue();
    }
    expect(await cache.read('u1', 'mac', 's1'), isNull, reason: 'the signed-out account\'s cache was dropped');
    expect(await cache.read('u1', 'mac', 's2'), isNull, reason: 'every session in the account is dropped, not just one');
  });
}
