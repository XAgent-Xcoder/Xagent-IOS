// The sidebar drawer's version of the chat cold-start race (cc0637f): on a
// relay host, SessionsController.build() runs before the async account
// resolves, so the conn==null branch reads an empty account id and serves an
// empty cached list. When the account lands, the ref.listen(signedIn) must
// re-read the on-disk session list and publish it — the drawer shows the
// previous conversations instead of collapsing to "正在连接" until the relay
// mux comes up. A live list replaces the cache the instant it lands.

import 'dart:io';

import 'package:xagent/state/hosts_state.dart';
import 'package:xagent/state/connection_state.dart';
import 'package:xagent/state/sessions_state.dart';
import 'package:xagent/state/session_list_cache.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Active extends ActiveHostController {
  @override
  HostRef build() => const HostRef.relay('mac', name: '家里的 Mac');
  @override
  void select(HostRef host) => state = host;
}

/// A relay account that resolves only after [delayedTurns] event-queue
/// flushes — the cold-start reality where reading stored credentials and
/// confirming identity with the Server takes real time. The sessions
/// controller is built before this resolves.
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

Future<void> _until(bool Function() condition, {String what = 'condition'}) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await pumpEventQueue();
  }
  if (!condition()) fail('$what did not become true within 200 event-queue flushes');
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('cold-start race: the sidebar list warms after the account resolves', () async {
    final tmp = await Directory.systemTemp.createTemp('session-list-cold-start-');
    addTearDown(() => tmp.delete(recursive: true));
    final cache = SessionListCache(Directory('${tmp.path}/root'));
    // Pre-populate the cache for (u1, mac) before the controller is built.
    await cache.write('u1', 'mac', makeRows(4));

    final container = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_Active.new),
        // No client: the T0→T4 connect window. readListLiveConnectionProvider
        // therefore yields null and build() takes the cached-list branch.
        activeConnectionProvider.overrideWith((ref) => AsyncData(null)),
        // The session-list cache resolves immediately so the warm-read doesn't
        // stall on a future.
        sessionListCacheProvider.overrideWith((ref) => Future.value(cache)),
        // The account resolves only after a few flushes — after the controller
        // is built and has already returned an empty cached list.
        relayAccountProvider.overrideWith(() => _DelayedRelay(3)),
      ],
    );
    addTearDown(container.dispose);

    // Build the controller immediately, before the account resolves. The
    // conn==null branch reads an empty account id and serves const[] — the
    // drawer is still empty.
    container.read(sessionsProvider);
    await pumpEventQueue();
    expect(container.read(sessionsProvider).value, isEmpty,
        reason: 'the build ran before the account resolved; no list yet');

    // Once the account lands, the signedIn listener re-reads the disk cache
    // and publishes the previous conversations.
    await _until(
      () => (container.read(sessionsProvider).value?.isNotEmpty ?? false),
      what: 'the sidebar list warms after the account resolves',
    );
    final list = container.read(sessionsProvider).value!;
    expect(list.length, 4, reason: 'all four cached rows are restored');
    expect(list.map((s) => s.sessionId).toSet(), {'s1', 's2', 's3', 's4'});
  });
}
