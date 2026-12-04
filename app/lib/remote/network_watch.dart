import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/widgets.dart';

/// Monotonic wall clock used to measure how long the app spent out of the
/// foreground. Mutable so a test can advance the time without waiting it out.
Duration Function() networkWatchNow = () => _stopwatch.elapsed;

final _stopwatch = Stopwatch()..start();

/// A foreground resume kicks the probe only if the app was away at least this
/// long, or if it is the very first resume of the process (a cold start — no
/// prior foreground to measure against). A brief pause (glancing at the app
/// switcher, flipping to another app and straight back) leaves iOS without
/// time to actually suspend, so the socket is still alive — probing it risks a
/// false 700ms timeout that kills a healthy connection and forces a needless
/// reconnect. A long pause (a real lock, minutes of background) is where the
/// socket goes stale and the fast probe earns its keep.
const Duration kickProbeThreshold = Duration(seconds: 10);

/// Moments worth re-checking remote links: the network changed (Wi-Fi ↔
/// cellular, VPN up/down) or the app came back to the foreground after a
/// meaningful pause, where the OS may have frozen sockets.
///
/// Emits nothing for the initial connectivity state.
Stream<void> networkKicks() {
  late final StreamController<void> controller;
  StreamSubscription<List<ConnectivityResult>>? connectivity;
  List<ConnectivityResult>? last;
  // When we left the foreground, so a resume can measure the away time.
  Duration? awayFrom;
  // Observes lifecycle transitions on the binding directly (AppLifecycleListener
  // is a StatefulWidget that would have to sit in the tree; an observer does not).
  late final _LifecycleProbe observer;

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
      void resumeKick({bool force = false}) {
        if (!force) {
          final startedFrom = awayFrom;
          final away = startedFrom == null ? Duration.zero : networkWatchNow() - startedFrom;
          // Clear the pause timestamp even when the kick is suppressed, so the
          // next resume measures from its own pause, not an earlier one.
          awayFrom = null;
          // A brief pause: the socket is still alive. Trust it and let the
          // periodic health check stay the only watcher — do not probe.
          if (away < kickProbeThreshold) return;
        }
        // T0: the foreground resume begins one recovery association. Any
        // prior association still open (no T7 send, no new resume yet) is
        // ended first and its record delivered — so a slow, never-acted-on
        // recovery cannot leak stamps into the next one. Network-change kicks
        // (above) do not start a trace — T0 is "回前台", not "网络变化".
        startRecoveryAssociation();
        controller.add(null);
      }
      observer = _LifecycleProbe(onPause: () => awayFrom ??= networkWatchNow(), onResume: resumeKick);
      WidgetsBinding.instance.addObserver(observer);
      // Cold start: the first subscriber attaches while the app is already
      // resumed (process was killed by iOS after a long lock, then relaunched).
      // No resume transition fires, and awayFrom is null (no prior pause to
      // measure), so force the kick — otherwise the recovery association never
      // starts and T4−T0 / T6−T0 are measured from nothing.
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        resumeKick(force: true);
      }
    },
    onCancel: () {
      unawaited(connectivity?.cancel());
      WidgetsBinding.instance.removeObserver(observer);
      connectivity = null;
      last = null;
      awayFrom = null;
    },
  );
  return controller.stream;
}

/// A minimal [WidgetsBindingObserver] that tracks pause / resume transitions
/// without needing to be inserted into the widget tree.
class _LifecycleProbe extends WidgetsBindingObserver {
  _LifecycleProbe({required void Function() onPause, required void Function() onResume})
    : _onPause = onPause,
      _onResume = onResume;

  final void Function() _onPause;
  final void Function() _onResume;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _onPause();
      case AppLifecycleState.resumed:
        _onResume();
      case AppLifecycleState.inactive:
        // Transient: not a backgrounding, no pause clock.
    }
  }
}
