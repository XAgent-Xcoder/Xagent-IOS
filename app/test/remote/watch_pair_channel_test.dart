import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xagent/remote/relay/watch_pair_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const codec = StandardMethodCodec();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final fields = {
    'deviceId': '00112233-4455-6677-8899-aabbccddeeff',
    'requestId': 'A' * 43,
    'codeChallenge': 'B' * 43,
    'identityKey': 'C' * 43,
  };
  Future<Object?> send(Object? args, {String method = 'authorize'}) async {
    final result = await messenger.handlePlatformMessage(
      'dsh/watch/pair',
      codec.encodeMethodCall(MethodCall(method, args)),
      null,
    );
    return result == null ? null : codec.decodeEnvelope(result);
  }

  test('only accepts exact pairing messages; returns no account data', () async {
    var calls = 0;
    final close = bindWatchPairChannel((request) async {
      calls++;
      expect(request, fields);
      return true;
    });
    addTearDown(close);
    expect(await send(fields, method: 'other'), isNull);
    for (final bad in [
      null,
      {},
      {...fields, 'extra': 0},
      {...fields, 'identityKey': 0},
      {...fields, 'requestId': '!' * 43},
      {...fields, 'deviceId': 'invalid'},
      {...fields, 'codeChallenge': ''},
    ]) {
      expect(await send(bad), isNull);
    }
    expect(calls, 0);
    expect(await send(fields), 'approved');
    expect(calls, 1);
    close();
    expect(await send(fields), isNull);
  });

  test('replacement retires pending replies and owns the handler', () async {
    final pending = Completer<bool>();
    final started = Completer<void>();
    final old = bindWatchPairChannel((_) {
      started.complete();
      return pending.future;
    });
    final first = send(fields);
    await started.future;
    expect(await send(fields), isNull);
    final close = bindWatchPairChannel((_) async => true);
    addTearDown(close);
    old();
    pending.complete(true);
    expect(await first, isNull);
    expect(await send(fields), 'approved');
  });

  testWidgets('timeout drops late approval and allows retry', (tester) async {
    final pending = Completer<bool>();
    var calls = 0;
    final close = bindWatchPairChannel((_) => ++calls == 1 ? pending.future : Future.value(true));
    addTearDown(close);
    final first = send(fields);
    await tester.pump(const Duration(seconds: 5));
    expect(await first, isNull);
    pending.complete(true);
    await tester.pump();
    expect(await send(fields), 'approved');
  });

  test('failure or rejection never approves', () async {
    var calls = 0;
    final close = bindWatchPairChannel((_) async {
      if (++calls == 1) throw StateError('unavailable');
      return false;
    });
    addTearDown(close);
    expect(await send(fields), isNull);
    expect(await send(fields), isNull);
    expect(calls, 2);
  });
}
