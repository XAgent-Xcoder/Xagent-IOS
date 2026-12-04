// Task 1: describeHost resolves a paired host from the single-device descriptor
// with zero full-listing queries — the production recovery path that listHosts
// (a GET /api/v1/devices plus per-host descriptors) used to do.
import 'package:dsh_remote/dsh_remote.dart';
import 'package:test/test.dart';

import 'support/fake_remote.dart';

void main() {
  test('describeHost makes zero full-table queries and returns the descriptor', () async {
    final server = await FakeRemoteServer.start();
    addTearDown(() => server.close().timeout(const Duration(seconds: 5)));
    final host = await FakeRemoteHost.start(server);
    addTearDown(() => host.close().timeout(const Duration(seconds: 5)));
    await host.goOffline();
    await host.goOnline();

    final account = RemoteAccount(secrets: MemorySecretStore(), serverUrl: server.url);
    addTearDown(() => account.close().timeout(const Duration(seconds: 5)));
    await account.loginWithPassword(FakeRemoteServer.account, FakeRemoteServer.password);

    final before = server.requests.where((r) => r == 'GET /api/v1/devices').length;
    final described = await account.describeHost(host.deviceId);
    final after = server.requests.where((r) => r == 'GET /api/v1/devices').length;

    expect(after - before, 0, reason: 'a single-Host recovery must not pull the full device table');
    expect(server.requests.where((r) => r == 'GET /api/v1/devices/${host.deviceId}'), hasLength(1),
        reason: 'the authoritative single-device descriptor is queried exactly once');
    expect(described.id, host.deviceId);
    expect(described.name, 'Fake Workstation');
    expect(described.online, isTrue);
    // No pin yet: the key is reported, trust is unpinned.
    expect(described.trust, RemoteHostTrust.unpinned);
  });

  test('describeHost reflects a stored pin as trusted', () async {
    final server = await FakeRemoteServer.start();
    addTearDown(() => server.close().timeout(const Duration(seconds: 5)));
    final host = await FakeRemoteHost.start(server);
    addTearDown(() => host.close().timeout(const Duration(seconds: 5)));
    await host.goOffline();
    await host.goOnline();

    final secrets = MemorySecretStore();
    final account = RemoteAccount(secrets: secrets, serverUrl: server.url);
    addTearDown(() => account.close().timeout(const Duration(seconds: 5)));
    await account.loginWithPassword(FakeRemoteServer.account, FakeRemoteServer.password);

    // Pin through one connect (writes the identity key to secrets).
    final listed = (await account.listHosts()).single;
    final client = await account.connectHost(listed, confirmNewHost: (h) async => true).timeout(const Duration(seconds: 8));
    await client.close();
    final pinned = await account.describeHost(host.deviceId);
    expect(pinned.trust, RemoteHostTrust.pinned);
    expect(pinned.identityKey, isNotNull);
  });
}
