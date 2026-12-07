import 'dart:convert';
import 'dart:io';

import 'package:dsh_remote/src/server/server_api.dart';
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late RemoteServerApi api;

  /// Answers one request with `reply` and records what went out.
  Future<({String method, String path, String? authorization, Object? body})> capture(
    Future<Object?> Function() call, {
    Object reply = const {'registered': true},
  }) async {
    final handled = server.first.then((request) async {
      final record = (
        method: request.method,
        path: request.uri.path,
        authorization: request.headers.value(HttpHeaders.authorizationHeader),
        body: jsonDecode(await utf8.decodeStream(request)),
      );
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(reply));
      await request.response.close();
      return record;
    });
    await call();
    return await handled;
  }

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    api = RemoteServerApi('http://127.0.0.1:${server.port}');
  });

  tearDown(() async {
    api.close();
    await server.close(force: true);
  });

  test('APNs register sends the device token and environment with the account bearer', () async {
    final sent = await capture(
      () => api.iosApnsRegister('account-bearer', apnsToken: 'aabbcc', environment: 'development'),
    );
    expect(sent.method, 'POST');
    expect(sent.path, '/api/v1/ios/apns/register');
    expect(sent.authorization, 'Bearer account-bearer');
    expect(sent.body, {'apnsToken': 'aabbcc', 'environment': 'development'});
  });

  test('APNs unregister omits the token when none is given, and sends it when given', () async {
    final withoutToken = await capture(() => api.iosApnsUnregister('account-bearer'), reply: {'unregistered': true});
    expect(withoutToken.path, '/api/v1/ios/apns/unregister');
    expect(withoutToken.body, isEmpty);

    final stale = await capture(
      () => api.iosApnsUnregister('account-bearer', apnsToken: 'rotated-away'),
      reply: {'unregistered': true},
    );
    expect(stale.body, {'apnsToken': 'rotated-away'});
  });
}
