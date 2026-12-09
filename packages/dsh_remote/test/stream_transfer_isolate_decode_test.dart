import 'dart:async';
import 'dart:convert';

import 'package:dsh_remote/dsh_remote.dart';
import 'package:test/test.dart';

import 'support/fake_remote.dart';

/// S3: large transferred snapshots must decode off the UI thread. These cases
/// pin that the decode path (whether it takes the background-isolate branch or
/// the inline small-payload branch) still yields the exact item value, and
/// that a malformed large transfer still surfaces a clean error frame rather
/// than hanging or crashing the main isolate.
void main() {
  late FakeRemoteServer server;
  late FakeRemoteHost host;
  late RemoteAccount account;
  setUp(() async {
    server = await FakeRemoteServer.start();
    host = await FakeRemoteHost.start(server);
    account = RemoteAccount(secrets: MemorySecretStore(), serverUrl: server.url);
    await account.loginWithPassword(FakeRemoteServer.account, FakeRemoteServer.password);
  });
  tearDown(() async {
    expect(server.protocolErrors, isEmpty);
    await account.close();
    await host.close();
    await server.close();
  });
  Future<DshClient> connect() async => account.connectHost((await account.listHosts()).single);

  test('a large (>128 KB) transferred frame decodes to the exact item value', () async {
    host.capabilities.add('harness.remote.stream.transfer.v1');
    final large = 'x' * (5 * 1024 * 1024); // 5 MiB, well past the isolate threshold
    host.onOpen = (s) {
      s.pushTransferred(large);
      s.complete();
    };
    final client = await connect();
    expect(await client.mux.open('session/follow', const {}).items.toList(), [large]);
    expect(host.rpcMethods, contains('harness.remote.transfer.close'));
    expect(host.connections.values.every((c) => c.transfers.isEmpty), isTrue);
  });

  test('a small (<128 KB) transferred frame decodes to the exact item value', () async {
    host.capabilities.add('harness.remote.stream.transfer.v1');
    final small = 'y' * (64 * 1024); // 64 KiB, below the isolate threshold
    host.onOpen = (s) {
      s.pushTransferred(small);
      s.complete();
    };
    final client = await connect();
    expect(await client.mux.open('session/follow', const {}).items.toList(), [small]);
  });

  test('a malformed large transferred frame still surfaces a clean error frame', () async {
    host.capabilities.add('harness.remote.stream.transfer.v1');
    host.onOpen = (s) => s.pushTransferred('x' * (1024 * 1024));
    // Corrupt one chunk to the same byte length but invalid UTF-8: the
    // assembled frame no longer decodes to JSON. The decode (isolate or inline)
    // must throw, the error frame must surface, and the Host allocation must
    // be released — not hang.
    host.transferRead = (chunk) async {
      final original = chunk['data']! as String;
      final bytes = base64Decode(original);
      // Flip a byte to an invalid UTF-8 lead so utf8.decode throws.
      bytes[0] = 0xFF;
      return {...chunk, 'data': base64Encode(bytes)};
    };
    final client = await connect();
    await expectLater(
      client.mux.open('session/follow', const {}).items.drain<void>(),
      throwsA(
        isA<DshRemoteException>()
            .having((e) => e.code, 'code', 'INVALID_MESSAGE')
            .having((e) => e.details.containsKey('retryable'), 'no retryable flag', false),
      ),
    );
    expect(host.connections.values.every((c) => c.transfers.isEmpty), isTrue);
  });
}
