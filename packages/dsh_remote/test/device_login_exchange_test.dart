import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_remote/dsh_remote.dart';
import 'package:test/test.dart';

// Exercise the actual origin check and serialized requests without contacting it.
class _LoopbackClient implements HttpClient {
  _LoopbackClient(this.port);
  final int port;
  final _client = HttpClient();

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      _client.openUrl(method, Uri.http('127.0.0.1:$port', url.path));

  @override
  void close({bool force = false}) => _client.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('device login storefront', () {
    late HttpServer server;
    late _LoopbackClient client;
    late Map<String, dynamic> start;
    late List<String> requests;
    late String status;
    late StorefrontGroup currentGroup;
    late String changeAt;
    late Completer<void> abandoned;
    final watch = {'requestId': 'a' * 43, 'deviceId': '00112233-4455-6677-8899-aabbccddeeff', 'identityKey': 'b' * 43, 'codeChallenge': 'c' * 43};

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      client = _LoopbackClient(server.port);
      requests = [];
      abandoned = Completer<void>();
      status = 'expired';
      currentGroup = StorefrontGroup.mainland;
      changeAt = 'poll';
      server.listen((request) async {
        final body = jsonDecode(await utf8.decodeStream(request)) as Map<String, dynamic>;
        final action = request.uri.pathSegments.last;
        requests.add(action);
        request.response.headers.contentType = ContentType.json;
        switch (action) {
          case 'approve-watch':
            expect(request.method, 'POST');
            expect(request.uri.path, '/api/v1/auth/device/approve-watch');
            expect(request.headers.value(HttpHeaders.authorizationHeader), 'Bearer synthetic-access-token');
            expect(body, watch);
            request.response.write(jsonEncode({'status': 'approved', 'requestId': status == 'wrong' ? 'other' : body['requestId']}));
          case 'start':
            start = body;
            request.response.write(jsonEncode({
              'requestId': 'request',
              'loginUrl': 'https://example.invalid/login',
              'pickupToken': 'p' * 43,
              'expiresAt': DateTime.now().add(Duration(seconds: changeAt == 'expiry' ? 2 : 60)).millisecondsSinceEpoch,
            }));
          case 'poll':
            expect(body.keys, unorderedEquals(['requestId', 'pickupToken']));
            if (status == 'ready' && changeAt == 'poll') currentGroup = StorefrontGroup.international;
            request.response.write(jsonEncode({'status': status, 'state': start['state'], 'code': 'c' * 43}));
          case 'exchange':
            currentGroup = StorefrontGroup.international;
            request.response.write(jsonEncode({
              'deviceId': changeAt == 'mismatch' ? 'other-device' : start['device']['deviceId'],
              'account': 'test@example.invalid',
              'accessToken': changeAt == 'mismatch' ? 'unused-access-token' : 'synthetic-access-token',
              'accessTokenExpiresAt': 2000000000000,
              'refreshToken': 'synthetic-refresh-token',
              'refreshTokenExpiresAt': 2000000100000,
            }));
          case 'abandon':
            expect(request.method, 'POST');
            expect(request.uri.path, '/api/v1/auth/device/abandon');
            expect(request.headers.value(HttpHeaders.authorizationHeader), isNull);
            expect(body, {
              'requestId': 'request',
              'pickupToken': 'p' * 43,
              'accessToken': changeAt == 'mismatch' ? 'unused-access-token' : 'synthetic-access-token',
            });
            request.response.write('{"status":"cancelled"}');
            abandoned.complete();
          case 'cancel':
            expect(body.keys, unorderedEquals(['requestId', 'pickupToken']));
            request.response.write('{}');
          default:
            fail('Unexpected endpoint: $action');
        }
        await request.response.close();
      });
    });

    tearDown(() async {
      client.close(force: true);
      await server.close(force: true);
    });

    RemoteAccount account([String? origin]) {
      final account = RemoteAccount(secrets: MemorySecretStore(), serverUrl: origin, httpClient: client);
      addTearDown(account.close);
      return account;
    }

    Matcher failure(String code) => throwsA(isA<RemoteConnectException>().having((e) => e.failure.code, 'code', code));

