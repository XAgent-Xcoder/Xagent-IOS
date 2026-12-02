import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dsh_remote/dsh_remote.dart' as remote;

import 'relay_transport_order.dart' show RemoteNetworkRoute, transportsForRouteFlagged;
export 'relay_transport_order.dart' show RemoteNetworkRoute, transportsForRemoteRoute, transportsForRouteFlagged;

RemoteNetworkRoute remoteNetworkRoute(List<ConnectivityResult> interfaces) {
  if (interfaces.contains(ConnectivityResult.wifi) || interfaces.contains(ConnectivityResult.ethernet)) {
    return RemoteNetworkRoute.local;
  }
  if (interfaces.contains(ConnectivityResult.mobile)) {
    return RemoteNetworkRoute.remote;
  }
  return RemoteNetworkRoute.unknown;
}

bool shouldRenegotiateRemoteRoute(RemoteNetworkRoute previous, RemoteNetworkRoute next) =>
    previous != RemoteNetworkRoute.unknown && next != RemoteNetworkRoute.unknown && previous != next;

/// Interface hints only; ICE validates actual reachability and the selected path.
List<remote.RemoteTransportMode> automaticRemoteTransports(List<ConnectivityResult> interfaces) =>
    transportsForRouteFlagged(remoteNetworkRoute(interfaces));

Future<RemoteNetworkRoute> resolveRemoteNetworkRoute() async {
  try {
    return remoteNetworkRoute(await Connectivity().checkConnectivity().timeout(const Duration(seconds: 2)));
  } catch (_) {
    return RemoteNetworkRoute.unknown;
  }
}
