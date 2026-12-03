import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/widgets.dart';

/// Moments worth re-checking remote links: the network changed (Wi-Fi ↔
/// cellular, VPN up/down) or the app came back to the foreground, where
/// Android may have frozen sockets for a while.
///
/// Emits nothing for the initial connectivity state.
Stream<void> networkKicks() {
  late final StreamController<void> controller;
  StreamSubscription<List<ConnectivityResult>>? connectivity;
  AppLifecycleListener? lifecycle;
  List<ConnectivityResult>? last;

  controller = StreamController<void>.broadcast(
    onListen: () {
      try {
        connectivity = Connectivity().onConnectivityChanged.listen((results) {
          final previous = last;
          last = results;
          if (previous == null) return;
          // Coming back online, or switching networks: either way sockets that
          // were bound to the old interface are dead.
          if (!results.contains(ConnectivityResult.none)) controller.add(null);
        }, onError: (_) {});
      } catch (_) {
        // No plugin (tests, desktop without NetworkManager): resume-only.
      }
      void _resumeKick() {
        // T0: the foreground resume begins one recovery association. Any
        // prior association still open (no T7 send, no new resume yet) is
        // ended first and its record delivered — so a slow, never-acted-on
        // recovery cannot leak stamps into the next one. Network-change kicks
        // (above) do not start a trace — T0 is "回前台", not "网络变化".
        startRecoveryAssociation();
        controller.add(null);
      }

      lifecycle = AppLifecycleListener(onResume: _resumeKick);
      // Cold start: the first subscriber attaches while the app is already
      // resumed (process was killed by iOS after a long lock, then relaunched).
      // No resume transition fires, so stamp T0 here — otherwise the recovery
      // association never starts and T4−T0 / T6−T0 are measured from nothing.
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        _resumeKick();
      }
    },
    onCancel: () {
      unawaited(connectivity?.cancel());
      lifecycle?.dispose();
      connectivity = null;
      lifecycle = null;
      last = null;
    },
  );
  return controller.stream;
}
