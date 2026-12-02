import 'dart:async';

import 'package:dsh_remote/dsh_remote.dart';
import 'package:dsh_remote/src/account/remote_account.dart' show MemorySecretStore;
import 'package:test/test.dart';

import 'support/fake_remote.dart';

int _describeCalls(FakeRemoteHost host) =>
    host.rpcMethods.where((m) => m == 'harness.transport.describe').length;

void main() {
  test('a joining probe with a shorter budget does not wait the first caller out', () async {
    final server = await FakeRemoteServer.start();
    final host = await FakeRemoteHost.start(server);
    final account = RemoteAccount(secrets: MemorySecretStore(), serverUrl: server.url);
    addTearDown(() async {
      await account.close();
      await host.close();
      await server.close();
    });
    await account.loginWithPassword(FakeRemoteServer.account, FakeRemoteServer.password);
    final client = await account.connectHost(
      (await account.listHosts()).single,
      muxOptions: const MuxOptions(readyTimeout: Duration(seconds: 3)),
    );
    final carrier = client.remoteCarrier!;

    // The first probe is already in flight on the 10 s default; the Host is
    // stalled so it will not answer. A second caller with a 200 ms budget must
    // join that one RPC and give up at its own deadline — reporting
    // not-confirmed-healthy (false), which claims the rebuild — instead of
    // sitting out the first caller's 10 s.
    host.stallDescribe = true;
    final baseline = _describeCalls(host); // includes the connect-handshake describe
    final first = carrier.probe(); // one more describe for the session
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final sw = Stopwatch()..start();
    final second = await carrier.probe(timeout: const Duration(milliseconds: 200));
    sw.stop();
    expect(second, isFalse); // budget expired → not confirmed healthy → rebuild
    expect(sw.elapsedMilliseconds, lessThan(2000)); // did not wait out the 10 s default
    // The second caller joined the first's RPC, not a fresh one.
    expect(_describeCalls(host), baseline + 1);
    unawaited(first); // let the original caller run its course
  });

  test('a probe after reconnect targets the new session, not the retired one', () async {
    final server = await FakeRemoteServer.start();
    final host = await FakeRemoteHost.start(server);
    final account = RemoteAccount(secrets: MemorySecretStore(), serverUrl: server.url);
    addTearDown(() async {
      await account.close();
      await host.close();
      await server.close();
    });
    await account.loginWithPassword(FakeRemoteServer.account, FakeRemoteServer.password);
    final client = await account.connectHost(
      (await account.listHosts()).single,
      muxOptions: const MuxOptions(readyTimeout: Duration(seconds: 3)),
    );
    final carrier = client.remoteCarrier!;

    // Hold the first session's probe in flight, then reconnect so a new
    // session is established. The first describe is still unanswered.
    host.stallDescribe = true;
    unawaited(carrier.probe());
    await Future<void>.delayed(const Duration(milliseconds: 150));
    // At least the probe's describe is in flight; reconnect may add its own.
    expect(_describeCalls(host), greaterThanOrEqualTo(1));

    // Reconnect drops the first socket and opens a new session. The Host now
    // answers. A fresh probe must issue its OWN describe for the new session —
    // if the dedup key were still the retired session's in-flight future, this
    // would block on the 10 s default.
    carrier.reconnect();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    host.stallDescribe = false;
    final sw = Stopwatch()..start();
    final healthy = await carrier.probe();
    sw.stop();
    expect(healthy, isTrue);
    expect(sw.elapsedMilliseconds, lessThan(5000)); // answered promptly, not the 10 s default
    expect(_describeCalls(host), greaterThanOrEqualTo(2)); // the new session was probed
  });
}
