import 'package:dsh_remote/dsh_remote.dart' as remote;
import 'package:test/test.dart';

import 'package:xagent/remote/recovery_flags.dart';
import 'package:xagent/remote/relay/relay_transport_order.dart';

void main() {
  test('relayPreferred=true puts Relay first for a local route', () {
    final transports = transportsForRouteFlagged(
      RemoteNetworkRoute.local,
      relayPreferred: true,
    );
    expect(transports.first, remote.RemoteTransportMode.relay);
    // Direct candidates keep their relative order after the relay.
    expect(transports.sublist(1), [
      remote.RemoteTransportMode.lan,
      remote.RemoteTransportMode.p2p,
      remote.RemoteTransportMode.turn,
    ]);
  });

  test('relayPreferred=true puts Relay first for a remote route', () {
    final transports = transportsForRouteFlagged(
      RemoteNetworkRoute.remote,
      relayPreferred: true,
    );
    expect(transports.first, remote.RemoteTransportMode.relay);
    expect(transports.sublist(1), [
      remote.RemoteTransportMode.p2p,
      remote.RemoteTransportMode.turn,
    ]);
  });

  test('relayPreferred=false keeps the original direct-first order', () {
    expect(
      transportsForRouteFlagged(RemoteNetworkRoute.local, relayPreferred: false),
      [
        remote.RemoteTransportMode.lan,
        remote.RemoteTransportMode.p2p,
        remote.RemoteTransportMode.turn,
        remote.RemoteTransportMode.relay,
      ],
    );
    expect(
      transportsForRouteFlagged(RemoteNetworkRoute.remote, relayPreferred: false),
      [
        remote.RemoteTransportMode.p2p,
        remote.RemoteTransportMode.turn,
        remote.RemoteTransportMode.relay,
      ],
    );
  });

  test('recoveryFlags.current drives the unflagged wrapper', () {
    // Defaults to false → direct-first, relay is last.
    expect(transportsForRouteFlagged(RemoteNetworkRoute.local, relayPreferred: false).first,
        isNot(remote.RemoteTransportMode.relay));
    // Flip the shared flag → relay-first.
    RecoveryFlags.current.relayPreferred = true;
    final transports = transportsForRouteFlagged(
      RemoteNetworkRoute.local,
      relayPreferred: RecoveryFlags.current.relayPreferred,
    );
    expect(transports.first, remote.RemoteTransportMode.relay);
    RecoveryFlags.current.relayPreferred = false;
  });
}
