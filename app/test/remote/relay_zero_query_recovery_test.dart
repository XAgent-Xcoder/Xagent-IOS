import 'dart:async';
import 'package:xagent/remote/link_status.dart';
import 'package:xagent/remote/relay/relay_backend.dart';
import 'package:xagent/remote/relay/dsh_remote_backend.dart';
import 'package:xagent/remote/secret_store.dart' as app_secrets;
import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_remote/dsh_remote.dart' as remote;
import 'package:flutter_test/flutter_test.dart';
import '../../../packages/dsh_remote/test/support/fake_remote.dart';

const _guard = Duration(seconds: 8);

/// Shared in-memory SecretStore so both backends' accounts see the same pins.
class _Secrets implements app_secrets.SecretStore, remote.SecretStore {
  final _values = <String, String>{};
  @override
  Future<String?> read(String key) async => _values[key];
  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}

void main() {
  test('recovery of a paired host with an empty cache makes zero list queries', () async {
    final server = await FakeRemoteServer.start();
    addTearDown(() => server.close().timeout(_guard));
    final host = await FakeRemoteHost.start(server, name: 'Recovery');
    addTearDown(() => host.close().timeout(_guard));

    final secrets = _Secrets();

    // Backend A: login, listHosts, approveHost — writes the pin to secrets.
    final accountA = remote.RemoteAccount(secrets: secrets, serverUrl: server.url);
    final backendA = DshRemoteRelayBackend(secrets: secrets, account: accountA, direct: false);
    addTearDown(() => backendA.close().timeout(_guard));
    await backendA.loginWithPassword(FakeRemoteServer.account, FakeRemoteServer.password);
    final listed = await backendA.listHosts();
    final hostA = listed.singleWhere((h) => h.id == host.deviceId);
    backendA.approveHost(hostA);
    await accountA.close();

    // Backend B: same secrets (pin is there), but _hosts cache is empty —
    // simulates a cold-start recovery where the user never opened the remote
    // page, so listHosts was never called on this backend instance.
    final accountB = remote.RemoteAccount(secrets: secrets, serverUrl: server.url);
    final backendB = DshRemoteRelayBackend(secrets: secrets, account: accountB, direct: false);
    addTearDown(() => backendB.close().timeout(_guard));
    await backendB.loginWithPassword(FakeRemoteServer.account, FakeRemoteServer.password);

    // Count list queries: GET /api/v1/devices (the full table). The single-device
    // descriptor is GET /api/v1/devices/{id} — a different path.
    final before = server.requests.where((r) => r == 'GET /api/v1/devices').length;

    // connectHost with a stub — the zero-query recovery path.
    final stub = RelayHost(
      id: host.deviceId,
      name: 'Recovery',
      online: true,
      platform: 'darwin',
    );
    try {
      await backendB.connectHost(stub).timeout(_guard);
    } on HostLinkError {
      // A version/presence mismatch is fine; the test is about the query count.
    }

    final after = server.requests.where((r) => r == 'GET /api/v1/devices').length;
    expect(
      after - before,
      0,
      reason: 'recovery of a paired host must not trigger a full list query; '
          'the authoritative presence check is the single-device descriptor (api.device)',
    );
  });

  // The production entry point: connection_state.dart's RelayHostLink.resolveHost
  // now calls backend.describeHost(host.id) before falling back to listHosts.
  // This test drives that same backend.describeHost against the real fake Server
  // and asserts the full listing stays at zero while the single descriptor is
  // queried once. If resolveHost regressed to listHosts-first, the full-table
  // count would climb.
  test('describeHost (the production resolveHost entry) makes zero list queries', () async {
    final server = await FakeRemoteServer.start();
    addTearDown(() => server.close().timeout(_guard));
    final host = await FakeRemoteHost.start(server, name: 'Recovery');
    addTearDown(() => host.close().timeout(_guard));

    final secrets = _Secrets();

    // Backend A: login, listHosts, approveHost — writes the pin.
    final accountA = remote.RemoteAccount(secrets: secrets, serverUrl: server.url);
    final backendA = DshRemoteRelayBackend(secrets: secrets, account: accountA, direct: false);
    addTearDown(() => backendA.close().timeout(_guard));
    await backendA.loginWithPassword(FakeRemoteServer.account, FakeRemoteServer.password);
    final listed = await backendA.listHosts();
    backendA.approveHost(listed.singleWhere((h) => h.id == host.deviceId));
    await accountA.close();

    // Backend B: cold start, pin is there, _hosts empty — production recovery.
    final accountB = remote.RemoteAccount(secrets: secrets, serverUrl: server.url);
    final backendB = DshRemoteRelayBackend(secrets: secrets, account: accountB, direct: false);
    addTearDown(() => backendB.close().timeout(_guard));
    await backendB.loginWithPassword(FakeRemoteServer.account, FakeRemoteServer.password);

    final beforeFull = server.requests.where((r) => r == 'GET /api/v1/devices').length;
    final beforeDesc = server.requests.where((r) => r == 'GET /api/v1/devices/${host.deviceId}').length;

    // The production closure's first call.
    final described = await backendB.describeHost(host.deviceId).timeout(_guard);

    final afterFull = server.requests.where((r) => r == 'GET /api/v1/devices').length;
    final afterDesc = server.requests.where((r) => r == 'GET /api/v1/devices/${host.deviceId}').length;
    expect(afterFull - beforeFull, 0, reason: 'describeHost must not pull the full table');
    expect(afterDesc - beforeDesc, 1, reason: 'describeHost queries the single-device descriptor exactly once');
    expect(described.id, host.deviceId);
    expect(described.name, 'Recovery');
  });
}
