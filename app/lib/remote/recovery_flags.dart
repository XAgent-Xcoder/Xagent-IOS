/// Per-feature toggles for the foreground-recovery optimizations.
///
/// Both default to false — the original recovery flow. The orchestrator
/// (foreground-resume handler) reads and writes [current] at its decision
/// points; the code paths that consume a flag do so via the flags object it
/// is handed, never by reaching into [current] directly, so tests can pass
/// their own instance.
class RecoveryFlags {
  /// The running app's flag set.
  static final RecoveryFlags current = RecoveryFlags();

  /// Snapshot-first rendering: emit the snapshot's recent events without
  /// waiting for the gap fill, then fill in the background (Task 5).
  bool snapshotFirst;

  /// Relay-preferred transport order: put WebSocket Relay ahead of the
  /// serial WebRTC→TURN fallbacks on reconnect (Task 4).
  bool relayPreferred;

  RecoveryFlags({this.snapshotFirst = false, this.relayPreferred = false});
}
