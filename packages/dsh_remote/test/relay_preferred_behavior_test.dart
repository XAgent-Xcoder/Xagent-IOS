import 'package:dsh_remote/dsh_remote.dart';
import 'package:dsh_remote/src/account/remote_account.dart' show MemorySecretStore;
import 'package:test/test.dart';

import 'support/fake_remote.dart';
import 'support/fake_rtc.dart';

/// Behavioral verification for the relay-preferred experiment (Task 4 fix):
/// when the preferredTransports hint returns relay FIRST, connectHost must
/// actually establish a relay transport and perform zero WebRTC negotiations.
/// The earlier test only checked the candidate-list order, which the
/// subsequent reordering in _connectTransport silently undid.
void main() {
  late FakeRemoteServer server;
  late FakeRemoteHost host;
  late FakeRtcNetwork network;

  setUp(() async {
    server = await FakeRemoteServer.start();
    server.webrtc = true;
    network = FakeRtcNetwork();
    host = await FakeRemoteHost.start(server)
      ..webrtc = true
      ..rtcNetwork = network;
    await host.goOffline();
    await host.goOnline();
    host.handlers['session/list'] = (_) => {'ok': true, 'value': {'items': <Object?>[]}};
    host.handlers['session/search'] = (args) => {'ok': true, 'value': args};
  });

  tearDown(() async {
    await host.close();
    await server.close();
  });

  test('relay-first hint establishes a relay transport with zero WebRTC negotiations', () async {
    final account = RemoteAccount(
      secrets: MemorySecretStore(),
      serverUrl: server.url,
      peerConnector: network.connector,
      // The relay-preferred order: relay first, direct candidates after.
      preferredTransports: () async => const [
        RemoteTransportMode.relay,
        RemoteTransportMode.lan,
        RemoteTransportMode.p2p,
        RemoteTransportMode.turn,
      ],
      directTimeout: const Duration(milliseconds: 300),
    );
    addTearDown(account.close);
    await account.loginWithPassword(FakeRemoteServer.account, FakeRemoteServer.password);
    final client = await account.connectHost(
      (await account.listHosts()).single,
      muxOptions: const MuxOptions(readyTimeout: Duration(seconds: 3)),
    );
    addTearDown(client.close);
    // Relay was selected: no WebRTC peer was ever created.
    expect(network.clients, isEmpty);
    // The relay transport is actually established, not just preferred.
    expect(client.remoteCarrier!.session!.transport, 'relay');
  });

  test('direct-first hint still performs WebRTC negotiation (control group)', () async {
    final account = RemoteAccount(
      secrets: MemorySecretStore(),
      serverUrl: server.url,
      peerConnector: network.connector,
      // Original order: direct first, relay last — the serial fallback path.
      preferredTransports: () async => const [
        RemoteTransportMode.lan,
        RemoteTransportMode.p2p,
        RemoteTransportMode.turn,
        RemoteTransportMode.relay,
      ],
      directTimeout: const Duration(milliseconds: 300),
    );
    addTearDown(account.close);
    await account.loginWithPassword(FakeRemoteServer.account, FakeRemoteServer.password);
    final client = await account.connectHost(
      (await account.listHosts()).single,
      muxOptions: const MuxOptions(readyTimeout: Duration(seconds: 3)),
    );
    addTearDown(client.close);
    // The direct path negotiated WebRTC at least once.
    expect(network.clients, isNotEmpty);
  });
}
