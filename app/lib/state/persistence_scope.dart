/// Shared persistence scope helper for remote hosts (Relay + SSH).
///
/// Relay hosts are isolated per signed-in Relay account ID (`<userId>.db`).
/// Saved SSH hosts have no Relay account and share the dedicated `'ssh'`
/// namespace (`ssh.db`), isolated by `host.id` and cleaned up when an SSH host
/// is removed.
library;

import 'hosts_state.dart' show HostKind, HostRef;

/// Fixed local persistence namespace for saved SSH hosts.
const String sshPersistenceAccount = 'ssh';

/// Whether [host] uses remote local persistence, minimal tail-window resume,
/// and idle background sync.
bool isPersistedRemoteHost(HostRef host) =>
    host.kind == HostKind.relay || host.kind == HostKind.ssh;

/// Resolves the local persistence account namespace for [host], or null when
/// [host] does not have an active persistence scope.
String? persistenceAccountFor(HostRef host, {String? relayAccountId}) => switch (host.kind) {
  HostKind.relay => (relayAccountId != null && relayAccountId.isNotEmpty) ? relayAccountId : null,
  HostKind.ssh => sshPersistenceAccount,
  HostKind.local || HostKind.orca => null,
};