    test('only a signed-in active official phone can approve a matching watch', () async {
      final storage = MemorySecretStore();
      final phone = RemoteAccount(secrets: storage, platform: 'dsh-app-ios', httpClient: client);
      addTearDown(phone.close);
      bool active() => true;
      expect(await phone.approveWatch(watch, active), isFalse);
      status = 'ready';
      await (await phone.startDeviceLogin()).result;
      requests.clear();
      expect(await phone.approveWatch(watch, () => false), isFalse);
      expect(await phone.approveWatch({...watch, 'other': 'unexpected'}, active), isFalse);
      final custom = RemoteServerApi('https://self.example.invalid', httpClient: client);
      addTearDown(custom.close);
      expect(await custom.approveWatch('unused', watch, active), isFalse);
      expect(requests, isEmpty);
      expect(await phone.approveWatch(watch, active), isTrue);
      status = 'wrong';
      expect(await phone.approveWatch(watch, active), isFalse);
      final replacement = RemoteAccount(secrets: storage, platform: 'dsh-app-ios', httpClient: client);
      addTearDown(replacement.close);
      expect(await replacement.currentUser(), isNotNull);
      status = 'ready';
      final pending = phone.approveWatch(watch, active);
      final logout = phone.logout(revokeDevice: false);
      expect(await replacement.approveWatch(watch, active), isFalse);
      await logout;
      expect(await replacement.approveWatch(watch, active), isFalse);
      expect(await pending, isFalse);
      expect(requests, ['approve-watch', 'approve-watch']);
    });

    for (final value in StorefrontGroup.values) {
      test('official start sends only ${value.name} and expiry leaves no user', () async {
        final remote = account();
        final login = await remote.startDeviceLogin(readStorefrontGroup: () async => value);
        expect(start.keys, unorderedEquals(['device', 'state', 'codeChallenge', 'storefrontGroup']));
        expect(start['storefrontGroup'], value.name);
        expect(login.loginUrl.toString(), 'https://example.invalid/login');
        await expectLater(login.result, failure('DEVICE_LOGIN_EXPIRED'));
        expect(await remote.currentUser(), isNull);
      });
    }

    test('legacy start omits the field and respects server cancellation', () async {
      status = 'cancelled';
      final remote = account();
      final login = await remote.startDeviceLogin();
      expect(start.keys, unorderedEquals(['device', 'state', 'codeChallenge']));
      await expectLater(login.result, failure('LOGIN_CANCELLED'));
      expect(await remote.currentUser(), isNull);
    });

    test('same host on a different port never reads or sends the group', () async {
      final remote = account('https://agent.xcodex.vip:8443');
      final login = await remote.startDeviceLogin(readStorefrontGroup: () async => fail('unexpected read'));
      expect(start.containsKey('storefrontGroup'), isFalse);
      await expectLater(login.result, failure('DEVICE_LOGIN_EXPIRED'));
    });

    test('REST layer also suppresses an explicit group on self-hosted starts', () async {
      final api = RemoteServerApi('https://self.example.invalid', httpClient: client);
      addTearDown(api.close);
      const device = DeviceDescriptor(
        deviceId: 'test-device',
        name: 'Test',
        role: 'client',
        platform: 'ios',
        identityKey: 'test-key',
        clientVersion: '1',
      );
      await api.startDeviceLogin(device, 'challenge', 'state', storefrontGroup: StorefrontGroup.mainland);
      expect(start.containsKey('storefrontGroup'), isFalse);
      await api.abandonDeviceLogin('request', 'p' * 43, 'synthetic-access-token');
      expect(requests, ['start']);
    });

    for (final withGroup in [true, false]) {
      test('device mismatch abandons only the new pair (storefront: $withGroup)', () async {
        status = 'ready';
        final remote = RemoteAccount(secrets: MemorySecretStore(), platform: 'dsh-app-ios', httpClient: client);
        addTearDown(remote.close);
        final original = await (await remote.startDeviceLogin()).result;
        requests.clear();
        changeAt = 'mismatch';
        final login = await remote.startDeviceLogin(
          readStorefrontGroup: withGroup ? () async => StorefrontGroup.international : null,
        );
        await expectLater(login.result, failure('INVALID_MESSAGE'));
        expect(requests, ['start', 'poll', 'exchange', 'abandon']);
        expect((await remote.currentUser())?.deviceId, original.deviceId);
        expect(await remote.approveWatch(watch, () => true), isTrue);
      });
    }

