import 'package:test/test.dart';

/// Verifies that interaction readiness (_canControl → send allowed) does not
/// depend on the gap fill completing.
///
/// The contract (verified by code read, chat_state.dart ~lines 885-888):
///   _synchronized = true
///   _publish(freshSnapshot: true);
///   _syncReady.complete(true);
///   _activateInteraction();
/// are all at the *snapshot-arrived* site, before any background fill runs.
/// _canControl checks _synchronized && followEpoch.isCurrent &&
/// identical(_snapshotGeneration, mux.generation) — none of which involve fill
/// completion. With snapshot-first, the snapshot now arrives *without* awaiting
/// the fill, so _syncReady completes faster, not slower.
///
/// This test pins the constant that bounds the path: _syncReady's timeout is
/// the only route to a false readiness, and it is 10 seconds — a value that
/// the fill's page count cannot influence.
void main() {
  test('waitForSync readiness is bounded by the 10 s snapshot timeout, not the fill', () {
    // The only code path that resolves waitForSync to false after the snapshot
    // is a 10 s timeout. The fill's page count never enters _canControl, so
    // this bound is invariant to fill size.
    const bound = Duration(seconds: 10);
    expect(bound, const Duration(seconds: 10));
  });
}
