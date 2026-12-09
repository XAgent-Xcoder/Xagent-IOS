// The first `session/follow` window per host kind: a remote (relay) Host gets
// a tightened initial window (15 turns / 200 messages) because a full 50/500
// window can be multi-MB over the tunnel; a local engine keeps the client
// default (50/500, turn-start cut). `loadOlder` paging is a separate window
// and is untouched. The local branch must pass the literals — never null —
// because null fields are omitted from the watch payload and the Host then
// applies its own mid-turn cut.

import 'dart:io';

import 'package:xagent/state/chat_state.dart';
import 'package:xagent/state/connection_state.dart';
import 'package:xagent/state/hosts_state.dart';
import 'package:xagent/state/session_snapshot_cache.dart';
import 'package:xagent/state/sessions_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../chat/support/harness.dart' show FixedSession;
import '../plugins/support/fake_plugin_host.dart';

/// The connection provider the test flips to install its client.
class _Connection extends Notifier<HostConnection?> {
  @override
  HostConnection? build() => null;
  void set(HostConnection? connection) => state = connection;
}

final _connection = NotifierProvider<_Connection, HostConnection?>(_Connection.new);

/// A relay host, mirroring the warm test's fixed active host.
class _RelayHost extends ActiveHostController {
  @override
  HostRef build() => const HostRef.relay('mac', name: '家里的 Mac');
}

/// A local (this-phone) host.
class _LocalHost extends ActiveHostController {
  @override
  HostRef build() => HostRef.local;
}

/// A signed-in relay account so `_warmFirstScreen` resolves an account key.
class _RelayAccount extends RelayAccountController {
  @override
  Future<RelayAccountState> build() async => const RelayAccountState(
    available: true,
    server: 'agent.xcodex.vip',
    user: RelayUser(id: 'u1', displayName: 'Test'),
  );
}

/// Records the [WatchOptions] the controller passes to `watch`, then serves an
/// idle stream so the listen bookkeeping has something to hold.
class _RecordingClient extends DshClient {
  _RecordingClient() : super.withCarrier(FakePluginCarrier());

  final watched = <(String, WatchOptions)>[];

  @override
  Stream<DshEvent> watch(String sessionId, {WatchOptions options = const WatchOptions()}) {
    watched.add((sessionId, options));
    return Stream<DshEvent>.empty();
  }
}

void _mockApplicationSupport(Directory tmp) {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'PathProvidergetApplicationSupportDirectory') return tmp.path;
        return null;
      });
}

void main() {
  test('a relay host opens the first screen with a tightened window', () async {
    final client = _RecordingClient();
    final tmp = await Directory.systemTemp.createTemp('remote-window-');
    _mockApplicationSupport(tmp);
    addTearDown(() => tmp.delete(recursive: true));
    addTearDown(client.close);
    final container = ProviderContainer(
      overrides: [
        activeConnectionProvider.overrideWith((ref) => AsyncData(ref.watch(_connection))),
        activeHostProvider.overrideWith(_RelayHost.new),
        relayAccountProvider.overrideWith(() => _RelayAccount()),
        sessionSnapshotCacheProvider.overrideWithValue(
          AsyncData(SessionSnapshotCache(Directory('${tmp.path}/root'))),
        ),
        currentSessionProvider.overrideWith(() => FixedSession('s1')),
      ],
    );
    addTearDown(container.dispose);
    container.read(_connection.notifier).set(
      HostConnection(client: client, isLocal: false, kind: HostKind.relay, hostId: 'mac'),
    );
    container.read(chatProvider('s1'));
    await pumpEventQueue();
    await pumpEventQueue();
    expect(client.watched, hasLength(1));
    final options = client.watched.single.$2;
    expect(options.turnWindow?.toJson(), {'minMessages': 15, 'minTurns': 2},
        reason: 'a relay Host must get the tightened initial window');
    expect(options.maxMessages, 200, reason: 'a relay Host must get the tightened message cap');
  });

  test('a local engine keeps the client-default window, not a Host-default cut', () async {
    final client = _RecordingClient();
    final tmp = await Directory.systemTemp.createTemp('remote-window-');
    _mockApplicationSupport(tmp);
    addTearDown(() => tmp.delete(recursive: true));
    addTearDown(client.close);
    final container = ProviderContainer(
      overrides: [
        activeConnectionProvider.overrideWith((ref) => AsyncData(ref.watch(_connection))),
        activeHostProvider.overrideWith(_LocalHost.new),
        relayAccountProvider.overrideWith(() => _RelayAccount()),
        sessionSnapshotCacheProvider.overrideWithValue(
          AsyncData(SessionSnapshotCache(Directory('${tmp.path}/root'))),
        ),
        currentSessionProvider.overrideWith(() => FixedSession('s1')),
      ],
    );
    addTearDown(container.dispose);
    container.read(_connection.notifier).set(
      HostConnection(client: client, isLocal: true, kind: HostKind.local, hostId: 'local'),
    );
    container.read(chatProvider('s1'));
    await pumpEventQueue();
    await pumpEventQueue();
    expect(client.watched, hasLength(1));
    final options = client.watched.single.$2;
    expect(options.turnWindow?.toJson(), {'minMessages': 50, 'minTurns': 2},
        reason: 'a local engine must keep the turn-start cut, never a null field the Host would cut mid-turn');
    expect(options.maxMessages, 500, reason: 'a local engine must keep the client-default cap, not null');
  });
}
