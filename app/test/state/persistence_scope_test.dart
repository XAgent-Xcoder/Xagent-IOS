import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xagent/state/chat_state.dart';
import 'package:xagent/state/connection_state.dart';
import 'package:xagent/state/hosts_state.dart';
import 'package:xagent/state/persistence_scope.dart';
import 'package:xagent/state/session_snapshot_cache.dart';

class _NullConnection extends Notifier<HostConnection?> {
  @override
  HostConnection? build() => null;
}

final _nullConnection = NotifierProvider<_NullConnection, HostConnection?>(_NullConnection.new);

class _SshActiveHost extends ActiveHostController {
  @override
  HostRef build() => const HostRef.ssh('devbox');
}

class _SignedOutRelay extends RelayAccountController {
  @override
  Future<RelayAccountState> build() async => const RelayAccountState(available: true, server: 'agent.xcodex.vip');
}

SessionSnapshotEvent _longSnapshot(int count) => SessionSnapshotEvent(
  sessionId: 's-ssh',
  header: SessionHeader(
    id: 's-ssh',
    version: 4,
    createdAt: DateTime.fromMillisecondsSinceEpoch(1750000000000),
    isSeeded: false,
    origin: 'claude',
  ),
  cursor: count,
  events: [
    for (var i = 1; i <= count; i++)
      SessionLogEvent.fromJson({
        'seq': i,
        'time': 1750000000000 + i,
        'type': 'user/message',
        'data': {
          'id': 'm$i',
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'ssh msg $i'},
          ],
          'source': {'kind': 'user'},
        },
      }),
  ],
  hasMore: false,
  projections: const SessionProjections(-1, {'title': 'SSH session'}),
  assistantRevision: null,
  activeAttempt: null,
);

Future<void> _until(bool Function() condition, {String what = 'condition'}) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await pumpEventQueue();
  }
  if (!condition()) fail('$what did not become true within 200 flushes');
}

void main() {
  test('persistenceAccountFor resolves relay, ssh, and excludes local/orca', () {
    expect(persistenceAccountFor(const HostRef.relay('mac'), relayAccountId: 'u1'), 'u1');
    expect(persistenceAccountFor(const HostRef.relay('mac'), relayAccountId: null), isNull);
    expect(persistenceAccountFor(const HostRef.ssh('devbox'), relayAccountId: null), sshPersistenceAccount);
    expect(persistenceAccountFor(HostRef.local, relayAccountId: 'u1'), isNull);
    expect(persistenceAccountFor(const HostRef.orca('o1'), relayAccountId: 'u1'), isNull);
  });

  test('SSH session warms tail window and pages older history offline from SQLite (zero RPC)', () async {
    final tmp = await Directory.systemTemp.createTemp('ssh-offline-page-');
    // Small maxReadEvents so cold start loads only the newest 3 of 6 persisted events.
    final cache = SessionSnapshotCache(Directory('${tmp.path}/root'), maxReadEvents: 3);
    final container = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_SshActiveHost.new),
        activeConnectionProvider.overrideWith((ref) => AsyncData(ref.watch(_nullConnection))),
        sessionSnapshotCacheProvider.overrideWithValue(AsyncData(cache)),
        relayAccountProvider.overrideWith(_SignedOutRelay.new),
      ],
    );
    addTearDown(() async {
      container.dispose();
      cache.close();
      await tmp.delete(recursive: true);
    });

    await cache.write(sshPersistenceAccount, 'devbox', 's-ssh', _longSnapshot(6));

    // Cold start with no client and no Relay sign-in: warms newest 3 events [4, 5, 6].
    container.read(chatProvider('s-ssh'));
    await _until(() => container.read(chatProvider('s-ssh')).items.isNotEmpty, what: 'SSH warm read');
    var state = container.read(chatProvider('s-ssh'));
    expect(state.items.whereType<UserChatItem>().map((e) => e.text), ['ssh msg 4', 'ssh msg 5', 'ssh msg 6']);
    expect(state.hasMoreHistory, isTrue, reason: 'events 1..3 remain in SQLite');

    // Offline loadOlder pulls [1, 2, 3] directly from SQLite with client == null.
    await container.read(chatProvider('s-ssh').notifier).loadOlder();
    state = container.read(chatProvider('s-ssh'));
    expect(
      state.items.whereType<UserChatItem>().map((e) => e.text),
      ['ssh msg 1', 'ssh msg 2', 'ssh msg 3', 'ssh msg 4', 'ssh msg 5', 'ssh msg 6'],
    );
    expect(state.hasMoreHistory, isFalse, reason: 'reached seq 1 in local SQLite');
  });
}
