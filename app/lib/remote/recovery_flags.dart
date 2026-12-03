/// Per-feature toggles for the foreground-recovery optimizations.
///
/// snapshotFirst defaults to true: the snapshot's recent events render
/// immediately and the background gap fill runs concurrently. transcript's
/// SplayTreeMap sorts by seq, so backfilled pages slot in correctly and the
/// no-gap case is equivalent to the old wait-for-fill flow. relayPreferred
/// defaults to false — it trades speed for stability and should be driven by
/// the network route (cellular vs Wi-Fi) rather than a global switch.
class RecoveryFlags {
  /// The running app's flag set.
  static final RecoveryFlags current = RecoveryFlags();

  /// Snapshot-first rendering: emit the snapshot's recent events without
  /// waiting for the gap fill, then fill in the background (Task 5).
  bool snapshotFirst;

  /// Relay-preferred transport order: put WebSocket Relay ahead of the
  /// serial WebRTC→TURN fallbacks on reconnect (Task 4).
  bool relayPreferred;

  RecoveryFlags({this.snapshotFirst = true, this.relayPreferred = false});
}
