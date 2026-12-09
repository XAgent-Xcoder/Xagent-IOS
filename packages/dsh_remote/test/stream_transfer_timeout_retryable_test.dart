import 'dart:async';

import 'package:dsh_remote/dsh_remote.dart';
import 'package:test/test.dart';

import 'support/fake_remote.dart';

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

  Future<DshClient> connect({
    Duration streamControlTimeout = const Duration(milliseconds: 100),
    Duration chunkReadTimeout = const Duration(milliseconds: 100),
    Duration transferTotalTimeout = const Duration(milliseconds: 300),
  }) async {
    return account.connectHost(
      (await account.listHosts()).single,
      streamControlTimeout: streamControlTimeout,
      chunkReadTimeout: chunkReadTimeout,
      transferTotalTimeout: transferTotalTimeout,
    );
  }

  test('a stream.open deadline surfaces a retryable error frame', () async {
    // The Host never answers the open; the client's streamControlTimeout
    // deadline ends it as a local RPC_TIMEOUT (retryable).
    host.stallStreamOpen = true;
    final client = await connect(streamControlTimeout: const Duration(milliseconds: 100));
    await expectLater(
      client.mux.open('session/follow', const {}).items.drain<void>(),
      throwsA(
        isA<DshRemoteException>()
            .having((e) => e.code, 'code', 'RPC_TIMEOUT')
            .having((e) => e.details['retryable'], 'retryable', true),
      ),
    );
  });

  test('a chunk read deadline surfaces a retryable error frame', () async {
    host.capabilities.add('harness.remote.stream.transfer.v1');
    host.onOpen = (s) => s.pushTransferred('x' * (1024 * 1024)); // 2 chunks
    host.transferRead = (_) => Completer<Map<String, Object?>>().future; // never answers
    final client = await connect();
    await expectLater(
      client.mux.open('session/follow', const {}).items.drain<void>(),
      throwsA(
        isA<DshRemoteException>()
            .having((e) => e.code, 'code', 'RPC_TIMEOUT')
            .having((e) => e.details['retryable'], 'retryable', true),
      ),
    );
  });

  test('the transfer total budget caps a slow drip before any chunk deadline fires', () async {
    host.capabilities.add('harness.remote.stream.transfer.v1');
    host.onOpen = (s) => s.pushTransferred('x' * (2 * 1024 * 1024)); // 4 chunks
    // Each read answers, but slower than the total budget: no single chunk
    // hits its per-chunk deadline, yet the transfer must be cut off anyway.
    host.transferRead = (chunk) async {
      await Future<void>.delayed(const Duration(milliseconds: 150));
      return chunk;
    };
    final client = await connect(
      chunkReadTimeout: const Duration(milliseconds: 1000),
      transferTotalTimeout: const Duration(milliseconds: 250),
    );
    await expectLater(
      client.mux.open('session/follow', const {}).items.drain<void>(),
      throwsA(
        isA<DshRemoteException>()
            .having((e) => e.code, 'code', 'RPC_TIMEOUT')
            .having((e) => e.details['retryable'], 'retryable', true)
            .having((e) => e.message, 'message', contains('exceeded total budget')),
      ),
    );
  });

  test('a malformed transferred frame stays non-retryable', () async {
    host.capabilities.add('harness.remote.stream.transfer.v1');
    host.onOpen = (s) => s.pushTransferred('bad', changeFrame: (frame) => {...frame, 'streamId': 'another-stream'});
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

  test('a Host stream failure keeps its code and stays non-retryable without the flag', () async {
    host.onOpen = (s) => s.fail('session/writer-held', 'Another writer holds this session.');
    final client = await connect();
    await expectLater(
      client.mux.open('session/follow', const {}).items.drain<void>(),
      throwsA(
        isA<DshRemoteException>()
            .having((e) => e.code, 'code', 'session/writer-held')
            .having((e) => e.details.containsKey('retryable'), 'no retryable injected', false),
      ),
    );
  });
}
