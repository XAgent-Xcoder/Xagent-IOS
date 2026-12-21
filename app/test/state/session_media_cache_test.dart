import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xagent/state/attachments.dart';
import 'package:xagent/state/connection_state.dart';
import 'package:xagent/state/hosts_state.dart';
import 'package:xagent/state/session_media_cache.dart';

class _RelayHost extends ActiveHostController {
  @override
  HostRef build() => const HostRef.relay('mac', name: 'Mac');
}

class _RelayAccount extends RelayAccountController {
  @override
  Future<RelayAccountState> build() async => const RelayAccountState(
    available: true,
    server: 'agent.xcodex.vip',
    user: RelayUser(id: 'u1', displayName: 'Test'),
  );
}

void main() {
  late Directory tmp;
  late SessionMediaCache cache;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('session-media-cache-test-');
    cache = SessionMediaCache(Directory('${tmp.path}/media'));
  });

  tearDown(() => tmp.delete(recursive: true));

  test('write then read recovers bytes and isolates by account, host, and session', () async {
    final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4]);
    await cache.write('acct-a', 'mac', 's1', 'img-1', png);

    expect(await cache.read('acct-a', 'mac', 's1', 'img-1'), png);
    expect(await cache.read('acct-b', 'mac', 's1', 'img-1'), isNull);
    expect(await cache.read('acct-a', 'nas', 's1', 'img-1'), isNull);
    expect(await cache.read('acct-a', 'mac', 's2', 'img-1'), isNull);
  });

  test('unsafe attachment ids are hashed safely inside the session directory', () async {
    final data = Uint8List.fromList([1, 2, 3, 4, 5]);
    await cache.write('acct-a', 'mac', 's1', '../escape/img?v=1', data);
    expect(await cache.read('acct-a', 'mac', 's1', '../escape/img?v=1'), data);
    expect(File('${tmp.path}/media/acct-a/mac/escape/img?v=1.bin').existsSync(), isFalse);
  });

  test('deleteSession and clearAccount drop only their scoped media', () async {
    final data = Uint8List.fromList([10, 20, 30]);
    await cache.write('acct-a', 'mac', 's1', 'img-1', data);
    await cache.write('acct-a', 'mac', 's2', 'img-2', data);
    await cache.write('acct-b', 'mac', 's1', 'img-1', data);

    await cache.deleteSession('acct-a', 'mac', 's1');
    expect(await cache.read('acct-a', 'mac', 's1', 'img-1'), isNull);
    expect(await cache.read('acct-a', 'mac', 's2', 'img-2'), data);

    await cache.clearAccount('acct-a');
    expect(await cache.read('acct-a', 'mac', 's2', 'img-2'), isNull);
    expect(await cache.read('acct-b', 'mac', 's1', 'img-1'), data);
  });

  test('per-account byte budget evicts oldest files while keeping the newest write', () async {
    final small = SessionMediaCache(Directory('${tmp.path}/budget'), maxAccountBytes: 10);
    await small.write('acct-a', 'mac', 's1', 'old', Uint8List.fromList([1, 2, 3, 4, 5, 6]));
    // Ensure distinct mtime on filesystems with 1s granularity.
    final oldFile = File('${tmp.path}/budget/acct-a/mac/s1/old.bin');
    await oldFile.setLastModified(DateTime.now().subtract(const Duration(seconds: 10)));

    await small.write('acct-a', 'mac', 's1', 'new', Uint8List.fromList([7, 8, 9, 10, 11, 12]));
    expect(await small.read('acct-a', 'mac', 's1', 'old'), isNull);
    expect(await small.read('acct-a', 'mac', 's1', 'new'), Uint8List.fromList([7, 8, 9, 10, 11, 12]));
  });

  test('sessionImageProvider serves cached bytes offline when client is null', () async {
    final cachedBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 9, 8, 7]);
    await cache.write('u1', 'mac', 's1', 'att-1', cachedBytes);

    final container = ProviderContainer(
      overrides: [
        activeConnectionProvider.overrideWith((ref) => const AsyncData(null)),
        activeHostProvider.overrideWith(_RelayHost.new),
        relayAccountProvider.overrideWith(() => _RelayAccount()),
        sessionMediaCacheProvider.overrideWithValue(AsyncData(cache)),
      ],
    );
    addTearDown(container.dispose);

    // Wait for async relayAccountProvider to resolve.
    await container.read(relayAccountProvider.future);
    final attachment = const ImageAttachment(attachmentId: 'att-1', mediaType: 'image/png');
    final result = await container.read(sessionImageProvider(('s1', attachment)).future);
    expect(result, cachedBytes);
  });
}
