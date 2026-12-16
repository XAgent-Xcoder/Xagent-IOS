import 'package:dsh_remote/dsh_remote.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xagent/remote/relay/login_storefront.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dsh/login/storefront');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('reads each time and only accepts known group names', () async {
    Object? reply;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'current');
      expect(call.arguments, isNull);
      return reply;
    });
    for (final (value, expected) in [
      ({'group': 'mainland', 'marker': 'a'}, StorefrontGroup.mainland),
      ({'group': 'international', 'marker': 'b'}, StorefrontGroup.international),
      ({'group': 'unknown', 'marker': 'c'}, StorefrontGroup.unknown),
      ({'group': 'USA', 'marker': 'd'}, StorefrontGroup.unknown),
      ({'group': 'international'}, StorefrontGroup.unknown),
      ({'group': 'international', 'marker': ''}, StorefrontGroup.unknown),
      ('international', StorefrontGroup.unknown),
      ('USA', StorefrontGroup.unknown),
      (1, StorefrontGroup.unknown),
      (null, StorefrontGroup.unknown),
    ]) {
      reply = value;
      expect(await readLoginStorefront(), expected);
    }
  });

  test('HKG to USA changes the marker within one group but does not poison a new login', () async {
    var marker = 'first';
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.arguments, isNull);
      return {'group': 'international', 'marker': marker};
    });
    final read = createLoginStorefrontReader();
    expect(await read(), StorefrontGroup.international);
    expect(await read(), StorefrontGroup.international);
    marker = 'second';
    final retry = createLoginStorefrontReader();
    expect(await retry(), StorefrontGroup.international);
    await expectLater(
      read(),
      throwsA(
        isA<RemoteConnectException>()
            .having((e) => e.failure.code, 'code', 'STOREFRONT_CHANGED')
            .having((e) => e.failure.retryable, 'retryable', true),
      ),
    );
    expect(await retry(), StorefrontGroup.international);
  });

  test('missing or unavailable bridge fails closed', () async {
    expect(await readLoginStorefront(), StorefrontGroup.unknown);
    messenger.setMockMethodCallHandler(channel, (_) async => throw PlatformException(code: 'unavailable'));
    expect(await readLoginStorefront(), StorefrontGroup.unknown);
  });
}