    test('reader-reported storefront change cancels the ready request before exchange', () async {
      status = 'ready';
      final remote = account();
      const changed = RemoteConnectException(
        RemoteFailure('STOREFRONT_CHANGED', 'The storefront changed. Please sign in again.', retryable: true),
      );
      final login = await remote.startDeviceLogin(readStorefrontGroup: () async {
        if (requests.contains('poll')) throw changed;
        return StorefrontGroup.international;
      });
      await expectLater(login.result, throwsA(same(changed)));
      expect(requests, ['start', 'poll', 'cancel']);
      expect(await remote.currentUser(), isNull);
    });

    test('reader-reported change after exchange abandons only the issued pair', () async {
      status = 'ready';
      changeAt = 'exchange';
      final remote = account();
      final login = await remote.startDeviceLogin(readStorefrontGroup: () async {
        if (requests.contains('exchange')) {
          throw const RemoteConnectException(
            RemoteFailure('STOREFRONT_CHANGED', 'The storefront changed. Please sign in again.', retryable: true),
          );
        }
        return StorefrontGroup.international;
      });
      await expectLater(login.result, failure('STOREFRONT_CHANGED'));
      expect(requests, ['start', 'poll', 'exchange', 'abandon']);
      expect(await remote.currentUser(), isNull);
    });

    test('expiry during the final storefront read abandons the issued pair', () async {
      status = 'ready';
      changeAt = 'expiry';
      final remote = account();
      late RemoteLogin login;
      login = await remote.startDeviceLogin(readStorefrontGroup: () async {
        if (requests.contains('exchange')) {
          await Future<void>.delayed(login.expiresAt.difference(DateTime.now()) + const Duration(milliseconds: 10));
        }
        return StorefrontGroup.mainland;
      });
      await expectLater(login.result, failure('LOGIN_EXPIRED'));
      expect(requests, ['start', 'poll', 'exchange', 'abandon']);
      expect(await remote.currentUser(), isNull);
    });

    test('cancelling during the final storefront read abandons without waiting for StoreKit', () async {
      status = 'ready';
      changeAt = 'exchange';
      final remote = account();
      final reading = Completer<void>();
      final release = Completer<void>();
      final login = await remote.startDeviceLogin(readStorefrontGroup: () async {
        if (requests.contains('exchange')) {
          reading.complete();
          await release.future;
        }
        return currentGroup;
      });
      await reading.future;
      final result = expectLater(login.result, failure('LOGIN_CANCELLED'));
      login.cancel();
      await result;
      await abandoned.future;
      release.complete();
      await Future<void>.delayed(Duration.zero);
      expect(requests, ['start', 'poll', 'exchange', 'abandon']);
      expect(await remote.currentUser(), isNull);
    });

    for (final phase in ['poll', 'exchange']) {
      test('storefront change during $phase prevents local sign-in', () async {
        status = 'ready';
        changeAt = phase;
        final remote = account();
        final login = await remote.startDeviceLogin(readStorefrontGroup: () async => currentGroup);
        await expectLater(login.result, failure('STOREFRONT_CHANGED'));
        expect(requests, ['start', 'poll', if (phase == 'exchange') ...['exchange', 'abandon'] else 'cancel']);
        expect(await remote.currentUser(), isNull);
      });
    }
  });

  test('device exchange sends only proofs and accepts account plus tokens', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final api = RemoteServerApi('http://127.0.0.1:${server.port}');
    addTearDown(() async {
      api.close();
      await server.close(force: true);
    });
    final handled = server.first.then((request) async {
      expect(request.method, 'POST');
      expect(request.uri.path, '/api/v1/auth/device/exchange');
      final body = jsonDecode(await utf8.decodeStream(request)) as Map;
      expect(body.keys, unorderedEquals(['requestId', 'pickupToken', 'code', 'codeVerifier']));
      for (final value in body.values) {
        expect(value, matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
      }
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({
        'deviceId': 'test-device',
        'account': 'test@example.invalid',
        'userId': 'test-user',
        'accessToken': 'synthetic-access-token',
        'accessTokenExpiresAt': 2000000000000,
        'refreshToken': 'synthetic-refresh-token',
        'refreshTokenExpiresAt': 2000000100000,
      }));
      await request.response.close();
    });
    final result = await api.exchangeDeviceLogin('r' * 43, 'p' * 43, 'c' * 43, 'v' * 43);
    await handled;
    expect(result.deviceId, 'test-device');
    expect(result.account, 'test@example.invalid');
    expect(result.userId, 'test-user');
    expect(result.tokens.accessToken, 'synthetic-access-token');
    expect(result.tokens.refreshToken, 'synthetic-refresh-token');
  });
}
