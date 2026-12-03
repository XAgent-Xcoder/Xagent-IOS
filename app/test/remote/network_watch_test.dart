import 'package:dsh_client/dsh_client.dart' show activeRecoveryTrace, endRecoveryAssociation, RecoveryPoint;
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:xagent/remote/network_watch.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    endRecoveryAssociation();
  });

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

  test('hot resume: T0 is stamped on the background→foreground transition', () async {
    activeRecoveryTrace = null;
    final kicks = networkKicks();
    kicks.listen((_) {});
    // End the cold-start association; now simulate leaving and coming back.
    endRecoveryAssociation();
    // resumed → detached is valid (simulates the app going to background and
    // the binding losing its view). detached → resumed is a valid transition.
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.detached);
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    expect(activeRecoveryTrace, isNotNull, reason: 'T0 must be stamped on hot resume');
  });
}
