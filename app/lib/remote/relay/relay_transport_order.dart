import 'package:dsh_remote/dsh_remote.dart' as remote;

/// Whether the phone is on the Host's LAN or on a public network. The
/// distinction is only an ordering hint — ICE validates actual reachability
/// and the selected path, never the hint.
enum RemoteNetworkRoute { local, remote, unknown }

/// Transport candidates for [route], ordered by the recovery strategy.
///
/// [relayPreferred] false (original): direct candidates first (LAN / P2P /
/// TURN), Relay last — the serial WebRTC→TURN→Relay fallback. [relayPreferred]
/// true (the experiment): Relay first, the direct candidates in their existing
/// relative order after it. A relay-first reconnect skips the WebRTC
/// negotiation that is the dominant cost on the serial path. The flag is read
/// at connection time, so toggling it mid-session takes effect on the next
/// reconnect. The actual pick (after ICE validation) stamps T2 in
/// `remote_account.dart`, not here — a candidate list is not a selection.
///
/// Pure: no connectivity, no Flutter. Testable under `dart test`.
List<remote.RemoteTransportMode> transportsForRouteFlagged(
  RemoteNetworkRoute route, {
  bool relayPreferred = false,
}) {
  final direct = route == RemoteNetworkRoute.remote
      ? const [remote.RemoteTransportMode.p2p, remote.RemoteTransportMode.turn]
      : const [
          remote.RemoteTransportMode.lan,
          remote.RemoteTransportMode.p2p,
          remote.RemoteTransportMode.turn,
        ];
  return relayPreferred
      ? [remote.RemoteTransportMode.relay, ...direct]
      : [...direct, remote.RemoteTransportMode.relay];
}

/// The original (direct-first) ordering. Kept for callers that have not
/// adopted the recovery flag.
List<remote.RemoteTransportMode> transportsForRemoteRoute(RemoteNetworkRoute route) =>
    transportsForRouteFlagged(route);
