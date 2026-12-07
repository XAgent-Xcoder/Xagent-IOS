import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_remote/src/server/server_api.dart';
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late RemoteServerApi api;
  /// Requests captured by the resident listener, one per server hit. A
  /// broadcast controller so `capture` can be awaited any number of times —
  /// `HttpServer` itself is single-subscription and a second `server.first`
  /// throws "Stream was already listened to".
  late StreamController<({String method, String path, String? authorization, Object? body})> records;

  /// Issues one request through [call] and returns what the server saw. The
  /// response body is not asserted on; a fixed `ok` reply keeps the API's
  /// `asMap` happy.
  Future<({String method, String path, String? authorization, Object? body})> capture(
    Future<Object?> Function() call,
  ) async {
    final next = records.stream.first;
    await call();
    return await next;
  }

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    api = RemoteServerApi('http://127.0.0.1:${server.port}');
    records = StreamController.broadcast();
    server.listen((request) async {
      records.add(
        (
          method: request.method,
          path: request.uri.path,
          authorization: request.headers.value(HttpHeaders.authorizationHeader),
          body: jsonDecode(await utf8.decodeStream(request)),
        ),
      );
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({'ok': true}));
      await request.response.close();
    });
  });

  tearDown(() async {
    api.close();
    await records.close();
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
    final withoutToken = await capture(() => api.iosApnsUnregister('account-bearer'));
    expect(withoutToken.path, '/api/v1/ios/apns/unregister');
    expect(withoutToken.body, isEmpty);

    final stale = await capture(
      () => api.iosApnsUnregister('account-bearer', apnsToken: 'rotated-away'),
    );
    expect(stale.body, {'apnsToken': 'rotated-away'});
  });
}
