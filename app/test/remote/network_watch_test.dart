import 'package:dsh_client/dsh_client.dart' show activeRecoveryTrace, endRecoveryAssociation, RecoveryPoint;
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:xagent/remote/network_watch.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Controllable monotonic clock: a test advances the pause length without
  // waiting it out.
  var clock = Duration.zero;
  Duration fakeNow() => clock;

  setUp(() {
    clock = Duration.zero;
    networkWatchNow = fakeNow;
  });

  tearDown(() {
    endRecoveryAssociation();
  });

  Future<int> kicksDuring(void Function() act) async {
    var count = 0;
    final sub = networkKicks().listen((_) => count++);
    act();
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();
    return count;
  }

  test('cold start: T0 is stamped when the first subscriber attaches while already resumed', () {
    activeRecoveryTrace = null;
    // Simulate the real cold-start condition: the binding is already in
    // resumed state before the relay link's first subscriber attaches. On a
    // device killed after a long lock, the app relaunches directly into
    // resumed — no resume transition fires. (TestWidgetsFlutterBinding starts
    // at null, so we move it to resumed first; the listener created inside
    // onListen then sees _lifecycleState == resumed and the cold-start check
    // fires.)
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    // End the association that the transition (if any) may have started, so
    // we're measuring the cold-start path specifically.
    endRecoveryAssociation();
    activeRecoveryTrace = null;

    final kicks = networkKicks();
    kicks.listen((_) {});
    expect(activeRecoveryTrace, isNotNull, reason: 'T0 must be stamped on cold start');
    expect(activeRecoveryTrace!.stamp(RecoveryPoint.t0Foreground), isNotNull, reason: 't0Foreground must be present');
  });

  test('hot resume after a long pause: T0 is stamped and a kick is emitted', () async {
    activeRecoveryTrace = null;
    // Reset to inactive (a foreground state that won't fire the cold-start
    // path, which specifically checks `resumed`), so the explicit
    // paused→resumed cycle is the only kick we measure.
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    final count = await kicksDuring(() {
      final kicks = networkKicks();
      kicks.listen((_) {});
      endRecoveryAssociation();
      activeRecoveryTrace = null;
      // Leave the foreground.
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      // A real lock: minutes pass before the app is woken.
      clock = const Duration(minutes: 2);
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    expect(count, 1, reason: 'a long pause must kick the probe');
    expect(activeRecoveryTrace, isNotNull, reason: 'T0 must be stamped on a long-pause resume');
  });

  test('brief pause: no kick, no T0 (a glance at the app switcher must not probe)', () async {
    activeRecoveryTrace = null;
    // Reset so the cold-start path doesn't fire.
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    final count = await kicksDuring(() {
      final kicks = networkKicks();
      kicks.listen((_) {});
      endRecoveryAssociation();
      activeRecoveryTrace = null;
      // Leave the foreground.
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      // Well under the 10 s threshold: iOS has not even had time to suspend.
      clock = const Duration(seconds: 3);
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    expect(count, 0, reason: 'a brief pause must not kick the probe');
    expect(activeRecoveryTrace, isNull, reason: 'no kick means no new recovery association');
  });

  test('exactly at the threshold: the pause long enough to suspend does kick', () async {
    activeRecoveryTrace = null;
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    final count = await kicksDuring(() {
      final kicks = networkKicks();
      kicks.listen((_) {});
      endRecoveryAssociation();
      activeRecoveryTrace = null;
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      clock = kickProbeThreshold; // 10 s: the boundary
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    expect(count, 1, reason: 'a pause of exactly kickProbeThreshold is a real lock');
  });

  test('an inactive state does not start the pause timer', () async {
    activeRecoveryTrace = null;
    // Binding is already at inactive from the reset; the cold-start check
    // requires resumed, so subscribing here produces no kick.
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    final count = await kicksDuring(() {
      final kicks = networkKicks();
      kicks.listen((_) {});
      endRecoveryAssociation();
      activeRecoveryTrace = null;
      // resumed → inactive is a valid transition (app is still in the
      // foreground, just not the key window — e.g. a notification is showing).
      // This is NOT a backgrounding: no pause is recorded, so any length of
      // time in inactive then resumed is still a brief pause.
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      clock = const Duration(minutes: 5);
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    expect(count, 0, reason: 'inactive is not a backgrounding; the socket is still live');
  });
}
