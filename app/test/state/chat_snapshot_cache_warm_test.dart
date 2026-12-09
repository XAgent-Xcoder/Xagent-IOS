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
import '../plugins/support/fake_plugin_host.dart';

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

/// A relay account that resolves only after [delayedTurns] event-queue
/// flushes — the cold-start reality where reading stored credentials and
/// confirming identity with the Server takes real time. The chat controller
/// is built before this resolves.
class _DelayedRelay extends RelayAccountController {
  _DelayedRelay(this.delayedTurns);
  final int delayedTurns;
  int turns = 0;

  @override
  Future<RelayAccountState> build() async {
    while (turns < delayedTurns) {
      await pumpEventQueue();
      turns++;
    }
    return const RelayAccountState(
      available: true,
      server: 'agent.xcodex.vip',
      user: RelayUser(id: 'u1', displayName: 'Test'),
    );
  }
}

/// A client over a [FakePluginCarrier] whose mux only answers `$events`
/// (no `session/follow` first frame). This is the reconnecting-but-not-yet-
/// back state: `client != null`, `_listen` is waiting on `mux.ready()`.
DshClient _client() => DshClient.withCarrier(FakePluginCarrier());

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
    final read = await cache.read('u1', 'mac', 's1');
    expect(read, isNotNull);
    // read returns the parsed snapshot, so the cursor and record seqs are right here.
    expect(read!.cursor, 3);
    expect(read.events.map((e) => e.seq), [1, 2, 3], reason: 'the new snapshot replaced the old');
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

  test('client present but transcript empty: the cache still warms the screen', () async {
    // 切后台再回来：relay 客户端对象还活着（内部自动重连），client != null，
    // 但 ChatController 在后台被 autoDispose 回收，重新 build 出来是空 transcript。
    // 缓存必须在这个分支也预热，否则正文一直空白等到重连成功才上屏。
    final fake = _client();
    addTearDown(fake.close);
    container.read(_connection.notifier).set(HostConnection(
      client: fake,

      isLocal: false,
      kind: HostKind.relay,
      hostId: 'mac',
    ));
    await _until(() => container.read(relayAccountProvider).value != null, what: 'relay account resolves');
    await cache.write('u1', 'mac', 's1', _snapshot());

    // Kick the controller. client is present, so it does NOT take the
    // client == null early return — yet the transcript is still empty.
    container.read(chatProvider('s1'));
    // The default return is _retained(loading: _transcript.items.isEmpty).
    await _until(() => container.read(chatProvider('s1')).items.isNotEmpty, what: 'warm-read publishes cached items');

    final warmed = container.read(chatProvider('s1'));
    expect(warmed.items.whereType<UserChatItem>().length, 2, reason: 'cached user messages render even with a live client');
    expect(warmed.title, 'cached title');
  });

  test('a fresh snapshot replaces the warmed cache; the guard then blocks a re-warm', () async {
    final fake = _client();
    addTearDown(fake.close);
    container.read(_connection.notifier).set(HostConnection(
      client: fake,

      isLocal: false,
      kind: HostKind.relay,
      hostId: 'mac',
    ));
    await _until(() => container.read(relayAccountProvider).value != null, what: 'relay account resolves');
    await cache.write('u1', 'mac', 's1', _snapshot(records: 2));
    container.read(chatProvider('s1'));
    await _until(() => container.read(chatProvider('s1')).items.isNotEmpty, what: 'warm-read publishes cached items');

    // The Host's real follow delivers a different window (3 records): the
    // transcript clears and re-applies it — the warm-read's 2-record window is
    // gone, not merged (the middle gap a merge would leave is invisible to
    // the existing upward paging, so replace is the only safe semantics).
    final notifier = container.read(chatProvider('s1').notifier);
    notifier.applySnapshot(_snapshot(records: 3));
    await _until(() => container.read(chatProvider('s1')).items.isNotEmpty, what: 'fresh snapshot settles');
    final replaced = container.read(chatProvider('s1'));
    expect(replaced.items.whereType<UserChatItem>().length, 2, reason: 'the new window has its own 2 user messages');

    // The guard: a re-warm now sees a non-empty transcript and must NOT
    // overwrite the fresh content with the stale cache.
    await cache.write('u1', 'mac', 's1', _snapshot(records: 1)); // a different, stale window
    notifier.warmFirstScreenForTest();
    await pumpEventQueue();
    final stillFresh = container.read(chatProvider('s1'));
    expect(stillFresh.items.whereType<UserChatItem>().length, 2, reason: 'stale cache did not replace the fresh snapshot');
  });

  test('cold-start race: the account resolves after the controller is built', () async {
    // Pre-populate the cache under account u1.
    await cache.write('u1', 'mac', 's1', _snapshot());
    // Build the container with a relay account that resolves only after a few
    // event-queue flushes — the cold-start reality. The chat controller is
    // built BEFORE the account resolves, so a one-shot ref.read of the
    // account's user id sees null and gives up; the warm-read must still land
    // once the account becomes ready.
    final raceContainer = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_Active.new),
        activeConnectionProvider.overrideWith((ref) => AsyncData(null)),
        sessionSnapshotCacheProvider.overrideWithValue(AsyncData(cache)),
        relayAccountProvider.overrideWith(() => _DelayedRelay(3)),
      ],
    );
    addTearDown(raceContainer.dispose);
    // Build the controller immediately, before the account resolves.
    raceContainer.read(chatProvider('s1'));
    await _until(
      () => raceContainer.read(chatProvider('s1')).items.isNotEmpty,
      what: 'warm-read publishes after the account resolves',
    );
    expect(raceContainer.read(chatProvider('s1')).items.whereType<UserChatItem>().length, 2);
  });
}
